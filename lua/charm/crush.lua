local state = require("charm.state")
local util = require("charm.util")

local M = {}

local client_id
local ws_id
local session_id
local stream
local leaving = false
local retries = 0
local msg_buf, msg_win, prompt_buf, prompt_win
local host_timer
local booting = false
local active_sock
local stream_open = false
local reattach_at = 0

local function uuid()
  local bytes = {}
  for i = 1, 16 do
    bytes[i] = math.random(0, 255)
  end
  bytes[7] = bit.bor(bit.band(bytes[7], 0x0f), 0x40)
  bytes[9] = bit.bor(bit.band(bytes[9], 0x3f), 0x80)
  return string.format(
    "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
    unpack(bytes)
  )
end

function M.socket_path()
  local uid = vim.uv.getuid()
  local dir = vim.env.XDG_RUNTIME_DIR
  if not dir or dir == "" then
    dir = vim.env.TMPDIR
  end
  if not dir or dir == "" then
    dir = "/tmp"
  end
  dir = dir:gsub("/+$", "")
  local sock = dir .. "/crush-" .. uid .. ".sock"
  if #sock > 104 then
    sock = "/tmp/crush-" .. uid .. ".sock"
  end
  return sock
end

local function socket_alive(path)
  return path and vim.uv.fs_stat(path) ~= nil
end

local function socket_candidates()
  local uid = tostring(vim.uv.getuid())
  local seen = {}
  local list = {}
  local function add(path)
    if path and path ~= "" and not seen[path] then
      seen[path] = true
      list[#list + 1] = path
    end
  end
  add(M.socket_path())
  add("/run/user/" .. uid .. "/crush-" .. uid .. ".sock")
  add("/tmp/crush-" .. uid .. ".sock")
  return list
end

local function find_socket()
  if active_sock and socket_alive(active_sock) then
    return active_sock
  end
  for _, path in ipairs(socket_candidates()) do
    if socket_alive(path) then
      active_sock = path
      return path
    end
  end
  active_sock = nil
  return nil
end

local function parse_http(raw)
  local header, body = raw:match("^(.-)\r\n\r\n(.*)")
  if not header then
    return { status = 0, body = raw or "", ok = false }
  end
  local status = tonumber(header:match(" (%d%d%d)")) or 0
  local json
  if body and body ~= "" then
    local ok, decoded = pcall(vim.json.decode, body)
    if ok then
      json = decoded
    end
  end
  return {
    status = status,
    body = body or "",
    json = json,
    ok = status >= 200 and status < 300,
  }
end

local function request(method, path, body, cb)
  cb = cb or function() end
  local sock_path = find_socket()
  if not sock_path then
    vim.schedule(function()
      cb(nil, "crush server is not running")
    end)
    return
  end
  local payload = ""
  if body ~= nil then
    payload = type(body) == "string" and body or vim.json.encode(body)
  end
  local sock = vim.uv.new_pipe(false)
  local chunks = {}
  local function finish(res, err)
    pcall(function()
      sock:read_stop()
    end)
    pcall(function()
      if not sock:is_closing() then
        sock:close()
      end
    end)
    vim.schedule(function()
      if res and res.status == 404 and ws_id and path:find("/v1/workspaces/", 1, true) and not leaving and util.has_ui() then
        local now = vim.uv.hrtime()
        if now - reattach_at > 2e9 then
          reattach_at = now
          ws_id = nil
          session_id = nil
          stream_open = false
          state.patch("crush", { status = "starting", session_id = nil, busy = false })
          M.attach()
        end
      end
      cb(res, err)
    end)
  end
  sock:connect(sock_path, function(err)
    if err then
      finish(nil, err)
      return
    end
    local req = string.format("%s %s HTTP/1.1\r\nHost: crush\r\nAccept: application/json\r\nConnection: close\r\n", method, path)
    if payload ~= "" then
      req = req .. "Content-Type: application/json\r\nContent-Length: " .. #payload .. "\r\n"
    end
    req = req .. "\r\n" .. payload
    sock:write(req)
    sock:read_start(function(read_err, data)
      if read_err then
        finish(nil, read_err)
        return
      end
      if data then
        chunks[#chunks + 1] = data
        return
      end
      finish(parse_http(table.concat(chunks)))
    end)
  end)
end

local function part_text(part)
  if type(part) ~= "table" then
    return ""
  end
  local data = part.data or part
  if type(data) == "string" then
    return data
  end
  if type(data) ~= "table" then
    return ""
  end
  local text = data.text or data.content or data.message or data.output or data.result
  if type(text) == "table" then
    text = text.text or text.content or vim.inspect(text)
  end
  return tostring(text or "")
end

local function message_lines(msg)
  local role = msg.role or "assistant"
  local who = role == "user" and "you" or (role == "tool" and "tool" or "crush")
  local lines = { "  " .. who }
  local parts = msg.parts or msg.content or {}
  if type(parts) ~= "table" or #parts == 0 then
    local text = part_text(msg)
    if text ~= "" then
      for line in (text .. "\n"):gmatch("(.-)\n") do
        lines[#lines + 1] = "  " .. line
      end
    end
    lines[#lines + 1] = ""
    return lines
  end
  for _, part in ipairs(parts) do
    local kind = part.type or "text"
    if kind == "reasoning" then
    elseif kind == "tool_call" then
      local data = part.data or {}
      local name = data.name or data.tool_name or data.tool or "tool"
      lines[#lines + 1] = "  ▸ " .. tostring(name)
    elseif kind == "finish" then
    else
      local text = part_text(part)
      if text ~= "" then
        for line in (text .. "\n"):gmatch("(.-)\n") do
          lines[#lines + 1] = "  " .. line
        end
      end
    end
  end
  lines[#lines + 1] = ""
  return lines
end

function M.render()
  if not msg_buf or not vim.api.nvim_buf_is_valid(msg_buf) then
    return
  end
  local crush = state.get("crush") or {}
  local lines = {}
  if crush.pending then
    local tool = crush.pending.tool_name or "tool"
    local desc = crush.pending.description or crush.pending.action or ""
    lines[#lines + 1] = "  allow " .. tool .. "?"
    if desc ~= "" then
      lines[#lines + 1] = "  " .. util.truncate(desc, 56)
    end
    lines[#lines + 1] = "  y allow    a session    n deny"
    lines[#lines + 1] = ""
  end
  local msgs = crush.messages or {}
  if #msgs == 0 and not crush.pending then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "  crush"
    if crush.status == "starting" then
      lines[#lines + 1] = "  starting the server"
    elseif crush.status == "off" then
      lines[#lines + 1] = "  not connected"
    else
      lines[#lines + 1] = "  ready" .. (crush.model ~= "" and ("  ·  " .. crush.model) or "")
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "  ask below. enter sends."
  else
    for _, msg in ipairs(msgs) do
      local chunk = message_lines(msg)
      for _, line in ipairs(chunk) do
        lines[#lines + 1] = line
      end
    end
  end
  vim.bo[msg_buf].modifiable = true
  vim.api.nvim_buf_set_lines(msg_buf, 0, -1, false, lines)
  vim.bo[msg_buf].modifiable = false
  if msg_win and vim.api.nvim_win_is_valid(msg_win) then
    local title = crush.title ~= "" and crush.title or "crush"
    local mark = crush.busy and "%#CharmSuccess# ●" or (crush.pending and "%#CharmHey# ●" or "%#CharmFaint# ●")
    vim.wo[msg_win].winbar = "%#CharmTitle# crush %#CharmFaint# " .. util.stl(util.truncate(title, 28)) .. " %=" .. mark .. " "
    pcall(vim.api.nvim_win_set_cursor, msg_win, { math.max(1, #lines), 0 })
  end
end

local function upsert_message(msg)
  if type(msg) ~= "table" or not msg.id then
    return
  end
  local crush = state.get("crush")
  local list = vim.deepcopy(crush.messages or {})
  local found = false
  for i, old in ipairs(list) do
    if old.id == msg.id then
      list[i] = msg
      found = true
      break
    end
  end
  if not found then
    list[#list + 1] = msg
  end
  state.set("crush.messages", list)
end

local function on_event(ev)
  local kind = ev.type
  local payload = ev.payload or {}
  if kind == "message" then
    local msg = payload.payload or payload
    if payload.type == "deleted" and msg.id then
      local list = {}
      for _, old in ipairs(state.get("crush.messages") or {}) do
        if old.id ~= msg.id then
          list[#list + 1] = old
        end
      end
      state.set("crush.messages", list)
    else
      upsert_message(msg)
    end
  elseif kind == "session" then
    local sess = payload.payload or payload
    if sess.id and (not session_id or sess.id == session_id) then
      session_id = sess.id
      state.patch("crush", { session_id = sess.id, title = sess.title or state.get("crush.title") or "" })
    end
  elseif kind == "run_complete" then
    local done = payload.payload or payload
    state.set("crush.busy", false)
    retries = 0
    if type(done) == "table" and done.error and tostring(done.error) ~= "" then
      require("charm.notify").push(tostring(done.error), "fail")
    end
  elseif kind == "permission_request" then
    state.set("crush.pending", payload.payload or payload)
    require("charm.notify").push("crush wants permission", "warn")
  elseif kind == "permission_notification" then
    state.set("crush.pending", nil)
  elseif kind == "question_batch_request" then
    local batch = payload.payload or payload
    state.set("crush.question", batch)
    M.ask(batch)
  elseif kind == "question_batch_notification" then
    state.set("crush.question", nil)
  elseif kind == "agent_event" then
    local inner = payload.payload or payload
    if type(inner) == "table" and inner.error then
      require("charm.notify").push(tostring(inner.error), "fail")
      state.set("crush.busy", false)
    end
  elseif kind == "ssh_prompt_request" or kind == "pinentry_prompt_request" then
    local prompt = payload.payload or payload
    M.secret(kind, prompt)
  end
end

local function mark_looking()
  if not stream_open or not ws_id or not client_id then
    return
  end
  request("POST", "/v1/workspaces/" .. ws_id .. "/current-session?client_id=" .. client_id, {
    session_id = session_id or "",
  })
end

local function close_stream()
  if stream then
    pcall(function()
      stream:read_stop()
    end)
    pcall(function()
      if not stream:is_closing() then
        stream:close()
      end
    end)
  end
  stream = nil
  stream_open = false
end

local function open_stream()
  if not ws_id or not client_id or not util.has_ui() then
    return
  end
  close_stream()
  local sock_path = find_socket()
  if not sock_path then
    state.set("crush.status", "off")
    return
  end
  local sock = vim.uv.new_pipe(false)
  stream = sock
  local buf = ""
  local headed = false
  sock:connect(sock_path, function(err)
    if err then
      vim.schedule(function()
        state.set("crush.status", "off")
      end)
      return
    end
    local path = string.format("/v1/workspaces/%s/events?client_id=%s", ws_id, client_id)
    sock:write("GET " .. path .. " HTTP/1.1\r\nHost: crush\r\nAccept: text/event-stream\r\nConnection: keep-alive\r\n\r\n")
    sock:read_start(function(read_err, data)
      if read_err or not data then
        vim.schedule(function()
          if stream == sock then
            stream = nil
            stream_open = false
          end
          if leaving or not util.has_ui() then
            state.set("crush.status", "off")
            return
          end
          retries = retries + 1
          if retries > 4 then
            state.set("crush.status", "off")
            return
          end
          vim.defer_fn(function()
            if not leaving then
              M.attach()
            end
          end, 700)
        end)
        return
      end
      buf = buf .. data
      if not headed then
        local _, finish = buf:find("\r\n\r\n", 1, true)
        if not finish then
          return
        end
        buf = buf:sub(finish + 1)
        headed = true
        vim.schedule(function()
          retries = 0
          stream_open = true
          if state.get("crush.status") ~= "ready" then
            state.set("crush.status", "ready")
          end
          mark_looking()
        end)
      end
      while true do
        local nl = buf:find("\n", 1, true)
        if not nl then
          break
        end
        local line = buf:sub(1, nl - 1):gsub("\r$", "")
        buf = buf:sub(nl + 1)
        if line:sub(1, 5) == "data:" then
          local payload = vim.trim(line:sub(6))
          if payload ~= "" then
            local ok, ev = pcall(vim.json.decode, payload)
            if ok and type(ev) == "table" then
              vim.schedule(function()
                on_event(ev)
              end)
            end
          end
        end
      end
    end)
  end)
end

local function unwrap_list(json, key)
  if type(json) ~= "table" then
    return {}
  end
  if json[1] ~= nil or next(json) == nil then
    return json
  end
  if key and type(json[key]) == "table" then
    return json[key]
  end
  for _, name in ipairs({ "sessions", "messages", "items", "data" }) do
    if type(json[name]) == "table" then
      return json[name]
    end
  end
  return {}
end

local function load_session(list)
  local best
  for _, sess in ipairs(list) do
    if type(sess) == "table" and sess.id then
      if not best or (sess.updated_at or 0) > (best.updated_at or 0) then
        best = sess
      end
    end
  end
  if not best then
    return
  end
  session_id = best.id
  state.patch("crush", { session_id = best.id, title = best.title or "" })
  mark_looking()
  request("GET", "/v1/workspaces/" .. ws_id .. "/sessions/" .. best.id .. "/messages", nil, function(res)
    if res and res.json then
      state.set("crush.messages", unwrap_list(res.json, "messages"))
    end
  end)
end

function M.push_theme()
  if not ws_id then
    return
  end
  local s = require("charm.palette").current()
  request("POST", "/v1/workspaces/" .. ws_id .. "/theme", {
    theme = {
      name = s.light and "charmtone-light" or "charmtone",
      source = "neovim",
      base = "charmtone-panther",
      palette = {
        primary = s.primary,
        secondary = s.secondary,
        accent = s.accent,
        bg_base = s.bg,
        fg_base = s.fg,
        error = s.error,
        success = s.success,
        warning = s.warn,
        info = s.info,
      },
      syntax = {
        keyword = s.keyword,
        type = s.type,
        ["function"] = s.func,
        literal_string = s.string,
        literal_number = s.number,
        comment = s.comment,
        operator = s.operator,
      },
    },
  })
end

function M.push_context()
  if not ws_id or not util.has_ui() then
    return
  end
  local files = {}
  for _, info in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
    if info.name ~= "" and vim.bo[info.bufnr].buftype == "" then
      files[#files + 1] = util.relpath(info.name)
    end
  end
  local name = vim.api.nvim_buf_get_name(0)
  local body = {
    open_files = files,
    active_file = (name ~= "" and vim.bo.buftype == "") and util.relpath(name) or "",
    line = vim.fn.line("."),
  }
  request("POST", "/v1/workspaces/" .. ws_id .. "/host-context", body)
end

local function after_open()
  state.set("crush.status", "ready")
  M.push_theme()
  request("GET", "/v1/workspaces/" .. ws_id .. "/agent", nil, function(res)
    local agent = res and res.json or {}
    state.patch("crush", {
      busy = agent.is_busy == true,
      model = type(agent.model) == "string" and agent.model or (agent.model and agent.model.name) or "",
    })
    if agent.is_ready == false then
      request("POST", "/v1/workspaces/" .. ws_id .. "/agent/init", {})
    end
  end)
  request("GET", "/v1/workspaces/" .. ws_id .. "/sessions", nil, function(res)
    if res and res.json then
      load_session(unwrap_list(res.json, "sessions"))
    end
  end)
  open_stream()
  M.push_context()
end

function M.attach(cb)
  cb = cb or function() end
  if not util.has_ui() then
    cb(false, "headless")
    return
  end
  if not client_id then
    math.randomseed(vim.uv.hrtime())
    client_id = uuid()
  end
  if not find_socket() then
    state.set("crush.status", "off")
    cb(false, "crush server is not running")
    return
  end
  state.set("crush.status", "starting")
  request("POST", "/v1/workspaces", {
    path = vim.fn.getcwd(),
    client_id = client_id,
  }, function(res, err)
    if not res or not res.ok or not res.json or not res.json.id then
      state.set("crush.status", "off")
      cb(false, (res and res.json and res.json.message) or err or "could not open workspace")
      return
    end
    ws_id = res.json.id
    after_open()
    cb(true)
  end)
end

function M.ensure(cb)
  if find_socket() then
    M.attach(cb)
    return
  end
  if not util.executable("crush") then
    cb(false, "crush is not installed")
    return
  end
  if booting then
    cb(false, "crush is starting")
    return
  end
  booting = true
  state.set("crush.status", "starting")
  vim.system({ "crush", "server" }, { detach = true })
  local tries = 0
  local function poll()
    tries = tries + 1
    if find_socket() then
      booting = false
      M.attach(cb)
      return
    end
    if tries > 25 then
      booting = false
      state.set("crush.status", "off")
      cb(false, "crush server did not start")
      return
    end
    vim.defer_fn(poll, 160)
  end
  vim.defer_fn(poll, 160)
end

function M.send(text)
  text = vim.trim(text or "")
  if text == "" then
    return
  end
  local function go(sid)
    state.set("crush.busy", true)
    request("POST", "/v1/workspaces/" .. ws_id .. "/agent", {
      session_id = sid,
      run_id = "nvim-" .. tostring(vim.uv.hrtime()),
      prompt = text,
    }, function(res, err)
      if not res or (res.status ~= 202 and not res.ok) then
        state.set("crush.busy", false)
        require("charm.notify").push((res and res.json and res.json.message) or err or "crush refused the prompt", "fail")
      end
    end)
  end
  local function with_ws()
    if session_id then
      go(session_id)
      return
    end
    request("POST", "/v1/workspaces/" .. ws_id .. "/sessions", {
      title = util.truncate(text, 48),
    }, function(res, err)
      if not res or not res.json or not res.json.id then
        require("charm.notify").push((res and res.json and res.json.message) or err or "no session", "fail")
        return
      end
      session_id = res.json.id
      state.patch("crush", { session_id = session_id, title = res.json.title or util.truncate(text, 48) })
      mark_looking()
      go(session_id)
    end)
  end
  if ws_id then
    with_ws()
    return
  end
  M.ensure(function(ok, err)
    if not ok then
      require("charm.notify").push(err or "crush is offline", "fail")
      return
    end
    with_ws()
  end)
end

function M.cancel()
  if not ws_id or not session_id then
    return
  end
  request("POST", "/v1/workspaces/" .. ws_id .. "/agent/sessions/" .. session_id .. "/cancel", {})
  state.set("crush.busy", false)
end

function M.grant(action)
  local pending = state.get("crush.pending")
  if not pending or not ws_id then
    return
  end
  request("POST", "/v1/workspaces/" .. ws_id .. "/permissions/grant", {
    permission = pending,
    action = action,
  })
  state.set("crush.pending", nil)
end

function M.ask(batch)
  if not util.has_ui() or type(batch) ~= "table" then
    return
  end
  local questions = batch.questions or {}
  local responses = {}
  local function finish()
    request("POST", "/v1/workspaces/" .. ws_id .. "/questions/answer", {
      batch_request_id = batch.id,
      responses = responses,
    })
    state.set("crush.question", nil)
  end
  local function step(i)
    local q = questions[i]
    if not q then
      finish()
      return
    end
    local prompt = q.question or "crush asks"
    local function dismiss()
      if ws_id then
        request("POST", "/v1/workspaces/" .. ws_id .. "/questions/cancel", {})
      end
      state.set("crush.question", nil)
    end
    if q.type == "free_text" then
      vim.ui.input({ prompt = prompt }, function(text)
        if text == nil then
          dismiss()
          return
        end
        responses[#responses + 1] = { request_id = q.id, fill_in_text = text }
        step(i + 1)
      end)
    elseif q.type == "yes_no" then
      vim.ui.select({ "yes", "no" }, { prompt = prompt }, function(choice)
        if not choice then
          dismiss()
          return
        end
        responses[#responses + 1] = { request_id = q.id, yes = choice == "yes" }
        step(i + 1)
      end)
    else
      local choices = {}
      local by_label = {}
      for _, choice in ipairs(q.choices or {}) do
        choices[#choices + 1] = choice.label or choice.id
        by_label[choice.label or choice.id] = choice.id
      end
      vim.ui.select(choices, { prompt = prompt }, function(label)
        if not label then
          dismiss()
          return
        end
        local id = by_label[label]
        responses[#responses + 1] = { request_id = q.id, selected_ids = id and { id } or {} }
        step(i + 1)
      end)
    end
  end
  vim.schedule(function()
    step(1)
  end)
end

function M.secret(kind, prompt)
  if not util.has_ui() or type(prompt) ~= "table" then
    return
  end
  local id = prompt.id
  local route = kind == "pinentry_prompt_request" and "pinentry" or "ssh"
  if prompt.kind == "touch" or prompt.type == "touch" then
    request("POST", "/v1/workspaces/" .. ws_id .. "/" .. route .. "/answer", { request_id = id, secret = "yes" })
    require("charm.notify").push("touch the key", "info")
    return
  end
  local secret = vim.fn.inputsecret((prompt.prompt or prompt.message or "secret") .. ": ")
  if secret == nil or secret == "" then
    request("POST", "/v1/workspaces/" .. ws_id .. "/" .. route .. "/cancel", { request_id = id })
    return
  end
  request("POST", "/v1/workspaces/" .. ws_id .. "/" .. route .. "/answer", { request_id = id, secret = secret })
end

function M.new_session()
  if not ws_id then
    return
  end
  session_id = nil
  state.patch("crush", { session_id = nil, title = "new", messages = {}, pending = nil, busy = false })
end

local function bind_prompt()
  local opts = { buffer = prompt_buf, nowait = true, silent = true }
  local function submit()
    local text = vim.api.nvim_buf_get_lines(prompt_buf, 0, 1, false)[1] or ""
    vim.api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { "" })
    M.send(text)
  end
  vim.keymap.set("i", "<CR>", function()
    submit()
  end, opts)
  vim.keymap.set("n", "<CR>", function()
    submit()
  end, opts)
  vim.keymap.set({ "n", "i" }, "<C-c>", function()
    M.cancel()
  end, opts)
end

local function bind_msgs()
  local opts = { buffer = msg_buf, nowait = true, silent = true }
  vim.keymap.set("n", "q", function()
    M.close()
  end, opts)
  vim.keymap.set("n", "<esc>", function()
    M.close()
  end, opts)
  vim.keymap.set("n", "y", function()
    M.grant("allow")
  end, opts)
  vim.keymap.set("n", "a", function()
    M.grant("allow_session")
  end, opts)
  vim.keymap.set("n", "n", function()
    M.grant("deny")
  end, opts)
  vim.keymap.set("n", "i", function()
    if prompt_win and vim.api.nvim_win_is_valid(prompt_win) then
      vim.api.nvim_set_current_win(prompt_win)
      vim.cmd("startinsert")
    end
  end, opts)
  vim.keymap.set("n", "<C-c>", function()
    M.cancel()
  end, opts)
end

function M.close()
  if prompt_win and vim.api.nvim_win_is_valid(prompt_win) then
    pcall(vim.api.nvim_win_close, prompt_win, true)
  end
  if msg_win and vim.api.nvim_win_is_valid(msg_win) then
    pcall(vim.api.nvim_win_close, msg_win, true)
  end
  prompt_win = nil
  msg_win = nil
end

local function show()
  if msg_win and vim.api.nvim_win_is_valid(msg_win) then
    vim.api.nvim_set_current_win(prompt_win or msg_win)
    return
  end
  if not msg_buf or not vim.api.nvim_buf_is_valid(msg_buf) then
    msg_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[msg_buf].filetype = "charm_crush"
    vim.bo[msg_buf].bufhidden = "hide"
    vim.bo[msg_buf].swapfile = false
    pcall(vim.api.nvim_buf_set_name, msg_buf, "charm://crush")
  end
  if not prompt_buf or not vim.api.nvim_buf_is_valid(prompt_buf) then
    prompt_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[prompt_buf].filetype = "charm_crush_input"
    vim.bo[prompt_buf].bufhidden = "hide"
    vim.bo[prompt_buf].swapfile = false
    vim.api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { "" })
    bind_prompt()
  end
  bind_msgs()
  vim.cmd("botright 46vsplit")
  msg_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(msg_win, msg_buf)
  vim.wo[msg_win].number = false
  vim.wo[msg_win].relativenumber = false
  vim.wo[msg_win].signcolumn = "no"
  vim.wo[msg_win].cursorline = false
  vim.wo[msg_win].winfixwidth = true
  vim.wo[msg_win].wrap = true
  vim.wo[msg_win].winhighlight = "Normal:CharmFloat,WinSeparator:CharmBorderFocus,EndOfBuffer:CharmFloat"
  vim.cmd("belowright 3split")
  prompt_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(prompt_win, prompt_buf)
  vim.wo[prompt_win].number = false
  vim.wo[prompt_win].relativenumber = false
  vim.wo[prompt_win].signcolumn = "no"
  vim.wo[prompt_win].winbar = "%#CharmPrompt# ❯ %#CharmFaint# enter send   c-c stop"
  vim.wo[prompt_win].winhighlight = "Normal:CharmFloat,WinSeparator:CharmBorderFocus"
  M.render()
  vim.cmd("startinsert")
end

function M.toggle()
  if msg_win and vim.api.nvim_win_is_valid(msg_win) then
    M.close()
    return
  end
  show()
  if ws_id and state.get("crush.status") == "ready" then
    return
  end
  M.ensure(function(ok, err)
    if not ok then
      require("charm.notify").push(err or "crush is offline", "fail")
    end
  end)
end

function M.leave()
  leaving = true
  close_stream()
  if client_id and find_socket() then
    request("DELETE", "/v1/clients/" .. client_id)
  end
end

function M.setup()
  state.on("crush", function()
    if util.has_ui() then
      M.render()
    end
  end)
  if not util.has_ui() then
    return
  end
  local group = vim.api.nvim_create_augroup("charm_crush", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "CursorHold" }, {
    group = group,
    callback = function()
      if not ws_id then
        return
      end
      if host_timer then
        pcall(vim.fn.timer_stop, host_timer)
      end
      host_timer = vim.fn.timer_start(180, function()
        host_timer = nil
        M.push_context()
      end)
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      M.leave()
    end,
  })
  if find_socket() then
    vim.defer_fn(function()
      if not leaving then
        M.attach()
      end
    end, 40)
  end
end

return M
