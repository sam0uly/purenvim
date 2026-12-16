local float = require("charm.ui.float")
local layout = require("charm.core.layout")
local notify = require("charm.ui.notify")
local palette = require("charm.theme.palette")
local state = require("charm.core.state")
local util = require("charm.core.util")

local M = {}

local crush_buf = nil
local crush_win = nil
local crush_job = nil
local crush_mode = nil -- "split" | "float"
local starting_fresh = false

-- Companion client state (Unix-socket HTTP/1.1 + SSE)
local client_id = nil
local workspace_id = nil
local active_session_id = nil
local main_agent = "coder"
local permission_mode = "normal"

local sse_pipe = nil
local poll_timer = nil
local ctx_timer = nil
local reconnect_timer = nil
local connecting = false
local connected = false
local shutting_down = false
local last_host_ctx_json = nil
local last_active_file = nil
local last_active_line = nil

local function project_root()
  return vim.fn.getcwd()
end

local function socket_path()
  local dir = (vim.env.XDG_RUNTIME_DIR or vim.env.TMPDIR or "/tmp"):gsub("/$", "")
  local sock = string.format("%s/crush-%d.sock", dir, vim.uv.getuid())
  if #sock > 104 then
    sock = string.format("/tmp/crush-%d.sock", vim.uv.getuid())
  end
  return sock
end

local function socket_exists()
  local st = vim.uv.fs_stat(socket_path())
  return st ~= nil
end

local function make_uuid()
  local bytes = {}
  local raw = nil
  if type(vim.uv.random) == "function" then
    local ok, r = pcall(vim.uv.random, 16)
    if ok and type(r) == "string" and #r == 16 then
      raw = r
    end
  end
  if raw then
    for i = 1, 16 do
      bytes[i] = raw:byte(i)
    end
  else
    math.randomseed(tonumber(tostring(vim.uv.hrtime()):sub(-9)) or os.time())
    for i = 1, 16 do
      bytes[i] = math.random(0, 255)
    end
  end
  bytes[7] = bit.bor(bit.band(bytes[7], 0x0f), 0x40)
  bytes[9] = bit.bor(bit.band(bytes[9], 0x3f), 0x80)
  return string.format(
    "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
    bytes[1], bytes[2], bytes[3], bytes[4],
    bytes[5], bytes[6],
    bytes[7], bytes[8],
    bytes[9], bytes[10],
    bytes[11], bytes[12], bytes[13], bytes[14], bytes[15], bytes[16]
  )
end

local function get_client_id()
  if not client_id then
    client_id = make_uuid()
  end
  return client_id
end

local function url_encode(s)
  return (tostring(s):gsub("([^%w%-_%.~])", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

local function close_handle(h)
  if not h then
    return
  end
  pcall(function()
    if h.read_stop then
      pcall(h.read_stop, h)
    end
    if h.stop then
      pcall(h.stop, h)
    end
    if not h:is_closing() then
      h:close()
    end
  end)
end

local function stop_timer(t)
  if not t then
    return nil
  end
  close_handle(t)
  return nil
end

local function buf_valid()
  return crush_buf ~= nil and vim.api.nvim_buf_is_valid(crush_buf)
end

local function win_valid()
  return crush_win ~= nil and vim.api.nvim_win_is_valid(crush_win)
end

local function is_focused()
  return win_valid() and vim.api.nvim_get_current_win() == crush_win
end

local function job_running()
  if not crush_job or crush_job <= 0 then
    return false
  end
  local ok, res = pcall(vim.fn.jobwait, { crush_job }, 0)
  return ok and res and res[1] == -1
end

local function patch_state(fields)
  state.patch("crush", fields)
end

local function set_status(status)
  if status == "off" then
    state.set("crush", {
      status = "off",
      busy = false,
      title = "",
      model = "",
      session_id = nil,
      pending = false,
      question = false,
      main_agent = main_agent,
      permission_mode = permission_mode,
      cost = 0,
      prompt_tokens = 0,
      completion_tokens = 0,
      messages = {},
    })
  else
    patch_state({ status = status })
  end
end

local function decode_json(str)
  if type(str) ~= "string" or str == "" then
    return nil
  end
  local ok, val = pcall(vim.json.decode, str)
  if ok then
    return val
  end
  return nil
end

local function encode_json(tbl)
  local ok, val = pcall(vim.json.encode, tbl)
  if ok then
    return val
  end
  return nil
end

local function parse_headers(raw_head)
  local status_line, rest = raw_head:match("^([^\r\n]+)\r\n(.*)$")
  if not status_line then
    status_line = raw_head:match("^([^\r\n]+)") or ""
    rest = ""
  end
  local status = tonumber(status_line:match("^HTTP/%d+%.%d+%s+(%d+)")) or 0
  local headers = {}
  for line in (rest .. "\r\n"):gmatch("([^\r\n]*)\r\n") do
    local k, v = line:match("^([^:]+):%s*(.*)$")
    if k then
      headers[k:lower()] = v
    end
  end
  return status, headers
end

-- Incremental Transfer-Encoding: chunked decoder.
-- Calls on_data(chunk) as decoded bytes arrive; returns true once terminal 0-chunk is reached.
local function new_chunk_decoder(on_data)
  local buf = ""
  local stage = "size" -- "size" | "data" | "crlf" | "done"
  local need = 0

  return function(input)
    if stage == "done" then
      return true
    end
    if input and #input > 0 then
      buf = buf .. input
    end
    while true do
      if stage == "size" then
        local s, e = buf:find("\r\n", 1, true)
        if not s then
          return false
        end
        local line = buf:sub(1, s - 1)
        buf = buf:sub(e + 1)
        local hex = line:match("^%s*([%da-fA-F]+)")
        local n = tonumber(hex or "", 16)
        if not n then
          stage = "done"
          return true
        end
        if n == 0 then
          stage = "done"
          return true
        end
        need = n
        stage = "data"
      elseif stage == "data" then
        if #buf == 0 then
          return false
        end
        if #buf < need then
          on_data(buf)
          need = need - #buf
          buf = ""
          return false
        end
        local piece = buf:sub(1, need)
        buf = buf:sub(need + 1)
        need = 0
        on_data(piece)
        stage = "crlf"
      elseif stage == "crlf" then
        if #buf < 2 then
          return false
        end
        if buf:sub(1, 2) == "\r\n" then
          buf = buf:sub(3)
        end
        stage = "size"
      else
        return true
      end
    end
  end
end

-- Lightweight async HTTP/1.1-over-Unix-socket request helper.
-- Guarantees pipe & timer closure on all completion, error, EOF, and timeout paths.
local function http_request(method, path, body, cb, opts)
  opts = opts or {}
  local timeout_ms = opts.timeout_ms or 5000
  local pipe = vim.uv.new_pipe(false)
  if not pipe then
    if cb then
      vim.schedule(function()
        cb("failed to allocate unix pipe", nil)
      end)
    end
    return
  end

  local timer = vim.uv.new_timer()
  local finished = false
  local raw = ""
  local headers_done = false
  local status = 0
  local headers = {}
  local is_chunked = false
  local content_length = nil
  local body_parts = {}
  local body_len = 0
  local chunk_decoder = nil

  local function finish(err, res)
    if finished then
      return
    end
    finished = true
    stop_timer(timer)
    close_handle(pipe)
    if cb then
      vim.schedule(function()
        cb(err, res)
      end)
    end
  end

  local function make_response()
    local text = table.concat(body_parts)
    return {
      status = status,
      headers = headers,
      body = text,
      json = decode_json(text),
    }
  end

  if timer then
    timer:start(timeout_ms, 0, function()
      finish("timeout", nil)
    end)
  end

  local payload = ""
  if body ~= nil then
    if type(body) == "table" then
      payload = encode_json(body) or "{}"
    else
      payload = tostring(body)
    end
  end

  local req_lines = {
    string.format("%s %s HTTP/1.1", method, path),
    "Host: localhost",
    "Accept: application/json",
    "Connection: close",
  }
  if body ~= nil then
    req_lines[#req_lines + 1] = "Content-Type: application/json"
    req_lines[#req_lines + 1] = "Content-Length: " .. tostring(#payload)
  end
  req_lines[#req_lines + 1] = ""
  req_lines[#req_lines + 1] = payload
  local wire = table.concat(req_lines, "\r\n")

  local function feed_body(chunk)
    if not chunk or #chunk == 0 then
      return
    end
    if is_chunked then
      if chunk_decoder(chunk) then
        finish(nil, make_response())
      end
    else
      body_parts[#body_parts + 1] = chunk
      body_len = body_len + #chunk
      if content_length and body_len >= content_length then
        finish(nil, make_response())
      end
    end
  end

  pipe:connect(socket_path(), function(conn_err)
    if conn_err then
      finish(conn_err, nil)
      return
    end
    if finished then
      return
    end
    pipe:write(wire, function(write_err)
      if write_err then
        finish(write_err, nil)
        return
      end
      if finished then
        return
      end
      pipe:read_start(function(read_err, data)
        if finished then
          return
        end
        if read_err then
          finish(read_err, nil)
          return
        end
        if not data then
          if headers_done then
            finish(nil, make_response())
          else
            finish("eof", nil)
          end
          return
        end

        if not headers_done then
          raw = raw .. data
          local s, e = raw:find("\r\n\r\n", 1, true)
          if not s then
            return
          end
          headers_done = true
          status, headers = parse_headers(raw:sub(1, s - 1))
          local te = (headers["transfer-encoding"] or ""):lower()
          is_chunked = te:find("chunked", 1, true) ~= nil
          content_length = tonumber(headers["content-length"] or "")
          if is_chunked then
            chunk_decoder = new_chunk_decoder(function(piece)
              body_parts[#body_parts + 1] = piece
              body_len = body_len + #piece
            end)
          end
          local remainder = raw:sub(e + 1)
          raw = ""
          if content_length == 0 then
            finish(nil, make_response())
            return
          end
          feed_body(remainder)
        else
          feed_body(data)
        end
      end)
    end)
  end)
end

local function close_sse()
  if sse_pipe then
    local p = sse_pipe
    sse_pipe = nil
    close_handle(p)
  end
end

local function reset_connection_state()
  close_sse()
  poll_timer = stop_timer(poll_timer)
  reconnect_timer = stop_timer(reconnect_timer)
  connecting = false
  connected = false
  workspace_id = nil
  active_session_id = nil
  last_host_ctx_json = nil
end

local function extract_model_name(data)
  if type(data) ~= "table" then
    return nil
  end
  if type(data.model) == "string" and data.model ~= "" then
    return data.model
  end
  if type(data.model) == "table" then
    return data.model.name or data.model.id or data.model.model
  end
  if type(data.models) == "table" and type(data.models.large) == "table" then
    return data.models.large.name or data.models.large.model
  end
  return nil
end

local function fetch_agent_info()
  if not workspace_id or not connected then
    return
  end
  http_request("GET", "/v1/workspaces/" .. url_encode(workspace_id) .. "/agent", nil, function(err, res)
    if err or not res or res.status < 200 or res.status >= 300 or type(res.json) ~= "table" then
      return
    end
    local info = res.json
    local model = extract_model_name(info)
    local agent = info.main_agent or info.agent
    if type(agent) == "string" and agent ~= "" then
      main_agent = agent
    end
    local perm = info.permission_mode
    if type(perm) == "string" and perm ~= "" then
      permission_mode = perm
    end
    local patch = {
      main_agent = main_agent,
      permission_mode = permission_mode,
    }
    if model and model ~= "" then
      patch.model = model
    end
    patch_state(patch)
  end)
end

-- Forward declarations for mutual recursion
local push_host_context
local schedule_reconnect

local function handle_sse_event(ev_type, raw_data)
  local data = decode_json(raw_data)
  local payload = type(data) == "table" and (data.payload or data.data or data) or {}
  local kind = ev_type
  if (not kind or kind == "" or kind == "message") and type(data) == "table" then
    if type(data.type) == "string" and data.type ~= "" then
      kind = data.type
    elseif type(data.event) == "string" and data.event ~= "" then
      kind = data.event
    end
  end

  if kind == "client_session" then
    if type(payload) == "table" then
      local cid = payload.client_id
      local sid = payload.session_id
      if cid ~= get_client_id() and type(sid) == "string" and sid ~= "" then
        active_session_id = sid
        patch_state({ session_id = sid, status = "ready" })
      end
    end
  elseif kind == "run_complete" then
    patch_state({ busy = false, pending = false, status = "ready" })
    if not is_focused() then
      notify.ok("crush finished")
    end
  elseif kind == "agent_event" or kind == "message" then
    local busy = nil
    if type(payload) == "table" then
      if type(payload.busy) == "boolean" then
        busy = payload.busy
      elseif type(payload.running) == "boolean" then
        busy = payload.running
      elseif payload.status == "running" or payload.status == "busy" or payload.status == "working" then
        busy = true
      elseif payload.status == "idle" or payload.status == "done" or payload.status == "complete" or payload.status == "error" or payload.status == "cancelled" then
        busy = false
      elseif payload.role == "assistant" then
        local fr = payload.finish_reason
        if fr == nil or fr == "" then
          busy = true
        else
          busy = false
        end
      end
      if type(payload.session_id) == "string" and payload.session_id ~= "" and not active_session_id then
        active_session_id = payload.session_id
      end
    end
    local patch = { status = "ready" }
    if busy ~= nil then
      patch.busy = busy
      if not busy then
        patch.pending = false
      end
    end
    patch_state(patch)
  elseif kind == "permission_request" then
    patch_state({ pending = true, status = "ready" })
    if not is_focused() then
      notify.warn("crush needs permission")
    end
  elseif kind == "permission_notification" then
    local granted_or_done = type(payload) == "table"
      and (payload.granted ~= nil or payload.resolved == true or payload.status == "resolved" or payload.status == "approved" or payload.status == "denied")
    if granted_or_done then
      patch_state({ pending = false })
    else
      patch_state({ pending = true })
      if not is_focused() then
        notify.warn("crush needs permission")
      end
    end
  elseif kind == "question_batch_request" then
    patch_state({ pending = true, question = true })
    if not is_focused() then
      notify.warn("crush has a question")
    end
  elseif kind == "question_batch_notification" then
    local resolved = type(payload) == "table"
      and (payload.resolved == true or payload.answered == true or payload.status == "resolved")
    patch_state({ pending = not resolved, question = not resolved })
  elseif kind == "session" then
    if type(payload) == "table" then
      local s = type(payload.session) == "table" and payload.session or payload
      local patch = {}
      if type(s.title) == "string" then
        patch.title = s.title
      end
      if type(s.cost) == "number" then
        patch.cost = s.cost
      end
      if type(s.prompt_tokens) == "number" then
        patch.prompt_tokens = s.prompt_tokens
      end
      if type(s.completion_tokens) == "number" then
        patch.completion_tokens = s.completion_tokens
      end
      if type(s.id) == "string" and s.id ~= "" and not active_session_id then
        active_session_id = s.id
        patch.session_id = s.id
      end
      if next(patch) ~= nil then
        patch_state(patch)
      end
    end
  elseif kind == "permission_mode_changed" then
    if type(payload) == "table" then
      local mode = payload.mode or payload.permission_mode
      if type(mode) == "string" and mode ~= "" then
        permission_mode = mode
        patch_state({ permission_mode = mode })
      end
    end
  elseif kind == "agent_changed" or kind == "main_agent_changed" then
    if type(payload) == "table" then
      local agent = payload.agent or payload.main_agent
      if type(agent) == "string" and agent ~= "" then
        main_agent = agent
        patch_state({ main_agent = agent })
      end
    end
  end
end

local function open_sse()
  if shutting_down or not workspace_id then
    return
  end
  close_sse()

  local pipe = vim.uv.new_pipe(false)
  if not pipe then
    return
  end
  sse_pipe = pipe

  local path = string.format(
    "/v1/workspaces/%s/events?client_id=%s",
    url_encode(workspace_id),
    url_encode(get_client_id())
  )
  local req = table.concat({
    "GET " .. path .. " HTTP/1.1",
    "Host: localhost",
    "Accept: text/event-stream",
    "Cache-Control: no-cache",
    "Connection: keep-alive",
    "",
    "",
  }, "\r\n")

  local raw = ""
  local headers_done = false
  local is_chunked = false
  local chunk_decoder = nil
  local sse_buf = ""
  local cur_event = nil
  local cur_data = {}

  local function flush_sse_block()
    if #cur_data == 0 and not cur_event then
      return
    end
    local ev = cur_event or "message"
    local payload = table.concat(cur_data, "\n")
    cur_event = nil
    cur_data = {}
    if payload ~= "" then
      vim.schedule(function()
        if not shutting_down then
          handle_sse_event(ev, payload)
        end
      end)
    end
  end

  local function feed_sse_text(text)
    if not text or #text == 0 then
      return
    end
    sse_buf = sse_buf .. text:gsub("\r\n", "\n")
    while true do
      local nl = sse_buf:find("\n", 1, true)
      if not nl then
        break
      end
      local line = sse_buf:sub(1, nl - 1)
      sse_buf = sse_buf:sub(nl + 1)
      if line == "" then
        flush_sse_block()
      elseif line:sub(1, 1) == ":" then
        -- SSE comment / keepalive
      else
        local field, value = line:match("^([^:]+):%s?(.*)$")
        if field == "event" then
          cur_event = value
        elseif field == "data" then
          cur_data[#cur_data + 1] = value
        end
      end
    end
  end

  local function on_disconnect()
    if sse_pipe == pipe then
      sse_pipe = nil
    end
    close_handle(pipe)
    if shutting_down then
      return
    end
    connected = false
    if job_running() or socket_exists() then
      schedule_reconnect(1000)
    else
      set_status("off")
    end
  end

  pipe:connect(socket_path(), function(conn_err)
    if conn_err or sse_pipe ~= pipe then
      on_disconnect()
      return
    end
    pipe:write(req, function(write_err)
      if write_err or sse_pipe ~= pipe then
        on_disconnect()
        return
      end
      pipe:read_start(function(read_err, data)
        if sse_pipe ~= pipe then
          close_handle(pipe)
          return
        end
        if read_err or not data then
          on_disconnect()
          return
        end
        if not headers_done then
          raw = raw .. data
          local s, e = raw:find("\r\n\r\n", 1, true)
          if not s then
            return
          end
          headers_done = true
          local status, headers = parse_headers(raw:sub(1, s - 1))
          if status < 200 or status >= 300 then
            on_disconnect()
            return
          end
          local te = (headers["transfer-encoding"] or ""):lower()
          is_chunked = te:find("chunked", 1, true) ~= nil
          if is_chunked then
            chunk_decoder = new_chunk_decoder(feed_sse_text)
          end
          local remainder = raw:sub(e + 1)
          raw = ""
          if #remainder > 0 then
            if is_chunked then
              chunk_decoder(remainder)
            else
              feed_sse_text(remainder)
            end
          end
        else
          if is_chunked then
            chunk_decoder(data)
          else
            feed_sse_text(data)
          end
        end
      end)
    end)
  end)
end

local function register_workspace()
  if shutting_down then
    return
  end
  local body = {
    path = project_root(),
    client_id = get_client_id(),
  }
  http_request("POST", "/v1/workspaces", body, function(err, res)
    connecting = false
    if shutting_down then
      return
    end
    if err or not res or res.status < 200 or res.status >= 300 or type(res.json) ~= "table" then
      if job_running() then
        schedule_reconnect(1000)
      end
      return
    end
    local wid = res.json.id or res.json.workspace_id
    if type(wid) ~= "string" or wid == "" then
      return
    end
    workspace_id = wid
    connected = true
    last_host_ctx_json = nil
    patch_state({ status = "ready" })
    open_sse()
    fetch_agent_info()
    M.push_theme()
    push_host_context(true)
  end)
end

local function poll_health(attempt)
  if shutting_down or connected then
    connecting = false
    return
  end
  attempt = attempt or 1
  local max_attempts = 18

  if not socket_exists() then
    if attempt >= max_attempts then
      connecting = false
      return
    end
    local delay = math.min(2000, 150 * attempt)
    poll_timer = stop_timer(poll_timer)
    poll_timer = vim.uv.new_timer()
    if poll_timer then
      poll_timer:start(delay, 0, function()
        poll_timer = stop_timer(poll_timer)
        vim.schedule(function()
          poll_health(attempt + 1)
        end)
      end)
    end
    return
  end

  http_request("GET", "/v1/health", nil, function(err, res)
    if shutting_down or connected then
      connecting = false
      return
    end
    if not err and res and res.status >= 200 and res.status < 300 then
      register_workspace()
      return
    end
    if attempt >= max_attempts then
      connecting = false
      return
    end
    local delay = math.min(2000, 200 * attempt)
    poll_timer = stop_timer(poll_timer)
    poll_timer = vim.uv.new_timer()
    if poll_timer then
      poll_timer:start(delay, 0, function()
        poll_timer = stop_timer(poll_timer)
        vim.schedule(function()
          poll_health(attempt + 1)
        end)
      end)
    end
  end, { timeout_ms = 1500 })
end

schedule_reconnect = function(delay_ms)
  if shutting_down or connecting or connected then
    return
  end
  reconnect_timer = stop_timer(reconnect_timer)
  reconnect_timer = vim.uv.new_timer()
  if reconnect_timer then
    reconnect_timer:start(delay_ms or 1000, 0, function()
      reconnect_timer = stop_timer(reconnect_timer)
      vim.schedule(function()
        if not shutting_down and not connected then
          M.connect()
        end
      end)
    end)
  end
end

function M.connect()
  if shutting_down or connected or connecting then
    return
  end
  connecting = true
  poll_health(1)
end

-- Live Neovim Host Context
local function rel_to_root(path, root)
  if not path or path == "" then
    return nil
  end
  local norm_root = root:gsub("/+$", "")
  if path:sub(1, #norm_root + 1) == norm_root .. "/" then
    return path:sub(#norm_root + 2)
  end
  return util.relpath(path)
end

local function collect_host_context()
  local root = project_root()
  local open_files = {}
  local seen = {}

  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and vim.bo[b].buflisted and vim.bo[b].buftype == "" then
      local name = vim.api.nvim_buf_get_name(b)
      if name ~= "" and vim.fn.filereadable(name) == 1 then
        local rel = rel_to_root(name, root)
        if rel and rel ~= "" and not seen[rel] then
          seen[rel] = true
          open_files[#open_files + 1] = rel
        end
      end
    end
  end
  table.sort(open_files)

  local cur_buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_is_valid(cur_buf) and vim.bo[cur_buf].buftype == "" then
    local name = vim.api.nvim_buf_get_name(cur_buf)
    if name ~= "" then
      last_active_file = rel_to_root(name, root)
      local ok, pos = pcall(vim.api.nvim_win_get_cursor, 0)
      if ok and pos then
        last_active_line = pos[1]
      end
    end
  end

  local payload = { open_files = open_files }
  if last_active_file and last_active_file ~= "" then
    payload.active_file = last_active_file
    if last_active_line and last_active_line > 0 then
      payload.line = last_active_line
    end
  end
  return payload
end

push_host_context = function(force)
  if shutting_down or not connected or not workspace_id then
    return
  end
  local payload = collect_host_context()
  local encoded = encode_json(payload)
  if not encoded then
    return
  end
  if not force and encoded == last_host_ctx_json then
    return
  end
  last_host_ctx_json = encoded
  http_request(
    "POST",
    "/v1/workspaces/" .. url_encode(workspace_id) .. "/host-context",
    encoded,
    nil,
    { timeout_ms = 2000 }
  )
end

local function schedule_host_context()
  if shutting_down or not connected or not workspace_id then
    return
  end
  ctx_timer = stop_timer(ctx_timer)
  ctx_timer = vim.uv.new_timer()
  if ctx_timer then
    ctx_timer:start(200, 0, function()
      ctx_timer = stop_timer(ctx_timer)
      vim.schedule(function()
        push_host_context(false)
      end)
    end)
  end
end

-- Live Neovim Theme Sync
function M.push_theme()
  if shutting_down or not connected or not workspace_id then
    return
  end
  local s = palette.current()
  local body = {
    theme = {
      name = s.name,
      source = "neovim",
      base = s.light and "charmtone-tigra-blanca" or "charmtone-panther",
      palette = {
        primary = s.primary,
        secondary = s.secondary,
        accent = s.accent,
        bg_base = s.bg,
        bg_least_visible = s.bg_alt,
        bg_less_visible = s.bg_mid,
        bg_most_visible = s.bg_hi,
        fg_base = s.fg,
        fg_subtle = s.fg_dim,
        fg_more_subtle = s.fg_muted,
        fg_most_subtle = s.fg_faint,
        on_primary = s.on,
        error = s.error,
        warning = s.warn,
        info = s.info,
        success = s.success,
      },
    },
  }
  http_request(
    "POST",
    "/v1/workspaces/" .. url_encode(workspace_id) .. "/theme",
    body,
    nil,
    { timeout_ms = 2000 }
  )
end

-- Native Crush TUI (Client/Server Mode)
local function bind_buf(buf)
  local opts = { buffer = buf, nowait = true, silent = true }

  vim.keymap.set({ "t", "n" }, "<C-h>", function()
    layout.nav("h")
  end, opts)

  vim.keymap.set({ "t", "n" }, "<C-.>", function()
    if vim.fn.mode():sub(1, 1) == "t" then
      vim.cmd("stopinsert")
    end
    vim.schedule(function()
      M.close()
    end)
  end, opts)

  vim.keymap.set("t", "<Esc><Esc>", [[<C-\><C-n>]], opts)

  vim.keymap.set("n", "q", function()
    M.close()
  end, opts)
end

local function configure_split_win(win)
  vim.wo[win].winfixwidth = true
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].cursorline = false
  vim.wo[win].winbar = ""
  vim.wo[win].winhighlight = "Normal:Normal,WinSeparator:CharmBorderFocus"
end

local function stop_job()
  local job = crush_job
  local buf = crush_buf
  crush_job = nil
  crush_buf = nil
  if win_valid() then
    pcall(vim.api.nvim_win_close, crush_win, true)
  end
  crush_win = nil
  crush_mode = nil
  if job and job > 0 then
    pcall(vim.fn.jobstop, job)
  end
  if buf and vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  if not connected then
    set_status("off")
  end
end

local function spawn(extra_args)
  if not util.executable("crush") then
    notify.warn("crush not found on PATH")
    set_status("off")
    return false
  end

  local root = project_root()
  local cmd = { "crush", "--cwd", root }
  if type(extra_args) == "table" then
    for _, arg in ipairs(extra_args) do
      cmd[#cmd + 1] = arg
    end
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  crush_buf = buf

  local ok, job_id = pcall(vim.api.nvim_buf_call, buf, function()
    return vim.fn.jobstart(cmd, {
      term = true,
      cwd = root,
      env = { CRUSH_CLIENT_SERVER = "1" },
      on_exit = function(id)
        vim.schedule(function()
          if crush_job ~= id then
            return
          end
          crush_job = nil
          if win_valid() then
            pcall(vim.api.nvim_win_close, crush_win, true)
          end
          crush_win = nil
          crush_mode = nil
          if crush_buf == buf and vim.api.nvim_buf_is_valid(buf) then
            pcall(vim.api.nvim_buf_delete, buf, { force = true })
          end
          if crush_buf == buf then
            crush_buf = nil
          end
          if not connected then
            set_status("off")
          end
        end)
      end,
    })
  end)

  if not ok or not job_id or job_id <= 0 then
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    crush_buf = nil
    crush_job = nil
    set_status("off")
    notify.error("failed to start crush")
    return false
  end

  crush_job = job_id
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].buflisted = false
  vim.bo[buf].filetype = "charm_crush"
  bind_buf(buf)
  set_status("ready")
  M.connect()
  return true
end

local function ensure_session(extra_args)
  if buf_valid() and job_running() then
    return true, false
  end
  if buf_valid() and not job_running() then
    stop_job()
  end
  local started = spawn(extra_args)
  return started, started
end

local function open_split(extra_args)
  local ok, just_started = ensure_session(extra_args)
  if not ok then
    return false, false
  end

  if win_valid() then
    if crush_mode == "split" then
      vim.api.nvim_set_current_win(crush_win)
      vim.cmd("startinsert")
      return true, just_started
    end
    M.close()
  end

  local width = math.max(36, math.min(64, math.floor(vim.o.columns * 0.44)))

  vim.cmd("botright " .. width .. "vsplit")
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, crush_buf)
  configure_split_win(win)
  crush_win = win
  crush_mode = "split"
  vim.cmd("startinsert")
  return true, just_started
end

local function open_float(extra_args)
  local ok, just_started = ensure_session(extra_args)
  if not ok then
    return false, false
  end

  if win_valid() then
    if crush_mode == "float" then
      vim.api.nvim_set_current_win(crush_win)
      vim.cmd("startinsert")
      return true, just_started
    end
    M.close()
  end

  local width = math.max(60, math.floor(vim.o.columns * 0.90))
  local height = math.max(18, math.floor(vim.o.lines * 0.88))

  local _, win = float.open({
    buf = crush_buf,
    width = width,
    height = height,
    border = "rounded",
    scrim = true,
    keep_buftype = true,
    bufhidden = "hide",
    filetype = "charm_crush",
    title = "crush",
    hints = {
      { "c-.", "hide" },
      { "esc×2", "normal" },
    },
    zindex = 55,
  })
  if not win then
    return false, false
  end

  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].winbar = ""
  crush_win = win
  crush_mode = "float"
  vim.cmd("startinsert")
  return true, just_started
end

local function send_text(text)
  if not text or text == "" then
    return
  end
  local ok, just_started
  if win_valid() then
    vim.api.nvim_set_current_win(crush_win)
    vim.cmd("startinsert")
    ok, just_started = true, false
  else
    ok, just_started = open_split()
  end
  if not ok or not job_running() then
    return
  end

  local function deliver()
    if job_running() then
      pcall(vim.api.nvim_chan_send, crush_job, text)
    end
  end

  if just_started then
    vim.defer_fn(deliver, 450)
  else
    vim.schedule(deliver)
  end
end

local function send_note_or_tui(text, notice_msg)
  if connected and workspace_id and active_session_id then
    local path = string.format(
      "/v1/workspaces/%s/agent/sessions/%s/notes",
      url_encode(workspace_id),
      url_encode(active_session_id)
    )
    http_request("POST", path, { text = text }, function(err, res)
      if not err and res and res.status >= 200 and res.status < 300 then
        notify.ok(notice_msg or "attached to crush")
      else
        send_text(text)
      end
    end)
    return
  end
  send_text(text)
end

-- Public API
function M.close()
  if win_valid() then
    local win = crush_win
    crush_win = nil
    crush_mode = nil
    pcall(vim.api.nvim_win_close, win, true)
  else
    crush_win = nil
    crush_mode = nil
  end
end

function M.toggle()
  if win_valid() then
    if crush_mode == "split" then
      M.close()
      return
    end
    M.close()
  end
  open_split()
end

function M.toggle_float()
  if win_valid() then
    if crush_mode == "float" then
      M.close()
      return
    end
    M.close()
  end
  open_float()
end

function M.focus()
  if win_valid() then
    vim.api.nvim_set_current_win(crush_win)
    vim.cmd("startinsert")
    return
  end
  open_split()
end

function M.prompt()
  require("charm.ui.input").ask({ title = "crush prompt" }, function(text)
    if not text or vim.trim(text) == "" then
      return
    end
    if connected and workspace_id and active_session_id then
      local path = "/v1/workspaces/" .. url_encode(workspace_id) .. "/agent"
      http_request("POST", path, {
        session_id = active_session_id,
        prompt = text,
      }, function(err, res)
        if not err and res and res.status >= 200 and res.status < 300 then
          patch_state({ busy = true, status = "ready" })
          notify.info("sent prompt to crush")
        else
          send_text(text .. "\r")
        end
      end)
      return
    end
    send_text(text .. "\r")
  end)
end

function M.send_file()
  local buf = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" or vim.bo[buf].buftype ~= "" then
    notify.info("no file in current buffer")
    return
  end
  local rel = util.relpath(name)
  send_text("@" .. rel .. " ")
end

function M.send_selection()
  local buf = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  local rel = (name ~= "" and vim.bo[buf].buftype == "") and util.relpath(name) or "buffer"
  local ft = vim.bo[buf].filetype or ""

  local mode = vim.fn.mode()
  local l1, l2
  if mode == "v" or mode == "V" or mode == "\22" then
    l1 = vim.fn.line("v")
    l2 = vim.fn.line(".")
    local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
    vim.api.nvim_feedkeys(esc, "nx", false)
  else
    l1 = vim.fn.line("'<")
    l2 = vim.fn.line("'>")
  end
  if l1 > l2 then
    l1, l2 = l2, l1
  end
  l1 = math.max(1, l1)
  l2 = math.max(l1, l2)

  local lines = vim.api.nvim_buf_get_lines(buf, l1 - 1, l2, false)
  local body = table.concat({
    string.format("%s:L%d-L%d", rel, l1, l2),
    "```" .. ft,
    table.concat(lines, "\n"),
    "```",
    "",
  }, "\n")
  send_note_or_tui(body, "attached to crush")
end

function M.send_diagnostics()
  local buf = vim.api.nvim_get_current_buf()
  local diags = vim.diagnostic.get(buf)
  if #diags == 0 then
    notify.info("no diagnostics in current buffer")
    return
  end
  local name = vim.api.nvim_buf_get_name(buf)
  local rel = (name ~= "" and vim.bo[buf].buftype == "") and util.relpath(name) or "buffer"
  local sev_names = {
    [vim.diagnostic.severity.ERROR] = "ERROR",
    [vim.diagnostic.severity.WARN] = "WARN",
    [vim.diagnostic.severity.INFO] = "INFO",
    [vim.diagnostic.severity.HINT] = "HINT",
  }
  local out = { "Fix these diagnostics in @" .. rel .. ":" }
  for _, d in ipairs(diags) do
    local sev = sev_names[d.severity] or "DIAG"
    local line = (d.lnum or 0) + 1
    local msg = tostring(d.message or ""):gsub("\n+", " ")
    out[#out + 1] = string.format("- [%s] %s:%d: %s", sev, rel, line, msg)
  end
  out[#out + 1] = ""
  send_note_or_tui(table.concat(out, "\n"), "attached to crush")
end

function M.toggle_mode()
  if not connected or not workspace_id then
    notify.info("crush server not connected")
    return
  end
  local next_agent = (main_agent == "plan") and "coder" or "plan"
  local path = "/v1/workspaces/" .. url_encode(workspace_id) .. "/agent/main"
  http_request("POST", path, { agent = next_agent }, function(err, res)
    if err or not res or res.status < 200 or res.status >= 300 then
      notify.warn("failed to switch crush mode")
      return
    end
    main_agent = next_agent
    patch_state({ main_agent = next_agent })
    notify.ok("crush mode: " .. next_agent)
  end)
end

function M.cycle_permission_mode()
  if not connected or not workspace_id then
    notify.info("crush server not connected")
    return
  end
  local order = { "normal", "yolo", "sysadmin" }
  local next_mode = order[1]
  for i, m in ipairs(order) do
    if m == permission_mode then
      next_mode = order[(i % #order) + 1]
      break
    end
  end
  local path = "/v1/workspaces/" .. url_encode(workspace_id) .. "/permissions/mode"
  http_request("POST", path, { mode = next_mode }, function(err, res)
    if err or not res or res.status < 200 or res.status >= 300 then
      notify.warn("failed to change crush permission mode")
      return
    end
    permission_mode = next_mode
    patch_state({ permission_mode = next_mode })
    notify.ok("crush permissions: " .. next_mode)
  end)
end

function M.cancel()
  if not connected or not workspace_id or not active_session_id then
    notify.info("no active crush run to cancel")
    return
  end
  local path = string.format(
    "/v1/workspaces/%s/agent/sessions/%s/cancel",
    url_encode(workspace_id),
    url_encode(active_session_id)
  )
  http_request("POST", path, {}, function(err, res)
    if err or not res or res.status < 200 or res.status >= 300 then
      notify.warn("failed to cancel crush run")
      return
    end
    patch_state({ busy = false, pending = false })
    notify.info("crush run cancelled")
  end)
end

function M.new_session()
  if starting_fresh then
    return
  end
  starting_fresh = true
  local prev_mode = crush_mode or "split"
  stop_job()
  local ok
  if prev_mode == "float" then
    ok = open_float()
  else
    ok = open_split()
  end
  starting_fresh = false
  if ok then
    notify.ok("new crush session")
  end
end

function M.sessions()
  if buf_valid() and job_running() then
    M.focus()
    notify.info("press ctrl+s inside crush to switch sessions")
    return
  end
  open_split({ "--continue" })
end

local function teardown()
  shutting_down = true
  ctx_timer = stop_timer(ctx_timer)
  poll_timer = stop_timer(poll_timer)
  reconnect_timer = stop_timer(reconnect_timer)
  close_sse()

  if client_id and socket_exists() then
    local path = "/v1/clients/" .. url_encode(client_id)
    local pipe = vim.uv.new_pipe(false)
    if pipe then
      local wire = table.concat({
        "DELETE " .. path .. " HTTP/1.1",
        "Host: localhost",
        "Connection: close",
        "",
        "",
      }, "\r\n")
      pcall(function()
        pipe:connect(socket_path(), function(err)
          if err then
            close_handle(pipe)
            return
          end
          pipe:write(wire, function()
            close_handle(pipe)
          end)
        end)
      end)
    end
  end

  reset_connection_state()
  stop_job()
end

function M.setup()
  shutting_down = false
  set_status("off")

  local group = vim.api.nvim_create_augroup("charm_crush", { clear = true })

  vim.api.nvim_create_autocmd({ "BufEnter", "CursorMoved", "BufAdd", "BufDelete" }, {
    group = group,
    callback = function()
      schedule_host_context()
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      teardown()
    end,
  })

  -- Silently attach if a crush server socket already exists; zero noise otherwise.
  if socket_exists() then
    M.connect()
  end
end

return M
