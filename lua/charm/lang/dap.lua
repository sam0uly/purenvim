local layout = require("charm.core.layout")
local util = require("charm.core.util")

local M = {}

local bp_ns = vim.api.nvim_create_namespace("charm_dap_bp")
local stop_ns = vim.api.nvim_create_namespace("charm_dap_stop")
local virt_ns = vim.api.nvim_create_namespace("charm_dap_virt")
local ui_ns = vim.api.nvim_create_namespace("charm_dap_ui")
local bar_ns = vim.api.nvim_create_namespace("charm_dap_toolbar")

-- Persistent breakpoints for current project: { [abs_path] = { { line = N, condition = "..." }, ... } }
local breakpoints = {}
local temp_bp = nil -- { path = "...", line = N } for run_to_cursor

-- Active debug session state
local session = nil
local last_spec = nil

-- UI handles
local sidebar_buf = nil
local sidebar_win = nil
local toolbar_buf = nil
local toolbar_win = nil
local sidebar_actions = {} -- { [1-based line] = { kind = "frame"|"bp", ... } }

local function notify(msg, level)
  pcall(function()
    require("charm.ui.notify").push(msg, level or "info")
  end)
end

local function norm_path(path)
  if not path or path == "" then
    return ""
  end
  return vim.fn.fnamemodify(path, ":p")
end

local function project_root()
  return norm_path(vim.fn.getcwd()):gsub("/$", "")
end

local function bp_store_path()
  return util.data_dir() .. "/breakpoints.json"
end

local function find_bin(name)
  if vim.fn.executable(name) == 1 then
    local p = vim.fn.exepath(name)
    if p and p ~= "" then
      return p
    end
  end
  local candidates = {
    vim.fn.expand("~/.local/share/nvim/mason/bin/" .. name),
    vim.fn.expand("~/go/bin/" .. name),
    "/usr/local/bin/" .. name,
  }
  for _, p in ipairs(candidates) do
    if vim.fn.executable(p) == 1 then
      return p
    end
  end
  return nil
end

local function find_free_port()
  local srv = vim.uv.new_tcp()
  if not srv then
    return 38697
  end
  local ok = pcall(function()
    srv:bind("127.0.0.1", 0)
  end)
  local port = 38697
  if ok then
    local addr = srv:getsockname()
    if addr and addr.port then
      port = addr.port
    end
  end
  pcall(function()
    srv:close()
  end)
  return port
end

local function ensure_hl()
  local ok, bg_hl = pcall(vim.api.nvim_get_hl, 0, { name = "CharmFloat", link = false })
  local bg = (ok and bg_hl and bg_hl.bg) or nil
  vim.api.nvim_set_hl(0, "CharmDapBorder", { fg = "#6B50FF", bg = bg })
end

-- ============================================================================
-- Persistent Breakpoints & Gutter Signs
-- ============================================================================

local function save_breakpoints()
  local all = util.read_json(bp_store_path())
  if type(all) ~= "table" then
    all = {}
  end
  local cleaned = {}
  for path, list in pairs(breakpoints) do
    if type(list) == "table" and #list > 0 then
      cleaned[path] = list
    end
  end
  all[project_root()] = cleaned
  util.write_json(bp_store_path(), all)
end

local function load_breakpoints()
  breakpoints = {}
  local all = util.read_json(bp_store_path())
  if type(all) ~= "table" then
    return
  end
  local proj = all[project_root()]
  if type(proj) ~= "table" then
    return
  end
  for path, list in pairs(proj) do
    if type(list) == "table" and #list > 0 then
      local valid = {}
      for _, bp in ipairs(list) do
        if type(bp) == "table" and type(bp.line) == "number" then
          valid[#valid + 1] = { line = bp.line, condition = bp.condition }
        end
      end
      table.sort(valid, function(a, b)
        return a.line < b.line
      end)
      if #valid > 0 then
        breakpoints[path] = valid
      end
    end
  end
end

local function render_bp_signs(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if vim.bo[buf].buftype ~= "" then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, bp_ns, 0, -1)
  local path = norm_path(vim.api.nvim_buf_get_name(buf))
  local list = breakpoints[path]
  if not list or #list == 0 then
    return
  end
  local max_line = vim.api.nvim_buf_line_count(buf)
  for _, bp in ipairs(list) do
    if bp.line >= 1 and bp.line <= max_line then
      local is_cond = bp.condition and bp.condition ~= ""
      vim.api.nvim_buf_set_extmark(buf, bp_ns, bp.line - 1, 0, {
        sign_text = is_cond and "◆" or "●",
        sign_hl_group = is_cond and "CharmWarn" or "CharmError",
        priority = 20,
      })
    end
  end
end

local function refresh_all_bp_signs()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      render_bp_signs(buf)
    end
  end
end

local function clear_stop_signs()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, stop_ns, 0, -1)
      vim.api.nvim_buf_clear_namespace(buf, virt_ns, 0, -1)
    end
  end
end

local function render_stop_sign(path, lnum)
  clear_stop_signs()
  if not path or path == "" or not lnum or lnum < 1 then
    return
  end
  local target = norm_path(path)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and norm_path(vim.api.nvim_buf_get_name(buf)) == target then
      local max_line = vim.api.nvim_buf_line_count(buf)
      if lnum <= max_line then
        vim.api.nvim_buf_set_extmark(buf, stop_ns, lnum - 1, 0, {
          sign_text = "▶",
          sign_hl_group = "CharmSuccess",
          line_hl_group = "DiffChange",
          priority = 30,
        })
      end
    end
  end
end

local function render_inline_vars()
  if not session or session.status ~= "paused" or not session.stopped_path or not session.variables then
    return
  end
  local target = norm_path(session.stopped_path)
  local var_map = {}
  for _, v in ipairs(session.variables) do
    if v.name and v.name ~= "" and v.value and v.value ~= "" then
      var_map[v.name] = v.value
    end
  end
  if vim.tbl_isempty(var_map) then
    return
  end

  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win) then
      local buf = vim.api.nvim_win_get_buf(win)
      if norm_path(vim.api.nvim_buf_get_name(buf)) == target then
        vim.api.nvim_buf_clear_namespace(buf, virt_ns, 0, -1)
        local top = vim.fn.line("w0", win)
        local bot = vim.fn.line("w$", win)
        local max_line = vim.api.nvim_buf_line_count(buf)
        top = math.max(1, math.min(top, max_line))
        bot = math.max(top, math.min(bot, max_line))
        local lines = vim.api.nvim_buf_get_lines(buf, top - 1, bot, false)
        for i, text in ipairs(lines) do
          local row0 = (top - 1) + (i - 1)
          local seen = {}
          local parts = {}
          for ident in text:gmatch("[%a_][%w_]*") do
            if var_map[ident] and not seen[ident] then
              seen[ident] = true
              local val = util.truncate(var_map[ident]:gsub("%s+", " "), 36)
              parts[#parts + 1] = ident .. " = " .. val
              if #parts >= 3 then
                break
              end
            end
          end
          if #parts > 0 then
            vim.api.nvim_buf_set_extmark(buf, virt_ns, row0, 0, {
              virt_text = { { "  // " .. table.concat(parts, ", "), "CharmFaint" } },
              virt_text_pos = "eol",
              priority = 15,
            })
          end
        end
      end
    end
  end
end

function M.has_breakpoint(buf, lnum)
  buf = (not buf or buf == 0) and vim.api.nvim_get_current_buf() or buf
  if not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  lnum = lnum or vim.api.nvim_win_get_cursor(0)[1]
  local path = norm_path(vim.api.nvim_buf_get_name(buf))
  local list = breakpoints[path]
  if not list then
    return false
  end
  for _, bp in ipairs(list) do
    if bp.line == lnum then
      return true
    end
  end
  return false
end

-- Forward declarations for UI + DAP sync
local render_toolbar
local render_sidebar
local sync_file_breakpoints

local function set_or_toggle_bp(path, lnum, condition, force_set)
  if not path or path == "" or not lnum or lnum < 1 then
    return
  end
  local list = breakpoints[path] or {}
  local found_idx = nil
  for i, bp in ipairs(list) do
    if bp.line == lnum then
      found_idx = i
      break
    end
  end

  if found_idx and not force_set then
    table.remove(list, found_idx)
    if #list == 0 then
      breakpoints[path] = nil
    else
      breakpoints[path] = list
    end
    notify("removed breakpoint at " .. util.relpath(path) .. ":" .. lnum, "info")
  elseif found_idx and force_set then
    list[found_idx].condition = condition
    breakpoints[path] = list
    notify("updated breakpoint at " .. util.relpath(path) .. ":" .. lnum, "okay")
  else
    list[#list + 1] = { line = lnum, condition = condition }
    table.sort(list, function(a, b)
      return a.line < b.line
    end)
    breakpoints[path] = list
    notify("breakpoint set at " .. util.relpath(path) .. ":" .. lnum, "okay")
  end

  save_breakpoints()
  refresh_all_bp_signs()
  if session and session.initialized then
    sync_file_breakpoints(path)
  end
  if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
    render_sidebar()
  end
end

function M.toggle_breakpoint()
  local buf = vim.api.nvim_get_current_buf()
  if vim.bo[buf].buftype ~= "" then
    notify("cannot set breakpoint in non-file buffer", "warn")
    return
  end
  local path = norm_path(vim.api.nvim_buf_get_name(buf))
  if path == "" then
    notify("save buffer before setting a breakpoint", "warn")
    return
  end
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  set_or_toggle_bp(path, lnum, nil, false)
end

function M.conditional_breakpoint()
  local buf = vim.api.nvim_get_current_buf()
  if vim.bo[buf].buftype ~= "" then
    notify("cannot set breakpoint in non-file buffer", "warn")
    return
  end
  local path = norm_path(vim.api.nvim_buf_get_name(buf))
  if path == "" then
    notify("save buffer before setting a breakpoint", "warn")
    return
  end
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  require("charm.ui.input").ask({
    prompt = "breakpoint condition (" .. util.relpath(path) .. ":" .. lnum .. ")",
    placeholder = "e.g. i > 10 or err != nil",
  }, function(cond)
    if cond == nil then
      return
    end
    cond = vim.trim(cond)
    set_or_toggle_bp(path, lnum, cond ~= "" and cond or nil, true)
  end)
end

function M.clear_breakpoints()
  local paths = {}
  for p, _ in pairs(breakpoints) do
    paths[#paths + 1] = p
  end
  breakpoints = {}
  save_breakpoints()
  refresh_all_bp_signs()
  if session and session.initialized then
    for _, p in ipairs(paths) do
      sync_file_breakpoints(p)
    end
  end
  if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
    render_sidebar()
  end
  notify("cleared all breakpoints", "info")
end

-- ============================================================================
-- Floating Top Debug Toolbar & Right Crush Sidebar
-- ============================================================================

local function close_toolbar()
  if toolbar_win and vim.api.nvim_win_is_valid(toolbar_win) then
    pcall(vim.api.nvim_win_close, toolbar_win, true)
  end
  toolbar_win = nil
  if toolbar_buf and vim.api.nvim_buf_is_valid(toolbar_buf) then
    pcall(vim.api.nvim_buf_delete, toolbar_buf, { force = true })
  end
  toolbar_buf = nil
end

render_toolbar = function()
  if not util.has_ui() or not session then
    close_toolbar()
    return
  end
  ensure_hl()

  local status_icon = "●"
  local status_text = "STARTING"
  local status_hl = "CharmInfo"
  if session.status == "paused" then
    local loc = ""
    if session.stopped_path and session.stopped_line then
      loc = " " .. vim.fn.fnamemodify(session.stopped_path, ":t") .. ":" .. session.stopped_line
    end
    status_text = "PAUSED" .. loc
    status_hl = "CharmWarn"
  elseif session.status == "running" then
    status_text = "RUNNING"
    status_hl = "CharmSuccess"
  end

  local chunks = {
    { " ", "CharmFloat" },
    { status_icon .. " " .. status_text, status_hl },
    { "  │  ", "CharmSep" },
    { "F5", "CharmHintKey" },
    { " continue", "CharmHintDesc" },
    { " • ", "CharmSep" },
    { "F10", "CharmHintKey" },
    { " over", "CharmHintDesc" },
    { " • ", "CharmSep" },
    { "F11", "CharmHintKey" },
    { " into", "CharmHintDesc" },
    { " • ", "CharmSep" },
    { "S-F11", "CharmHintKey" },
    { " out", "CharmHintDesc" },
    { " • ", "CharmSep" },
    { "e", "CharmHintKey" },
    { " eval", "CharmHintDesc" },
    { " • ", "CharmSep" },
    { "q", "CharmHintKey" },
    { " stop ", "CharmHintDesc" },
  }

  local total_w = 0
  for _, c in ipairs(chunks) do
    total_w = total_w + util.display_width(c[1])
  end
  local width = math.min(vim.o.columns - 4, math.max(36, total_w))
  local col = math.max(0, math.floor((vim.o.columns - (width + 2)) / 2))

  if not toolbar_buf or not vim.api.nvim_buf_is_valid(toolbar_buf) then
    toolbar_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[toolbar_buf].buftype = "nofile"
    vim.bo[toolbar_buf].bufhidden = "wipe"
    vim.bo[toolbar_buf].swapfile = false
    vim.bo[toolbar_buf].filetype = "charm_dap_toolbar"
  end

  vim.bo[toolbar_buf].modifiable = true
  vim.api.nvim_buf_set_lines(toolbar_buf, 0, -1, false, { "" })
  vim.bo[toolbar_buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(toolbar_buf, bar_ns, 0, -1)
  vim.api.nvim_buf_set_extmark(toolbar_buf, bar_ns, 0, 0, {
    virt_text = chunks,
    virt_text_pos = "overlay",
    priority = 100,
  })

  local cfg = {
    relative = "editor",
    row = 1,
    col = col,
    width = width,
    height = 1,
    style = "minimal",
    border = "rounded",
    zindex = 45,
    focusable = false,
  }

  if toolbar_win and vim.api.nvim_win_is_valid(toolbar_win) then
    pcall(vim.api.nvim_win_set_config, toolbar_win, cfg)
  else
    local ok, win = pcall(vim.api.nvim_open_win, toolbar_buf, false, cfg)
    if ok then
      toolbar_win = win
      vim.wo[win].winhighlight = "Normal:CharmFloat,NormalFloat:CharmFloat,FloatBorder:CharmDapBorder"
      vim.wo[win].wrap = false
    end
  end
end

local function close_sidebar()
  if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
    pcall(vim.api.nvim_win_close, sidebar_win, true)
  end
  sidebar_win = nil
end

local function append_console(text, category)
  if not session then
    return
  end
  session.console = session.console or {}
  local raw = tostring(text or ""):gsub("\r", "")
  local split = vim.split(raw, "\n", { plain = true })
  for i, line in ipairs(split) do
    if i < #split or line ~= "" then
      session.console[#session.console + 1] = { text = line, category = category or "stdout" }
    end
  end
  if #session.console > 200 then
    local trimmed = {}
    for i = #session.console - 199, #session.console do
      trimmed[#trimmed + 1] = session.console[i]
    end
    session.console = trimmed
  end
  if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
    render_sidebar()
  end
end

local function fetch_frame_state(frame_id)
  if not session or not frame_id then
    return
  end
  session.active_frame_id = frame_id
  session.variables = {}
  session:request("scopes", { frameId = frame_id }, function(err, body)
    if err or not body or type(body.scopes) ~= "table" or not session then
      if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
        render_sidebar()
      end
      return
    end
    local scopes = body.scopes
    local pending = 0
    local collected = {}

    local function done_one()
      pending = pending - 1
      if pending <= 0 and session then
        session.variables = collected
        if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
          render_sidebar()
        end
        render_inline_vars()
      end
    end

    for _, sc in ipairs(scopes) do
      if sc.variablesReference and sc.variablesReference > 0 and not sc.expensive then
        pending = pending + 1
        session:request("variables", { variablesReference = sc.variablesReference }, function(verr, vbody)
          if not verr and vbody and type(vbody.variables) == "table" then
            for _, v in ipairs(vbody.variables) do
              collected[#collected + 1] = {
                scope = sc.name or "Locals",
                name = v.name or "",
                type = v.type or "",
                value = v.value or "",
              }
            end
          end
          done_one()
        end)
      end
    end
    if pending == 0 then
      if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
        render_sidebar()
      end
    end
  end)
end

local function refresh_stopped_state(thread_id)
  if not session then
    return
  end
  thread_id = thread_id or session.thread_id or 1
  session.thread_id = thread_id
  session:request("stackTrace", { threadId = thread_id, startFrame = 0, levels = 20 }, function(err, body)
    if err or not body or type(body.stackFrames) ~= "table" or not session then
      return
    end
    session.frames = body.stackFrames
    local top = session.frames[1]
    if top then
      local path = top.source and top.source.path or nil
      local line = top.line or 1
      session.stopped_path = path
      session.stopped_line = line
      if path and path ~= "" and vim.fn.filereadable(path) == 1 then
        layout.open_file(path, nil, { lnum = line, col = top.column or 1 })
        render_stop_sign(path, line)
      end
      render_toolbar()
      fetch_frame_state(top.id)
    else
      render_toolbar()
      if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
        render_sidebar()
      end
    end
  end)
end

render_sidebar = function()
  if not sidebar_buf or not vim.api.nvim_buf_is_valid(sidebar_buf) then
    return
  end
  if not sidebar_win or not vim.api.nvim_win_is_valid(sidebar_win) then
    return
  end

  local width = math.max(30, vim.api.nvim_win_get_width(sidebar_win) - 2)
  local lines = {}
  local marks = {} -- { row0, chunks }
  sidebar_actions = {}

  local function add_line(text, chunks)
    lines[#lines + 1] = text or ""
    if chunks then
      marks[#marks + 1] = { #lines - 1, chunks }
    end
    return #lines
  end

  local function add_section(title, right)
    local used = util.display_width(title) + 1
    local right_w = right and right ~= "" and (util.display_width(right) + 1) or 0
    local rule_w = math.max(2, width - used - right_w)
    local chunks = {
      { " " .. title .. " ", "CharmSection" },
      { string.rep("─", rule_w), "CharmSep" },
    }
    if right and right ~= "" then
      chunks[#chunks + 1] = { " " .. right, "CharmFaint" }
    end
    add_line("", chunks)
  end

  -- Header
  local status_badge = "● IDLE"
  local status_hl = "CharmMuted"
  if session then
    if session.status == "paused" then
      status_badge = "● PAUSED"
      status_hl = "CharmWarn"
    elseif session.status == "running" then
      status_badge = "● RUNNING"
      status_hl = "CharmSuccess"
    else
      status_badge = "● STARTING"
      status_hl = "CharmInfo"
    end
  end
  add_line("", {
    { " Debug ", "CharmPrimary" },
    { status_badge, status_hl },
    { "  (e eval • r refresh • q hide)", "CharmFaint" },
  })
  add_line("")

  -- Variables section
  local vars = (session and session.variables) or {}
  add_section("Variables", tostring(#vars))
  if #vars == 0 then
    add_line("", { { "  (pause execution to inspect variables)", "CharmFaint" } })
  else
    for i = 1, math.min(#vars, 40) do
      local v = vars[i]
      local name = util.truncate(v.name, 16)
      local val = util.truncate((v.value or ""):gsub("%s+", " "), math.max(10, width - #name - 6))
      local chunks = {
        { "  " .. name, "CharmPrimary" },
      }
      if v.type and v.type ~= "" then
        local t = util.truncate(v.type, 12)
        chunks[#chunks + 1] = { " :" .. t, "CharmDim" }
      end
      chunks[#chunks + 1] = { " = ", "CharmSep" }
      chunks[#chunks + 1] = { val, "CharmSuccess" }
      add_line("", chunks)
    end
  end
  add_line("")

  -- Call Stack section
  local frames = (session and session.frames) or {}
  add_section("Call Stack", tostring(#frames))
  if #frames == 0 then
    add_line("", { { "  (no active stack frames)", "CharmFaint" } })
  else
    for i, f in ipairs(frames) do
      local is_cur = session and f.id == session.active_frame_id
      local fname = f.name or ("frame #" .. i)
      local file = f.source and f.source.path and vim.fn.fnamemodify(f.source.path, ":t") or ""
      local loc = file ~= "" and (file .. ":" .. (f.line or 1)) or ""
      local row = add_line("", {
        { is_cur and " ▶ " or "   ", is_cur and "CharmSuccess" or "CharmFaint" },
        { util.truncate(fname, 20), is_cur and "CharmSecondary" or "CharmFile" },
        { loc ~= "" and ("  " .. loc) or "", "CharmDim" },
      })
      sidebar_actions[row] = { kind = "frame", frame = f }
    end
  end
  add_line("")

  -- Breakpoints section
  local all_bps = {}
  local sorted_paths = vim.tbl_keys(breakpoints)
  table.sort(sorted_paths)
  for _, p in ipairs(sorted_paths) do
    for _, bp in ipairs(breakpoints[p] or {}) do
      all_bps[#all_bps + 1] = { path = p, line = bp.line, condition = bp.condition }
    end
  end
  add_section("Breakpoints", tostring(#all_bps))
  if #all_bps == 0 then
    add_line("", { { "  (no breakpoints — toggle with <leader>db)", "CharmFaint" } })
  else
    for _, bp in ipairs(all_bps) do
      local is_cond = bp.condition and bp.condition ~= ""
      local label = util.truncate(util.relpath(bp.path), 24) .. ":" .. bp.line
      local chunks = {
        { is_cond and " ◆ " or " ● ", is_cond and "CharmWarn" or "CharmError" },
        { label, "CharmFile" },
      }
      if is_cond then
        chunks[#chunks + 1] = { " [" .. util.truncate(bp.condition, 14) .. "]", "CharmWarn" }
      end
      local row = add_line("", chunks)
      sidebar_actions[row] = { kind = "bp", path = bp.path, line = bp.line }
    end
  end
  add_line("")

  -- Console section
  local console = (session and session.console) or {}
  add_section("Console", tostring(#console))
  if #console == 0 then
    add_line("", { { "  (program output & eval results appear here)", "CharmFaint" } })
  else
    local start_idx = math.max(1, #console - 29)
    for i = start_idx, #console do
      local item = console[i]
      local hl = "CharmDim"
      if item.category == "stderr" or item.category == "error" then
        hl = "CharmError"
      elseif item.category == "eval" then
        hl = "CharmAccent"
      end
      add_line("", { { "  " .. util.truncate(item.text, width - 2), hl } })
    end
  end

  vim.bo[sidebar_buf].modifiable = true
  vim.api.nvim_buf_set_lines(sidebar_buf, 0, -1, false, lines)
  vim.bo[sidebar_buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(sidebar_buf, ui_ns, 0, -1)
  for _, m in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(sidebar_buf, ui_ns, m[1], 0, {
      virt_text = m[2],
      virt_text_pos = "overlay",
      priority = 80,
    })
  end
end

local function open_sidebar()
  if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
    render_sidebar()
    return
  end

  local prev_win = vim.api.nvim_get_current_win()
  if not sidebar_buf or not vim.api.nvim_buf_is_valid(sidebar_buf) then
    sidebar_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[sidebar_buf].buftype = "nofile"
    vim.bo[sidebar_buf].bufhidden = "hide"
    vim.bo[sidebar_buf].swapfile = false
    vim.bo[sidebar_buf].filetype = "charm_dap"
    vim.bo[sidebar_buf].modifiable = false

    local map = function(lhs, fn)
      vim.keymap.set("n", lhs, fn, { buffer = sidebar_buf, nowait = true, silent = true })
    end

    map("<CR>", function()
      local row = vim.api.nvim_win_get_cursor(0)[1]
      local act = sidebar_actions[row]
      if not act then
        return
      end
      if act.kind == "frame" and act.frame then
        local path = act.frame.source and act.frame.source.path
        if path and path ~= "" and vim.fn.filereadable(path) == 1 then
          layout.open_file(path, nil, { lnum = act.frame.line or 1, col = act.frame.column or 1 })
          render_stop_sign(path, act.frame.line or 1)
        end
        fetch_frame_state(act.frame.id)
      elseif act.kind == "bp" then
        layout.open_file(act.path, nil, { lnum = act.line, col = 1 })
      end
    end)

    map("d", function()
      local row = vim.api.nvim_win_get_cursor(0)[1]
      local act = sidebar_actions[row]
      if act and act.kind == "bp" then
        set_or_toggle_bp(act.path, act.line, nil, false)
      end
    end)

    map("e", function()
      M.eval()
    end)

    map("r", function()
      if session and session.status == "paused" then
        refresh_stopped_state(session.thread_id)
      else
        render_sidebar()
      end
    end)

    map("q", function()
      close_sidebar()
    end)
  end

  vim.cmd("botright 44vsplit")
  sidebar_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(sidebar_win, sidebar_buf)
  vim.wo[sidebar_win].winfixwidth = true
  vim.wo[sidebar_win].number = false
  vim.wo[sidebar_win].relativenumber = false
  vim.wo[sidebar_win].signcolumn = "no"
  vim.wo[sidebar_win].foldcolumn = "0"
  vim.wo[sidebar_win].cursorline = true
  vim.wo[sidebar_win].wrap = false
  vim.wo[sidebar_win].list = false
  vim.wo[sidebar_win].winbar = ""

  render_sidebar()

  if prev_win and vim.api.nvim_win_is_valid(prev_win) then
    pcall(vim.api.nvim_set_current_win, prev_win)
  end
end

function M.toggle_ui()
  if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
    close_sidebar()
  else
    open_sidebar()
  end
end

-- ============================================================================
-- Pure-Lua DAP Transport & Client (TCP + stdio)
-- ============================================================================

local function cleanup_session(silent)
  local s = session
  session = nil
  temp_bp = nil
  clear_stop_signs()
  close_toolbar()

  if s then
    s.closed = true
    if s.tcp then
      pcall(function()
        s.tcp:read_stop()
        s.tcp:close()
      end)
    end
    if s.stdin then
      pcall(function()
        s.stdin:close()
      end)
    end
    if s.stdout then
      pcall(function()
        s.stdout:read_stop()
        s.stdout:close()
      end)
    end
    if s.stderr then
      pcall(function()
        s.stderr:read_stop()
        s.stderr:close()
      end)
    end
    if s.proc then
      pcall(function()
        s.proc:kill("sigterm")
        s.proc:close()
      end)
    end
  end

  if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
    render_sidebar()
  end
  if not silent then
    notify("debug session ended", "info")
  end
end

sync_file_breakpoints = function(path, cb)
  if not session or not session.initialized then
    if cb then
      cb()
    end
    return
  end
  local list = breakpoints[path] or {}
  local dap_bps = {}
  for _, bp in ipairs(list) do
    local entry = { line = bp.line }
    if bp.condition and bp.condition ~= "" then
      entry.condition = bp.condition
    end
    dap_bps[#dap_bps + 1] = entry
  end
  if temp_bp and temp_bp.path == path then
    local exists = false
    for _, b in ipairs(dap_bps) do
      if b.line == temp_bp.line then
        exists = true
        break
      end
    end
    if not exists then
      dap_bps[#dap_bps + 1] = { line = temp_bp.line }
    end
  end

  session:request("setBreakpoints", {
    source = { path = path },
    breakpoints = dap_bps,
  }, function()
    if cb then
      cb()
    end
  end)
end

local function sync_all_breakpoints(cb)
  local paths = vim.tbl_keys(breakpoints)
  if temp_bp and temp_bp.path and not breakpoints[temp_bp.path] then
    paths[#paths + 1] = temp_bp.path
  end
  if #paths == 0 then
    if cb then
      cb()
    end
    return
  end
  local remaining = #paths
  for _, p in ipairs(paths) do
    sync_file_breakpoints(p, function()
      remaining = remaining - 1
      if remaining <= 0 and cb then
        cb()
      end
    end)
  end
end

local function create_session(adapter_id, write_fn)
  local s = {
    adapter_id = adapter_id,
    seq = 0,
    pending = {},
    rx_buf = "",
    status = "starting",
    initialized = false,
    thread_id = 1,
    frames = {},
    variables = {},
    console = {},
    closed = false,
  }

  local function send_payload(tbl)
    if s.closed then
      return
    end
    local ok, json = pcall(vim.json.encode, tbl)
    if not ok then
      return
    end
    local frame = "Content-Length: " .. #json .. "\r\n\r\n" .. json
    write_fn(frame)
  end

  function s:request(command, arguments, cb)
    if s.closed then
      if cb then
        cb("session closed", nil)
      end
      return
    end
    s.seq = s.seq + 1
    local id = s.seq
    if cb then
      s.pending[id] = cb
    end
    send_payload({
      seq = id,
      type = "request",
      command = command,
      arguments = arguments or vim.empty_dict(),
    })
  end

  function s:respond(req, success, body, message)
    s.seq = s.seq + 1
    send_payload({
      seq = s.seq,
      type = "response",
      request_seq = req.seq,
      command = req.command,
      success = success,
      body = body or vim.empty_dict(),
      message = message,
    })
  end

  local function handle_message(msg)
    if s.closed or type(msg) ~= "table" then
      return
    end

    if msg.type == "response" then
      local cb = s.pending[msg.request_seq]
      s.pending[msg.request_seq] = nil
      if cb then
        if msg.success then
          cb(nil, msg.body)
        else
          cb(msg.message or (msg.command .. " failed"), msg.body)
        end
      end
    elseif msg.type == "event" then
      local ev = msg.event
      local body = msg.body or {}
      if ev == "initialized" then
        s.initialized = true
        sync_all_breakpoints(function()
          if session == s then
            s:request("configurationDone", {}, function()
              if session == s and s.status == "starting" then
                s.status = "running"
                render_toolbar()
                if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
                  render_sidebar()
                end
              end
            end)
          end
        end)
      elseif ev == "stopped" then
        s.status = "paused"
        s.thread_id = body.threadId or s.thread_id or 1
        if temp_bp then
          local tp = temp_bp.path
          temp_bp = nil
          sync_file_breakpoints(tp)
        end
        render_toolbar()
        refresh_stopped_state(s.thread_id)
      elseif ev == "continued" then
        s.status = "running"
        s.stopped_path = nil
        s.stopped_line = nil
        clear_stop_signs()
        render_toolbar()
        if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
          render_sidebar()
        end
      elseif ev == "output" then
        if body.output and body.output ~= "" then
          append_console(body.output, body.category or "stdout")
        end
      elseif ev == "terminated" or ev == "exited" then
        if session == s then
          cleanup_session(false)
        end
      end
    elseif msg.type == "request" then
      -- Respond cleanly to reverse requests (e.g. runInTerminal)
      s:respond(msg, false, nil, "not supported")
    end
  end

  function s:feed(chunk)
    if s.closed or not chunk or chunk == "" then
      return
    end
    s.rx_buf = s.rx_buf .. chunk
    while true do
      local header_end = s.rx_buf:find("\r\n\r\n", 1, true)
      if not header_end then
        break
      end
      local header = s.rx_buf:sub(1, header_end - 1)
      local len = tonumber(header:match("[Cc]ontent%-[Ll]ength:%s*(%d+)"))
      if not len then
        s.rx_buf = s.rx_buf:sub(header_end + 4)
      else
        local body_start = header_end + 4
        if #s.rx_buf < body_start + len - 1 then
          break
        end
        local payload = s.rx_buf:sub(body_start, body_start + len - 1)
        s.rx_buf = s.rx_buf:sub(body_start + len)
        local ok, decoded = pcall(vim.json.decode, payload)
        if ok and decoded then
          handle_message(decoded)
        end
      end
    end
  end

  return s
end

local function start_dap_handshake(s, launch_args)
  s:request("initialize", {
    clientID = "nvim-charm",
    clientName = "nvim-charm",
    adapterID = s.adapter_id,
    linesStartAt1 = true,
    columnsStartAt1 = true,
    pathFormat = "path",
    supportsVariableType = true,
    supportsRunInTerminalRequest = false,
  }, function(err)
    if err then
      notify("DAP initialize failed: " .. tostring(err), "fail")
      cleanup_session(true)
      return
    end
    s:request("launch", launch_args, function(lerr)
      if lerr then
        notify("DAP launch failed: " .. tostring(lerr), "fail")
        append_console("launch error: " .. tostring(lerr) .. "\n", "error")
        cleanup_session(true)
      end
    end)
  end)
end

local function launch_tcp_adapter(spec)
  local port = find_free_port()
  local args = {}
  for _, a in ipairs(spec.args or {}) do
    args[#args + 1] = tostring(a):gsub("{{port}}", tostring(port))
  end

  local stderr = vim.uv.new_pipe(false)
  local proc = vim.uv.spawn(spec.cmd, {
    args = args,
    cwd = spec.cwd or vim.fn.getcwd(),
    stdio = { nil, nil, stderr },
  }, function(code)
    vim.schedule(function()
      if session and session.proc == proc then
        append_console("adapter exited (code " .. tostring(code) .. ")\n", "stderr")
        cleanup_session(false)
      end
    end)
  end)

  if not proc then
    pcall(function()
      stderr:close()
    end)
    notify("failed to spawn debug adapter: " .. spec.cmd, "fail")
    return
  end

  local tcp = vim.uv.new_tcp()
  local s = create_session(spec.adapter_id, function(frame)
    if tcp and not tcp:is_closing() then
      pcall(function()
        tcp:write(frame)
      end)
    end
  end)
  s.proc = proc
  s.tcp = tcp
  s.stderr = stderr
  session = s

  open_sidebar()
  render_toolbar()

  stderr:read_start(function(_, data)
    if data then
      vim.schedule(function()
        append_console(data, "stderr")
      end)
    end
  end)

  local attempts = 0
  local function try_connect()
    if s.closed or session ~= s then
      return
    end
    attempts = attempts + 1
    tcp:connect("127.0.0.1", port, function(err)
      if err then
        if attempts < 30 and not s.closed then
          pcall(function()
            tcp:close()
          end)
          tcp = vim.uv.new_tcp()
          s.tcp = tcp
          vim.defer_fn(try_connect, 100)
        else
          vim.schedule(function()
            notify("could not connect to " .. spec.adapter_id .. " on port " .. port, "fail")
            cleanup_session(true)
          end)
        end
        return
      end

      tcp:read_start(function(rerr, chunk)
        if rerr or not chunk then
          vim.schedule(function()
            if session == s then
              cleanup_session(false)
            end
          end)
          return
        end
        vim.schedule(function()
          s:feed(chunk)
        end)
      end)

      vim.schedule(function()
        start_dap_handshake(s, spec.launch)
      end)
    end)
  end

  vim.defer_fn(try_connect, 120)
end

local function launch_stdio_adapter(spec)
  local stdin = vim.uv.new_pipe(false)
  local stdout = vim.uv.new_pipe(false)
  local stderr = vim.uv.new_pipe(false)

  local proc = vim.uv.spawn(spec.cmd, {
    args = spec.args or {},
    cwd = spec.cwd or vim.fn.getcwd(),
    stdio = { stdin, stdout, stderr },
  }, function(code)
    vim.schedule(function()
      if session and session.proc == proc then
        append_console("adapter exited (code " .. tostring(code) .. ")\n", "stderr")
        cleanup_session(false)
      end
    end)
  end)

  if not proc then
    pcall(function()
      stdin:close()
      stdout:close()
      stderr:close()
    end)
    notify("failed to spawn debug adapter: " .. spec.cmd, "fail")
    return
  end

  local s = create_session(spec.adapter_id, function(frame)
    if stdin and not stdin:is_closing() then
      pcall(function()
        stdin:write(frame)
      end)
    end
  end)
  s.proc = proc
  s.stdin = stdin
  s.stdout = stdout
  s.stderr = stderr
  session = s

  open_sidebar()
  render_toolbar()

  stdout:read_start(function(err, chunk)
    if err or not chunk then
      vim.schedule(function()
        if session == s then
          cleanup_session(false)
        end
      end)
      return
    end
    vim.schedule(function()
      s:feed(chunk)
    end)
  end)

  stderr:read_start(function(_, data)
    if data then
      vim.schedule(function()
        append_console(data, "stderr")
      end)
    end
  end)

  start_dap_handshake(s, spec.launch)
end

local function launch_spec(spec)
  if session then
    cleanup_session(true)
  end
  last_spec = spec
  if spec.transport == "stdio" then
    launch_stdio_adapter(spec)
  else
    launch_tcp_adapter(spec)
  end
end

-- ============================================================================
-- Auto-Detected Language Adapters (Go, Rust, C/C++, Python, JS/TS)
-- ============================================================================

local function detect_nearest_go_test(buf, lnum)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, lnum, false)
  for i = #lines, 1, -1 do
    local name = lines[i]:match("^func%s+(Test[%w_]+)%s*%(")
      or lines[i]:match("^func%s+(Benchmark[%w_]+)%s*%(")
    if name then
      return name
    end
  end
  return nil
end

local function start_go_session(buf, file, lnum)
  local dlv = find_bin("dlv")
  if not dlv then
    notify("delve (dlv) not found in PATH or mason/bin", "fail")
    return
  end
  local dir = vim.fn.fnamemodify(file, ":h")
  local is_test = file:match("_test%.go$") ~= nil
  local nearest_test = is_test and detect_nearest_go_test(buf, lnum) or nil

  local function run_mode(mode, test_name)
    local launch = {
      type = "go",
      request = "launch",
      mode = mode,
      program = dir,
    }
    if mode == "test" and test_name then
      launch.args = { "-test.run", "^" .. test_name .. "$" }
    end
    launch_spec({
      adapter_id = "go",
      transport = "tcp",
      cmd = dlv,
      args = { "dap", "--listen=127.0.0.1:{{port}}" },
      cwd = dir,
      launch = launch,
    })
  end

  if is_test and nearest_test then
    require("charm.ui.picker").open({
      title = "debug go",
      items = {
        { text = "Debug nearest test (" .. nearest_test .. ")", mode = "test", test = nearest_test },
        { text = "Debug all tests in package", mode = "test", test = nil },
        { text = "Debug package (main)", mode = "debug", test = nil },
      },
      on_close = function(res)
        if res and res.item then
          run_mode(res.item.mode, res.item.test)
        end
      end,
    })
  else
    run_mode(is_test and "test" or "debug", nil)
  end
end

local function start_rust_session(file)
  local codelldb = find_bin("codelldb")
  if not codelldb then
    notify("codelldb not found in PATH or mason/bin", "fail")
    return
  end
  local cargo_toml = vim.fs.find("Cargo.toml", { upward = true, path = vim.fn.fnamemodify(file, ":h") })[1]
  local root = cargo_toml and vim.fn.fnamemodify(cargo_toml, ":h") or vim.fn.getcwd()
  notify("building rust target with debug symbols...", "info")

  vim.system({ "cargo", "build", "--message-format=json" }, { cwd = root, text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        notify("cargo build failed (exit " .. tostring(res.code) .. ")", "fail")
        return
      end
      local binary = nil
      for _, line in ipairs(vim.split(res.stdout or "", "\n", { plain = true })) do
        local ok, obj = pcall(vim.json.decode, line)
        if ok and type(obj) == "table" and obj.reason == "compiler-artifact" and obj.executable then
          binary = obj.executable
        end
      end
      if not binary or vim.fn.executable(binary) == 0 then
        notify("no debuggable rust executable found", "fail")
        return
      end
      launch_spec({
        adapter_id = "lldb",
        transport = "tcp",
        cmd = codelldb,
        args = { "--port", "{{port}}" },
        cwd = root,
        launch = {
          type = "lldb",
          request = "launch",
          program = binary,
          cwd = root,
          args = {},
          stopOnEntry = false,
        },
      })
    end)
  end)
end

local function start_c_cpp_session(ft, file)
  local codelldb = find_bin("codelldb")
  if not codelldb then
    notify("codelldb not found in PATH or mason/bin", "fail")
    return
  end
  local compiler = (ft == "cpp" or ft == "cxx") and (find_bin("g++") or find_bin("clang++"))
    or (find_bin("gcc") or find_bin("clang"))
  if not compiler then
    notify("no C/C++ compiler found in PATH", "fail")
    return
  end
  local out = "/tmp/charm-dap-" .. vim.fn.fnamemodify(file, ":t:r")
  notify("compiling " .. vim.fn.fnamemodify(file, ":t") .. " with -g...", "info")

  vim.system({ compiler, "-g", "-O0", file, "-o", out }, { text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        notify("compile failed: " .. util.truncate(vim.trim(res.stderr or ""), 60), "fail")
        return
      end
      launch_spec({
        adapter_id = "lldb",
        transport = "tcp",
        cmd = codelldb,
        args = { "--port", "{{port}}" },
        cwd = vim.fn.fnamemodify(file, ":h"),
        launch = {
          type = "lldb",
          request = "launch",
          program = out,
          cwd = vim.fn.fnamemodify(file, ":h"),
          args = {},
          stopOnEntry = false,
        },
      })
    end)
  end)
end

local function find_debugpy_python()
  local mason_py = vim.fn.expand("~/.local/share/nvim/mason/packages/debugpy/venv/bin/python")
  if vim.fn.executable(mason_py) == 1 then
    return mason_py
  end
  local py = find_bin("python3") or find_bin("python")
  if not py then
    return nil
  end
  local check = vim.system({ py, "-c", "import debugpy" }):wait()
  if check.code == 0 then
    return py
  end
  return nil
end

local function start_python_session(file)
  local py = find_debugpy_python()
  if not py then
    notify("debugpy not installed (pip install debugpy)", "fail")
    return
  end
  launch_spec({
    adapter_id = "python",
    transport = "stdio",
    cmd = py,
    args = { "-m", "debugpy.adapter" },
    cwd = vim.fn.fnamemodify(file, ":h"),
    launch = {
      type = "python",
      request = "launch",
      program = file,
      cwd = vim.fn.fnamemodify(file, ":h"),
      console = "internalConsole",
      justMyCode = true,
    },
  })
end

local function start_js_session(ft, file)
  local adapter = find_bin("js-debug-adapter")
  if not adapter then
    notify("js-debug-adapter not found in PATH or mason/bin", "fail")
    return
  end
  local runtime = (ft == "typescript" or ft == "typescriptreact") and (find_bin("tsx") or find_bin("ts-node") or "node")
    or "node"
  launch_spec({
    adapter_id = "pwa-node",
    transport = "tcp",
    cmd = adapter,
    args = { "{{port}}" },
    cwd = vim.fn.fnamemodify(file, ":h"),
    launch = {
      type = "pwa-node",
      request = "launch",
      name = "Launch file",
      program = file,
      runtimeExecutable = runtime,
      cwd = vim.fn.fnamemodify(file, ":h"),
      console = "internalConsole",
    },
  })
end

local function start_session_for_current_buf()
  local buf = vim.api.nvim_get_current_buf()
  local ft = vim.bo[buf].filetype
  local file = norm_path(vim.api.nvim_buf_get_name(buf))
  local lnum = vim.api.nvim_win_get_cursor(0)[1]

  if file == "" or vim.bo[buf].buftype ~= "" then
    notify("open a source file to start debugging", "warn")
    return
  end

  if ft == "go" then
    start_go_session(buf, file, lnum)
  elseif ft == "rust" then
    start_rust_session(file)
  elseif ft == "c" or ft == "cpp" or ft == "cxx" then
    start_c_cpp_session(ft, file)
  elseif ft == "python" then
    start_python_session(file)
  elseif ft == "javascript" or ft == "javascriptreact" or ft == "typescript" or ft == "typescriptreact" then
    start_js_session(ft, file)
  else
    notify("no built-in debug adapter for filetype: " .. (ft ~= "" and ft or "unknown"), "warn")
  end
end

-- ============================================================================
-- Public Control API
-- ============================================================================

function M.is_active()
  return session ~= nil and not session.closed
end

function M.continue()
  if not M.is_active() then
    start_session_for_current_buf()
    return
  end
  if session.status ~= "paused" then
    notify("debugger is already running", "info")
    return
  end
  session:request("continue", { threadId = session.thread_id or 1 }, function(err)
    if err then
      notify("continue failed: " .. tostring(err), "fail")
      return
    end
    if session then
      session.status = "running"
      clear_stop_signs()
      render_toolbar()
      if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
        render_sidebar()
      end
    end
  end)
end

local function step_cmd(command, label)
  if not M.is_active() then
    notify("no active debug session", "warn")
    return
  end
  if session.status ~= "paused" then
    notify("debugger must be paused to " .. label, "warn")
    return
  end
  session:request(command, { threadId = session.thread_id or 1 }, function(err)
    if err then
      notify(label .. " failed: " .. tostring(err), "fail")
    end
  end)
end

function M.step_over()
  step_cmd("next", "step over")
end

function M.step_into()
  step_cmd("stepIn", "step into")
end

function M.step_out()
  step_cmd("stepOut", "step out")
end

function M.run_to_cursor()
  if not M.is_active() then
    local buf = vim.api.nvim_get_current_buf()
    local path = norm_path(vim.api.nvim_buf_get_name(buf))
    local lnum = vim.api.nvim_win_get_cursor(0)[1]
    if path ~= "" then
      temp_bp = { path = path, line = lnum }
    end
    start_session_for_current_buf()
    return
  end
  if session.status ~= "paused" then
    notify("debugger must be paused to run to cursor", "warn")
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  local path = norm_path(vim.api.nvim_buf_get_name(buf))
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  if path == "" or vim.bo[buf].buftype ~= "" then
    notify("place cursor in a source file", "warn")
    return
  end
  temp_bp = { path = path, line = lnum }
  sync_file_breakpoints(path, function()
    M.continue()
  end)
end

function M.eval(expr)
  if not M.is_active() then
    notify("no active debug session", "warn")
    return
  end

  local function do_eval(expression)
    expression = vim.trim(expression or "")
    if expression == "" then
      return
    end
    session:request("evaluate", {
      expression = expression,
      frameId = session.active_frame_id,
      context = "repl",
    }, function(err, body)
      if err then
        local msg = "eval error: " .. tostring(err)
        append_console(expression .. " => " .. msg .. "\n", "error")
        notify(msg, "fail")
        return
      end
      local res = body and body.result or "(nil)"
      append_console(expression .. " => " .. res .. "\n", "eval")
      notify(expression .. " = " .. util.truncate(res:gsub("%s+", " "), 60), "okay")
    end)
  end

  if expr and expr ~= "" then
    do_eval(expr)
    return
  end

  local default = ""
  local cur_buf = vim.api.nvim_get_current_buf()
  if vim.bo[cur_buf].filetype ~= "charm_dap" and vim.bo[cur_buf].buftype == "" then
    default = vim.fn.expand("<cword>") or ""
  end

  require("charm.ui.input").ask({
    prompt = "evaluate expression",
    default = default,
    placeholder = "e.g. len(items) or user.Name",
  }, function(val)
    if val then
      do_eval(val)
    end
  end)
end

function M.terminate()
  if not M.is_active() then
    close_toolbar()
    return
  end
  local s = session
  s:request("disconnect", { terminateDebuggee = true }, function()
    if session == s then
      cleanup_session(false)
    end
  end)
  vim.defer_fn(function()
    if session == s then
      cleanup_session(false)
    end
  end, 400)
end

function M.restart()
  if not last_spec then
    M.continue()
    return
  end
  local spec = last_spec
  if M.is_active() then
    cleanup_session(true)
    vim.defer_fn(function()
      launch_spec(spec)
    end, 150)
  else
    launch_spec(spec)
  end
end

function M.setup()
  ensure_hl()
  load_breakpoints()
  refresh_all_bp_signs()

  local group = vim.api.nvim_create_augroup("charm_dap", { clear = true })

  vim.api.nvim_create_autocmd({ "BufReadPost", "BufWinEnter" }, {
    group = group,
    callback = function(args)
      render_bp_signs(args.buf)
    end,
  })

  vim.api.nvim_create_autocmd("DirChanged", {
    group = group,
    callback = function()
      load_breakpoints()
      refresh_all_bp_signs()
      if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
        render_sidebar()
      end
    end,
  })

  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = ensure_hl,
  })

  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      if session then
        render_toolbar()
      end
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      if M.is_active() then
        cleanup_session(true)
      end
    end,
  })
end

return M
