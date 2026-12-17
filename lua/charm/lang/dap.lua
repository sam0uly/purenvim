local layout = require("charm.core.layout")
local util = require("charm.core.util")

local M = {}

local bp_ns = vim.api.nvim_create_namespace("charm_dap_bp")
local stop_ns = vim.api.nvim_create_namespace("charm_dap_stop")
local virt_ns = vim.api.nvim_create_namespace("charm_dap_virt")
local ui_ns = vim.api.nvim_create_namespace("charm_dap_ui")
local bar_ns = vim.api.nvim_create_namespace("charm_dap_toolbar")
local hover_ns = vim.api.nvim_create_namespace("charm_dap_hover")
local sidebar_hover_ns = vim.api.nvim_create_namespace("charm_dap_sidebar_hover")

-- Persistent breakpoints for current project: { [abs_path] = { { line = N, condition = "..." }, ... } }
local breakpoints = {}
local temp_bp = nil -- { path = "...", line = N } for run_to_cursor

-- Persistent watches for current project: { { expr = "...", value = nil, type = nil, err = nil }, ... }
local watches = {}

-- Persistent console log (survives build errors before a DAP session starts)
local console_log = {}

-- Active debug session & build state
local session = nil
local last_spec = nil
local build_status = nil -- non-nil string while compiling (e.g. "BUILDING")

-- UI handles & state
local sidebar_buf = nil
local sidebar_win = nil
local toolbar_buf = nil
local toolbar_win = nil
local hover_win = nil
local hover_buf = nil
local sidebar_actions = {} -- { [1-based line] = { kind = ... } }
local sidebar_hover_lnum = nil
local toolbar_buttons = {} -- { { start_col = N, end_col = N, action = fn }, ... }

local collapsed = {
  watches = false,
  variables = false,
  stack = false,
  breakpoints = false,
  console = false,
}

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

local function watch_store_path()
  return util.data_dir() .. "/watches.json"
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
    vim.fn.expand("~/.cargo/bin/" .. name),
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

local function parse_cli_args(raw)
  local args = {}
  if not raw or raw == "" then
    return args
  end
  local cur = {}
  local quote = nil
  local i = 1
  local len = #raw
  while i <= len do
    local ch = raw:sub(i, i)
    if quote then
      if ch == "\\" and quote == '"' and i < len then
        i = i + 1
        cur[#cur + 1] = raw:sub(i, i)
      elseif ch == quote then
        quote = nil
      else
        cur[#cur + 1] = ch
      end
    else
      if ch == '"' or ch == "'" then
        quote = ch
      elseif ch:match("%s") then
        if #cur > 0 then
          args[#args + 1] = table.concat(cur)
          cur = {}
        end
      else
        cur[#cur + 1] = ch
      end
    end
    i = i + 1
  end
  if #cur > 0 then
    args[#args + 1] = table.concat(cur)
  end
  return args
end

local function ensure_hl()
  local ok, bg_hl = pcall(vim.api.nvim_get_hl, 0, { name = "CharmFloat", link = false })
  local bg = (ok and bg_hl and bg_hl.bg) or nil
  vim.api.nvim_set_hl(0, "CharmDapBorder", { fg = "#6B50FF", bg = bg })

  local ok_s, s_hl = pcall(vim.api.nvim_get_hl, 0, { name = "CharmString", link = false })
  if not ok_s or not s_hl or vim.tbl_isempty(s_hl) then
    vim.api.nvim_set_hl(0, "CharmString", { link = "String" })
  end

  local ok_n, n_hl = pcall(vim.api.nvim_get_hl, 0, { name = "CharmNumber", link = false })
  if not ok_n or not n_hl or vim.tbl_isempty(n_hl) then
    vim.api.nvim_set_hl(0, "CharmNumber", { link = "Number" })
  end
end

local function value_hl(val, vtype)
  local s = vim.trim(tostring(val or ""))
  local t = tostring(vtype or ""):lower()
  if s == "" then
    return "CharmFaint"
  end
  if s:match('^".*"$') or s:match("^'.*'$") or s:match("^`.*`$") or t:find("string", 1, true) or t == "str" then
    return "CharmString"
  end
  if
    s:match("^%-?%d+%.?%d*$")
    or s:match("^0[xX]%x+$")
    or t:find("int", 1, true)
    or t:find("float", 1, true)
    or t:find("usize", 1, true)
    or t:find("isize", 1, true)
    or t:find("double", 1, true)
  then
    return "CharmNumber"
  end
  return "CharmAccent"
end

-- Forward declarations for UI + DAP sync
local render_toolbar
local render_sidebar
local open_sidebar
local sync_file_breakpoints
local evaluate_all_watches

-- ============================================================================
-- Persistent Breakpoints & Watches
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

local function save_watches()
  local all = util.read_json(watch_store_path())
  if type(all) ~= "table" then
    all = {}
  end
  local exprs = {}
  for _, w in ipairs(watches) do
    if w.expr and w.expr ~= "" then
      exprs[#exprs + 1] = w.expr
    end
  end
  all[project_root()] = exprs
  util.write_json(watch_store_path(), all)
end

local function load_watches()
  watches = {}
  local all = util.read_json(watch_store_path())
  if type(all) ~= "table" then
    return
  end
  local proj = all[project_root()]
  if type(proj) ~= "table" then
    return
  end
  for _, expr in ipairs(proj) do
    if type(expr) == "string" and expr ~= "" then
      watches[#watches + 1] = { expr = expr }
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
  if not session or session.status ~= "paused" or not session.stopped_path then
    return
  end
  local target = norm_path(session.stopped_path)
  local var_map = {}
  for _, v in ipairs(session.variables or {}) do
    if v.name and v.name ~= "" and v.value and v.value ~= "" then
      var_map[v.name] = v.value
    end
  end
  for _, w in ipairs(watches) do
    if w.expr and w.expr:match("^[%a_][%w_]*$") and w.value and w.value ~= "" and not var_map[w.expr] then
      var_map[w.expr] = w.value
    end
  end
  if vim.tbl_isempty(var_map) then
    return
  end

  local stopped_lnum = session.stopped_line or 1

  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win) then
      local buf = vim.api.nvim_win_get_buf(win)
      if norm_path(vim.api.nvim_buf_get_name(buf)) == target then
        vim.api.nvim_buf_clear_namespace(buf, virt_ns, 0, -1)
        local max_line = vim.api.nvim_buf_line_count(buf)
        local top = math.max(1, math.min(vim.fn.line("w0", win), max_line))
        local bot = math.max(top, math.min(vim.fn.line("w$", win), max_line))
        -- Focus around the stopped line within the visible viewport
        top = math.max(top, stopped_lnum - 40)
        bot = math.min(bot, stopped_lnum + 40)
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
-- Console Helpers
-- ============================================================================

local function clear_console()
  console_log = {}
  if session then
    session.console = console_log
  end
end

local function append_console(text, category)
  local raw = tostring(text or ""):gsub("\r", "")
  local split = vim.split(raw, "\n", { plain = true })
  for i, line in ipairs(split) do
    if i < #split or line ~= "" then
      console_log[#console_log + 1] = { text = line, category = category or "stdout" }
    end
  end
  if #console_log > 300 then
    local trimmed = {}
    for i = #console_log - 299, #console_log do
      trimmed[#trimmed + 1] = console_log[i]
    end
    console_log = trimmed
  end
  if session then
    session.console = console_log
  end
  if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
    render_sidebar()
  end
end

local function show_build_error(title, output)
  build_status = nil
  render_toolbar()
  collapsed.console = false
  append_console("── " .. title .. " ──\n", "error")
  if output and vim.trim(output) ~= "" then
    append_console(output .. "\n", "stderr")
  else
    append_console("(no compiler output captured)\n", "stderr")
  end
  open_sidebar()
  notify(title .. " — see Debug Console", "fail")
end

-- ============================================================================
-- Clickable Floating Top Debug Toolbar
-- ============================================================================

local function close_toolbar()
  if toolbar_win and vim.api.nvim_win_is_valid(toolbar_win) then
    pcall(vim.api.nvim_win_close, toolbar_win, true)
  end
  toolbar_win = nil
  toolbar_buttons = {}
  if toolbar_buf and vim.api.nvim_buf_is_valid(toolbar_buf) then
    pcall(vim.api.nvim_buf_delete, toolbar_buf, { force = true })
  end
  toolbar_buf = nil
end

local function find_editor_win()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win) and win ~= toolbar_win and win ~= sidebar_win and win ~= hover_win then
      local cfg = vim.api.nvim_win_get_config(win)
      if not cfg or cfg.relative == "" then
        return win
      end
    end
  end
  return nil
end

local function handle_toolbar_click()
  local mp = vim.fn.getmousepos()
  local clicked_col = mp and mp.wincol or 0
  local target_action = nil
  for _, btn in ipairs(toolbar_buttons) do
    if clicked_col >= btn.start_col and clicked_col <= btn.end_col then
      target_action = btn.action
      break
    end
  end
  local ed = find_editor_win()
  if ed and vim.api.nvim_win_is_valid(ed) then
    pcall(vim.api.nvim_set_current_win, ed)
  end
  if target_action then
    vim.schedule(target_action)
  end
end

render_toolbar = function()
  if not util.has_ui() or (not session and not build_status) then
    close_toolbar()
    return
  end
  ensure_hl()

  local status_text = "⋯ STARTING"
  local status_hl = "CharmInfo"
  if build_status then
    status_text = "⋯ " .. build_status
    status_hl = "CharmInfo"
  elseif session then
    if session.status == "paused" then
      local loc = ""
      if session.stopped_path and session.stopped_line then
        loc = " " .. vim.fn.fnamemodify(session.stopped_path, ":t") .. ":" .. session.stopped_line
      end
      status_text = "● PAUSED" .. loc
      status_hl = "CharmWarn"
    elseif session.status == "running" then
      status_text = "● RUNNING"
      status_hl = "CharmSuccess"
    end
  end

  local chunks = {}
  toolbar_buttons = {}
  local cur_col = 1 -- 1-based display column

  local function push_chunk(text, hl)
    chunks[#chunks + 1] = { text, hl }
    cur_col = cur_col + util.display_width(text)
  end

  local function push_btn(label, hl, action)
    local start_col = cur_col
    push_chunk(label, hl)
    local end_col = cur_col - 1
    toolbar_buttons[#toolbar_buttons + 1] = {
      start_col = start_col,
      end_col = end_col,
      action = action,
    }
  end

  push_chunk(" ", "CharmFloat")
  push_chunk(status_text, status_hl)
  push_chunk("  │  ", "CharmSep")

  push_btn("[▶ F5]", "CharmSuccess", function()
    M.continue()
  end)
  push_chunk(" ", "CharmFloat")
  push_btn("[⏭ F10]", "CharmHintKey", function()
    M.step_over()
  end)
  push_chunk(" ", "CharmFloat")
  push_btn("[⬇ F11]", "CharmHintKey", function()
    M.step_into()
  end)
  push_chunk(" ", "CharmFloat")
  push_btn("[⬆ S-F11]", "CharmHintKey", function()
    M.step_out()
  end)
  push_chunk(" ", "CharmFloat")
  push_btn("[↻]", "CharmInfo", function()
    M.restart()
  end)
  push_chunk(" ", "CharmFloat")
  push_btn("[■]", "CharmError", function()
    M.terminate()
  end)
  push_chunk(" ", "CharmFloat")

  local total_w = cur_col - 1
  local width = math.min(vim.o.columns - 4, math.max(36, total_w))
  local col = math.max(0, math.floor((vim.o.columns - (width + 2)) / 2))
  local has_tabline = vim.o.showtabline == 2 or (vim.o.showtabline == 1 and #vim.api.nvim_list_tabpages() > 1)
  local row = has_tabline and 1 or 0

  if not toolbar_buf or not vim.api.nvim_buf_is_valid(toolbar_buf) then
    toolbar_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[toolbar_buf].buftype = "nofile"
    vim.bo[toolbar_buf].bufhidden = "wipe"
    vim.bo[toolbar_buf].swapfile = false
    vim.bo[toolbar_buf].filetype = "charm_dap_toolbar"

    local bmap = function(lhs, fn)
      vim.keymap.set("n", lhs, fn, { buffer = toolbar_buf, nowait = true, silent = true })
    end
    bmap("<LeftMouse>", handle_toolbar_click)
    bmap("<F5>", function()
      M.continue()
    end)
    bmap("<F10>", function()
      M.step_over()
    end)
    bmap("<F11>", function()
      M.step_into()
    end)
    bmap("<S-F11>", function()
      M.step_out()
    end)
    bmap("q", function()
      local ed = find_editor_win()
      if ed and vim.api.nvim_win_is_valid(ed) then
        pcall(vim.api.nvim_set_current_win, ed)
      end
    end)
  end

  vim.bo[toolbar_buf].modifiable = true
  vim.api.nvim_buf_set_lines(toolbar_buf, 0, -1, false, { string.rep(" ", width) })
  vim.bo[toolbar_buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(toolbar_buf, bar_ns, 0, -1)
  vim.api.nvim_buf_set_extmark(toolbar_buf, bar_ns, 0, 0, {
    virt_text = chunks,
    virt_text_pos = "overlay",
    priority = 100,
  })

  local cfg = {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = 1,
    style = "minimal",
    border = "rounded",
    zindex = 55,
    focusable = true,
  }

  if toolbar_win and vim.api.nvim_win_is_valid(toolbar_win) then
    pcall(vim.api.nvim_win_set_config, toolbar_win, cfg)
  else
    local ok, win = pcall(vim.api.nvim_open_win, toolbar_buf, false, cfg)
    if ok then
      toolbar_win = win
      vim.wo[win].winhighlight = "Normal:CharmFloat,NormalFloat:CharmFloat,FloatBorder:CharmDapBorder"
      vim.wo[win].wrap = false
      vim.wo[win].cursorline = false
    end
  end
end

-- ============================================================================
-- Hover Popup (M.hover)
-- ============================================================================

local function close_hover()
  if hover_win and vim.api.nvim_win_is_valid(hover_win) then
    pcall(vim.api.nvim_win_close, hover_win, true)
  end
  hover_win = nil
  if hover_buf and vim.api.nvim_buf_is_valid(hover_buf) then
    pcall(vim.api.nvim_buf_delete, hover_buf, { force = true })
  end
  hover_buf = nil
end

local function show_hover_popup(expr, result, vtype, err_msg)
  close_hover()
  if not util.has_ui() then
    return
  end
  ensure_hl()

  local lines = {}
  local marks = {}

  local function push(chunks)
    lines[#lines + 1] = ""
    marks[#marks + 1] = { #lines - 1, chunks }
  end

  if err_msg then
    push({
      { " " .. expr .. " ", "CharmKey" },
      { "— ", "CharmSep" },
      { util.truncate(tostring(err_msg), 60), "CharmError" },
      { " ", "CharmFloat" },
    })
  else
    local header = {
      { " " .. expr, "CharmKey" },
    }
    if vtype and vtype ~= "" then
      header[#header + 1] = { " :" .. util.truncate(vtype, 32), "CharmFaint" }
    end
    header[#header + 1] = { " ", "CharmFloat" }
    push(header)

    local raw_lines = vim.split(tostring(result or "(nil)"):gsub("\r", ""), "\n", { plain = true })
    local max_show = math.min(#raw_lines, 16)
    local vhl = value_hl(result, vtype)
    for i = 1, max_show do
      push({
        { " " .. util.truncate(raw_lines[i], 74) .. " ", vhl },
      })
    end
    if #raw_lines > max_show then
      push({
        { " … (" .. (#raw_lines - max_show) .. " more lines) ", "CharmFaint" },
      })
    end
  end

  local width = 20
  for _, m in ipairs(marks) do
    local w = 0
    for _, c in ipairs(m[2]) do
      w = w + util.display_width(c[1])
    end
    if w > width then
      width = w
    end
  end
  width = math.min(math.max(24, width), math.max(24, vim.o.columns - 6))
  local height = #lines

  hover_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[hover_buf].buftype = "nofile"
  vim.bo[hover_buf].bufhidden = "wipe"
  vim.bo[hover_buf].swapfile = false
  vim.bo[hover_buf].filetype = "charm_dap_hover"

  vim.bo[hover_buf].modifiable = true
  vim.api.nvim_buf_set_lines(hover_buf, 0, -1, false, lines)
  vim.bo[hover_buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(hover_buf, hover_ns, 0, -1)
  for _, m in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(hover_buf, hover_ns, m[1], 0, {
      virt_text = m[2],
      virt_text_pos = "overlay",
      priority = 90,
    })
  end

  local ok, win = pcall(vim.api.nvim_open_win, hover_buf, false, {
    relative = "cursor",
    row = 1,
    col = 0,
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    zindex = 60,
    focusable = true,
  })
  if not ok then
    close_hover()
    return
  end
  hover_win = win
  vim.wo[win].winhighlight = "Normal:CharmFloat,NormalFloat:CharmFloat,FloatBorder:CharmDapBorder"
  vim.wo[win].wrap = false

  for _, key in ipairs({ "<Esc>", "q" }) do
    vim.keymap.set("n", key, close_hover, { buffer = hover_buf, nowait = true, silent = true })
  end

  local origin_buf = vim.api.nvim_get_current_buf()
  local grp = vim.api.nvim_create_augroup("charm_dap_hover_close", { clear = true })
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "InsertEnter", "BufLeave" }, {
    group = grp,
    buffer = origin_buf,
    once = true,
    callback = function()
      close_hover()
      pcall(vim.api.nvim_del_augroup_by_id, grp)
    end,
  })
end

local function get_visual_or_word()
  local mode = vim.fn.mode()
  if mode == "v" or mode == "V" or mode == "\22" then
    local start_pos = vim.fn.getpos("v")
    local end_pos = vim.fn.getpos(".")
    local srow, scol = start_pos[2], start_pos[3]
    local erow, ecol = end_pos[2], end_pos[3]
    if srow > erow or (srow == erow and scol > ecol) then
      srow, erow = erow, srow
      scol, ecol = ecol, scol
    end
    local lines = vim.api.nvim_buf_get_lines(0, srow - 1, erow, false)
    if #lines > 0 then
      if #lines == 1 then
        lines[1] = lines[1]:sub(scol, ecol)
      else
        lines[1] = lines[1]:sub(scol)
        lines[#lines] = lines[#lines]:sub(1, ecol)
      end
      local text = vim.trim(table.concat(lines, " "))
      if text ~= "" then
        return text
      end
    end
  end
  return vim.trim(vim.fn.expand("<cword>") or "")
end

function M.hover(expr)
  if not M.is_active() then
    notify("no active debug session", "warn")
    return
  end
  if session.status ~= "paused" then
    notify("pause execution to inspect values", "info")
    return
  end
  local expression = vim.trim(expr or get_visual_or_word())
  if expression == "" then
    notify("place cursor on a variable or select an expression", "info")
    return
  end
  session:request("evaluate", {
    expression = expression,
    frameId = session.active_frame_id,
    context = "hover",
  }, function(err, body)
    if err then
      show_hover_popup(expression, nil, nil, err)
      return
    end
    local res = body and body.result or "(nil)"
    local vtype = body and body.type or nil
    show_hover_popup(expression, res, vtype, nil)
  end)
end

-- ============================================================================
-- Watches & Variable Tree State
-- ============================================================================

evaluate_all_watches = function()
  if not session or session.status ~= "paused" or #watches == 0 then
    if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
      render_sidebar()
    end
    return
  end
  local s = session
  local frame_id = s.active_frame_id
  local pending = #watches
  for _, w in ipairs(watches) do
    s:request("evaluate", {
      expression = w.expr,
      frameId = frame_id,
      context = "watch",
    }, function(err, body)
      if session ~= s then
        return
      end
      if err then
        w.value = nil
        w.type = nil
        w.err = tostring(err)
      else
        w.value = body and body.result or "(nil)"
        w.type = body and body.type or ""
        w.err = nil
      end
      pending = pending - 1
      if pending <= 0 then
        if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
          render_sidebar()
        end
        render_inline_vars()
      end
    end)
  end
end

function M.add_watch(expr)
  local function commit(val)
    val = vim.trim(val or "")
    if val == "" then
      return
    end
    for _, w in ipairs(watches) do
      if w.expr == val then
        notify("watch already exists: " .. val, "info")
        return
      end
    end
    watches[#watches + 1] = { expr = val }
    save_watches()
    collapsed.watches = false
    if session and session.status == "paused" then
      evaluate_all_watches()
    elseif sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
      render_sidebar()
    end
    notify("added watch: " .. val, "okay")
  end

  if expr and expr ~= "" then
    commit(expr)
    return
  end

  local default = ""
  local cur_buf = vim.api.nvim_get_current_buf()
  if vim.bo[cur_buf].filetype ~= "charm_dap" and vim.bo[cur_buf].buftype == "" then
    default = vim.fn.expand("<cword>") or ""
  end

  require("charm.ui.input").ask({
    prompt = "add watch expression",
    default = default,
    placeholder = "e.g. len(items) or user.Name",
  }, function(val)
    if val then
      commit(val)
    end
  end)
end

local function toggle_var_node(node, force_expand)
  if not session or not node or not node.variablesReference or node.variablesReference <= 0 then
    return
  end
  session.expanded_vars = session.expanded_vars or {}
  local is_open = session.expanded_vars[node.key] == true

  if is_open and not force_expand then
    session.expanded_vars[node.key] = nil
    render_sidebar()
    return
  end

  session.expanded_vars[node.key] = true
  if node.children then
    render_sidebar()
    return
  end

  node.loading = true
  render_sidebar()

  local s = session
  s:request("variables", { variablesReference = node.variablesReference }, function(err, body)
    if session ~= s then
      return
    end
    node.loading = false
    local kids = {}
    if not err and body and type(body.variables) == "table" then
      for idx, v in ipairs(body.variables) do
        local cname = v.name or ("[" .. idx .. "]")
        kids[#kids + 1] = {
          scope = node.scope,
          name = cname,
          type = v.type or "",
          value = v.value or "",
          variablesReference = v.variablesReference or 0,
          depth = (node.depth or 0) + 1,
          key = node.key .. "." .. cname .. "#" .. idx,
          parent = node,
        }
      end
    end
    node.children = kids
    if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
      render_sidebar()
    end
  end)
end

local function fetch_frame_state(frame_id)
  if not session or not frame_id then
    return
  end
  local s = session
  s.active_frame_id = frame_id
  s.variables = {}
  s.expanded_vars = {}
  s:request("scopes", { frameId = frame_id }, function(err, body)
    if session ~= s then
      return
    end
    if err or not body or type(body.scopes) ~= "table" then
      if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
        render_sidebar()
      end
      evaluate_all_watches()
      return
    end
    local scopes = body.scopes
    local pending = 0
    local collected = {}

    local function done_one()
      pending = pending - 1
      if pending <= 0 and session == s then
        s.variables = collected
        if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
          render_sidebar()
        end
        render_inline_vars()
        evaluate_all_watches()
      end
    end

    for s_idx, sc in ipairs(scopes) do
      if sc.variablesReference and sc.variablesReference > 0 and not sc.expensive then
        pending = pending + 1
        s:request("variables", { variablesReference = sc.variablesReference }, function(verr, vbody)
          if not verr and vbody and type(vbody.variables) == "table" then
            for v_idx, v in ipairs(vbody.variables) do
              local vname = v.name or ""
              collected[#collected + 1] = {
                scope = sc.name or "Locals",
                name = vname,
                type = v.type or "",
                value = v.value or "",
                variablesReference = v.variablesReference or 0,
                depth = 0,
                key = (sc.name or "s" .. s_idx) .. "::" .. vname .. "#" .. v_idx,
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
      evaluate_all_watches()
    end
  end)
end

local function refresh_stopped_state(thread_id)
  if not session then
    return
  end
  local s = session
  thread_id = thread_id or s.thread_id or 1
  s.thread_id = thread_id
  s:request("stackTrace", { threadId = thread_id, startFrame = 0, levels = 25 }, function(err, body)
    if session ~= s then
      return
    end
    if err or not body or type(body.stackFrames) ~= "table" then
      return
    end
    s.frames = body.stackFrames
    local top = s.frames[1]
    if top then
      local path = top.source and top.source.path or nil
      local line = top.line or 1
      s.stopped_path = path
      s.stopped_line = line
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

-- ============================================================================
-- IDE-Grade Interactive Crush Debug Sidebar
-- ============================================================================

local function clear_sidebar_hover()
  sidebar_hover_lnum = nil
  if sidebar_buf and vim.api.nvim_buf_is_valid(sidebar_buf) then
    pcall(vim.api.nvim_buf_clear_namespace, sidebar_buf, sidebar_hover_ns, 0, -1)
  end
end

local function set_sidebar_hover(lnum)
  if not sidebar_buf or not vim.api.nvim_buf_is_valid(sidebar_buf) then
    return
  end
  if not sidebar_win or not vim.api.nvim_win_is_valid(sidebar_win) then
    return
  end
  if not lnum or not sidebar_actions[lnum] then
    clear_sidebar_hover()
    return
  end
  if sidebar_hover_lnum == lnum then
    return
  end
  sidebar_hover_lnum = lnum
  pcall(vim.api.nvim_buf_clear_namespace, sidebar_buf, sidebar_hover_ns, 0, -1)
  pcall(vim.api.nvim_buf_set_extmark, sidebar_buf, sidebar_hover_ns, lnum - 1, 0, {
    line_hl_group = "CursorLine",
    priority = 30,
  })
end

local function close_sidebar()
  clear_sidebar_hover()
  if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
    pcall(vim.api.nvim_win_close, sidebar_win, true)
  end
  sidebar_win = nil
end

render_sidebar = function()
  if not sidebar_buf or not vim.api.nvim_buf_is_valid(sidebar_buf) then
    return
  end
  if not sidebar_win or not vim.api.nvim_win_is_valid(sidebar_win) then
    return
  end
  ensure_hl()

  local width = math.max(32, vim.api.nvim_win_get_width(sidebar_win) - 2)
  local lines = {}
  local marks = {}
  sidebar_actions = {}
  clear_sidebar_hover()

  local function add_line(text, chunks)
    lines[#lines + 1] = text or ""
    if chunks then
      marks[#marks + 1] = { #lines - 1, chunks }
    end
    return #lines
  end

  local function add_section(id, title, right)
    local is_collapsed = collapsed[id] == true
    local icon = is_collapsed and "▸" or "▾"
    local label = " " .. icon .. " " .. title .. " "
    local used = util.display_width(label)
    local right_w = right and right ~= "" and (util.display_width(right) + 1) or 0
    local rule_w = math.max(2, width - used - right_w)
    local chunks = {
      { label, "CharmSection" },
      { string.rep("─", rule_w), "CharmSep" },
    }
    if right and right ~= "" then
      chunks[#chunks + 1] = { " " .. right, "CharmFaint" }
    end
    local row = add_line("", chunks)
    sidebar_actions[row] = { kind = "section", id = id }
    return not is_collapsed
  end

  -- Header
  local status_badge = "● IDLE"
  local status_hl = "CharmMuted"
  if build_status then
    status_badge = "⋯ " .. build_status
    status_hl = "CharmInfo"
  elseif session then
    if session.status == "paused" then
      status_badge = "● PAUSED"
      status_hl = "CharmWarn"
    elseif session.status == "running" then
      status_badge = "● RUNNING"
      status_hl = "CharmSuccess"
    else
      status_badge = "⋯ STARTING"
      status_hl = "CharmInfo"
    end
  end
  add_line("", {
    { " Debug ", "CharmPrimary" },
    { status_badge, status_hl },
  })
  add_line("", {
    { " w", "CharmHintKey" },
    { " watch", "CharmHintDesc" },
    { " • ", "CharmSep" },
    { "e", "CharmHintKey" },
    { " eval", "CharmHintDesc" },
    { " • ", "CharmSep" },
    { "d", "CharmHintKey" },
    { " del", "CharmHintDesc" },
    { " • ", "CharmSep" },
    { "q", "CharmHintKey" },
    { " hide", "CharmHintDesc" },
  })
  add_line("")

  -- 1. Watches
  if add_section("watches", "Watches", tostring(#watches)) then
    if #watches == 0 then
      add_line("", { { "  (press w to add a watch expression)", "CharmFaint" } })
    else
      for idx, w in ipairs(watches) do
        local expr = util.truncate(w.expr, 18)
        local chunks = {
          { "  " .. expr, "CharmKey" },
          { " = ", "CharmSep" },
        }
        if w.err then
          chunks[#chunks + 1] = { util.truncate(w.err:gsub("%s+", " "), math.max(8, width - #expr - 6)), "CharmError" }
        elseif w.value ~= nil then
          local vtext = util.truncate(tostring(w.value):gsub("%s+", " "), math.max(8, width - #expr - 6))
          chunks[#chunks + 1] = { vtext, value_hl(w.value, w.type) }
        else
          chunks[#chunks + 1] = { "(pause to evaluate)", "CharmFaint" }
        end
        local row = add_line("", chunks)
        sidebar_actions[row] = { kind = "watch", index = idx }
      end
    end
  end
  add_line("")

  -- 2. Variables (Interactive Expandable Tree)
  local vars = (session and session.variables) or {}
  local expanded_map = (session and session.expanded_vars) or {}
  if add_section("variables", "Variables", tostring(#vars)) then
    if #vars == 0 then
      add_line("", { { "  (pause execution to inspect variables)", "CharmFaint" } })
    else
      local rendered_count = 0
      local max_rows = 120

      local function render_var_node(node)
        if rendered_count >= max_rows then
          return
        end
        rendered_count = rendered_count + 1
        local depth = node.depth or 0
        local indent = string.rep("  ", depth + 1)
        local has_kids = (node.variablesReference or 0) > 0
        local is_open = has_kids and expanded_map[node.key] == true
        local twisty = has_kids and (is_open and "▾ " or "▸ ") or "  "

        local prefix_w = util.display_width(indent) + 2
        local name = util.truncate(node.name or "", math.max(8, math.min(18, width - prefix_w - 8)))
        local chunks = {
          { indent .. twisty, has_kids and "CharmPrimary" or "CharmFaint" },
          { name, "CharmKey" },
        }
        local used_w = prefix_w + util.display_width(name)

        if node.type and node.type ~= "" and width - used_w > 14 then
          local tstr = " :" .. util.truncate(node.type, 12)
          chunks[#chunks + 1] = { tstr, "CharmFaint" }
          used_w = used_w + util.display_width(tstr)
        end

        local val_raw = node.loading and "loading…" or (node.value or ""):gsub("%s+", " ")
        local avail = math.max(6, width - used_w - 3)
        chunks[#chunks + 1] = { " = ", "CharmSep" }
        chunks[#chunks + 1] = {
          util.truncate(val_raw, avail),
          node.loading and "CharmFaint" or value_hl(node.value, node.type),
        }

        local row = add_line("", chunks)
        sidebar_actions[row] = { kind = "var", node = node }

        if is_open and node.children then
          if #node.children == 0 then
            add_line("", { { indent .. "    (empty)", "CharmFaint" } })
          else
            for _, child in ipairs(node.children) do
              render_var_node(child)
            end
          end
        end
      end

      for _, v in ipairs(vars) do
        render_var_node(v)
      end
    end
  end
  add_line("")

  -- 3. Call Stack
  local frames = (session and session.frames) or {}
  if add_section("stack", "Call Stack", tostring(#frames)) then
    if #frames == 0 then
      add_line("", { { "  (no active stack frames)", "CharmFaint" } })
    else
      for i, f in ipairs(frames) do
        local is_cur = session and f.id == session.active_frame_id
        local fname = f.name or ("frame #" .. i)
        local file = f.source and f.source.path and vim.fn.fnamemodify(f.source.path, ":t") or ""
        local loc = file ~= "" and (file .. ":" .. (f.line or 1)) or ""
        local idx_label = "#" .. i .. " "
        local row = add_line("", {
          { is_cur and "▶ " or "  ", is_cur and "CharmSuccess" or "CharmFaint" },
          { idx_label, "CharmFaint" },
          { util.truncate(fname, 18), is_cur and "CharmSecondary" or "CharmFile" },
          { loc ~= "" and ("  " .. util.truncate(loc, math.max(8, width - 26))) or "", "CharmFaint" },
        })
        sidebar_actions[row] = { kind = "frame", frame = f }
      end
    end
  end
  add_line("")

  -- 4. Breakpoints
  local all_bps = {}
  local sorted_paths = vim.tbl_keys(breakpoints)
  table.sort(sorted_paths)
  for _, p in ipairs(sorted_paths) do
    for _, bp in ipairs(breakpoints[p] or {}) do
      all_bps[#all_bps + 1] = { path = p, line = bp.line, condition = bp.condition }
    end
  end
  if add_section("breakpoints", "Breakpoints", tostring(#all_bps)) then
    if #all_bps == 0 then
      add_line("", { { "  (no breakpoints — toggle with F9 / <leader>db)", "CharmFaint" } })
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
  end
  add_line("")

  -- 5. Console
  if add_section("console", "Console", tostring(#console_log)) then
    if #console_log == 0 then
      add_line("", { { "  (program output, build errors & evals appear here)", "CharmFaint" } })
    else
      local start_idx = math.max(1, #console_log - 39)
      for i = start_idx, #console_log do
        local item = console_log[i]
        local hl = "CharmDim"
        if item.category == "stderr" or item.category == "error" then
          hl = "CharmError"
        elseif item.category == "eval_expr" then
          hl = "CharmKey"
        elseif item.category == "eval" then
          hl = "CharmAccent"
        end
        add_line("", { { "  " .. util.truncate(item.text, width - 2), hl } })
      end
    end
  end

  local cur_pos = vim.api.nvim_win_get_cursor(sidebar_win)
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

  if cur_pos and cur_pos[1] then
    local clamped = math.max(1, math.min(cur_pos[1], #lines))
    pcall(vim.api.nvim_win_set_cursor, sidebar_win, { clamped, 0 })
  end
end

local function activate_sidebar_row(row)
  local act = sidebar_actions[row]
  if not act then
    return
  end
  if act.kind == "section" then
    collapsed[act.id] = not collapsed[act.id]
    render_sidebar()
  elseif act.kind == "var" and act.node then
    toggle_var_node(act.node, false)
  elseif act.kind == "frame" and act.frame then
    local path = act.frame.source and act.frame.source.path
    if path and path ~= "" and vim.fn.filereadable(path) == 1 then
      layout.open_file(path, nil, { lnum = act.frame.line or 1, col = act.frame.column or 1 })
      render_stop_sign(path, act.frame.line or 1)
    end
    fetch_frame_state(act.frame.id)
  elseif act.kind == "bp" then
    layout.open_file(act.path, nil, { lnum = act.line, col = 1 })
  end
end

open_sidebar = function()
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
      activate_sidebar_row(row)
    end)

    map("<LeftMouse>", function()
      local mp = vim.fn.getmousepos()
      if mp and mp.winid == sidebar_win and mp.line and mp.line >= 1 then
        pcall(vim.api.nvim_set_current_win, sidebar_win)
        local max_l = vim.api.nvim_buf_line_count(sidebar_buf)
        local target = math.max(1, math.min(mp.line, max_l))
        pcall(vim.api.nvim_win_set_cursor, sidebar_win, { target, 0 })
        activate_sidebar_row(target)
      end
    end)

    map("<MouseMove>", function()
      local mp = vim.fn.getmousepos()
      if mp and mp.winid == sidebar_win and mp.line and mp.line >= 1 then
        set_sidebar_hover(mp.line)
      else
        clear_sidebar_hover()
      end
    end)

    map("<PageDown>", "<C-f>")
    map("<PageUp>", "<C-b>")

    vim.api.nvim_create_autocmd({ "BufLeave", "WinLeave" }, {
      buffer = sidebar_buf,
      callback = clear_sidebar_hover,
    })

    map("l", function()
      local row = vim.api.nvim_win_get_cursor(0)[1]
      local act = sidebar_actions[row]
      if not act then
        return
      end
      if act.kind == "section" then
        if collapsed[act.id] then
          collapsed[act.id] = false
          render_sidebar()
        end
      elseif act.kind == "var" and act.node then
        toggle_var_node(act.node, true)
      end
    end)

    map("h", function()
      local row = vim.api.nvim_win_get_cursor(0)[1]
      local act = sidebar_actions[row]
      if not act then
        return
      end
      if act.kind == "section" then
        if not collapsed[act.id] then
          collapsed[act.id] = true
          render_sidebar()
        end
      elseif act.kind == "var" and act.node and session then
        session.expanded_vars = session.expanded_vars or {}
        if session.expanded_vars[act.node.key] then
          session.expanded_vars[act.node.key] = nil
          render_sidebar()
        elseif act.node.parent then
          session.expanded_vars[act.node.parent.key] = nil
          render_sidebar()
        end
      end
    end)

    map("w", function()
      M.add_watch()
    end)

    map("d", function()
      local row = vim.api.nvim_win_get_cursor(0)[1]
      local act = sidebar_actions[row]
      if not act then
        return
      end
      if act.kind == "bp" then
        set_or_toggle_bp(act.path, act.line, nil, false)
      elseif act.kind == "watch" and act.index and watches[act.index] then
        local removed = table.remove(watches, act.index)
        save_watches()
        render_sidebar()
        notify("removed watch: " .. (removed.expr or ""), "info")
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

    map("<F5>", function()
      M.continue()
    end)
    map("<F10>", function()
      M.step_over()
    end)
    map("<F11>", function()
      M.step_into()
    end)
    map("<S-F11>", function()
      M.step_out()
    end)
  end

  vim.cmd("botright 46vsplit")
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
  build_status = nil
  close_hover()
  clear_stop_signs()
  close_toolbar()

  for _, w in ipairs(watches) do
    w.value = nil
    w.type = nil
    w.err = nil
  end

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
    expanded_vars = {},
    console = console_log,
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
        close_hover()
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
      append_console("DAP initialize failed: " .. tostring(err) .. "\n", "error")
      notify("DAP initialize failed: " .. tostring(err), "fail")
      cleanup_session(true)
      return
    end
    s:request("launch", launch_args, function(lerr)
      if lerr then
        append_console("DAP launch failed: " .. tostring(lerr) .. "\n", "error")
        notify("DAP launch failed: " .. tostring(lerr), "fail")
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
            append_console("could not connect to " .. spec.adapter_id .. " on port " .. port .. "\n", "error")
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
  build_status = nil
  clear_console()
  last_spec = spec
  if spec.transport == "stdio" then
    launch_stdio_adapter(spec)
  else
    launch_tcp_adapter(spec)
  end
end

-- ============================================================================
-- Zero-Config Language Detection & Interactive Launch Picker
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

local function detect_nearest_rust_test(buf, lnum)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, lnum, false)
  for i = #lines, 1, -1 do
    local fn = lines[i]:match("^%s*f?n%s+([%w_]+)%s*%(")
    if fn and i > 1 then
      for j = i - 1, math.max(1, i - 4), -1 do
        if lines[j]:match("#%[.*test.*%]") then
          return fn
        end
      end
    end
  end
  return nil
end

local function detect_nearest_pytest(buf, lnum)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, lnum, false)
  for i = #lines, 1, -1 do
    local name = lines[i]:match("^%s*async%s+def%s+(test_[%w_]+)%s*%(")
      or lines[i]:match("^%s*def%s+(test_[%w_]+)%s*%(")
    if name then
      return name
    end
  end
  return nil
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

local function require_codelldb()
  local bin = find_bin("codelldb")
  if not bin then
    notify("codelldb not found — install codelldb (:MasonInstall codelldb)", "fail")
    return nil
  end
  return bin
end

local function prompt_custom_binary_lldb(default_cwd)
  local codelldb = require_codelldb()
  if not codelldb then
    return
  end
  require("charm.ui.input").ask({
    prompt = "path to binary (optional args after space)",
    default = default_cwd .. "/",
    placeholder = "/path/to/binary --flag value",
  }, function(val)
    if not val or vim.trim(val) == "" then
      return
    end
    local parts = parse_cli_args(val)
    local bin = table.remove(parts, 1)
    if not bin or vim.fn.executable(bin) == 0 then
      notify("binary is not executable: " .. tostring(bin), "fail")
      return
    end
    launch_spec({
      adapter_id = "lldb",
      transport = "tcp",
      cmd = codelldb,
      args = { "--port", "{{port}}" },
      cwd = default_cwd,
      launch = {
        type = "lldb",
        request = "launch",
        program = norm_path(bin),
        cwd = default_cwd,
        args = parts,
        stopOnEntry = false,
      },
    })
  end)
end

local function run_cargo_build_and_debug(root, is_test, test_filter)
  local codelldb = require_codelldb()
  if not codelldb then
    return
  end
  clear_console()
  build_status = is_test and "BUILDING TESTS" or "BUILDING"
  render_toolbar()
  if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
    render_sidebar()
  end

  local cmd = is_test and { "cargo", "test", "--no-run", "--message-format=json" }
    or { "cargo", "build", "--message-format=json" }

  vim.system(cmd, { cwd = root, text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        local err_lines = {}
        for _, line in ipairs(vim.split(res.stdout or "", "\n", { plain = true })) do
          local ok, obj = pcall(vim.json.decode, line)
          if ok and type(obj) == "table" and obj.reason == "compiler-message" and obj.message and obj.message.rendered then
            err_lines[#err_lines + 1] = obj.message.rendered
          end
        end
        local detail = #err_lines > 0 and table.concat(err_lines, "\n") or (res.stderr or "")
        show_build_error("cargo build failed (exit " .. tostring(res.code) .. ")", detail)
        return
      end

      local binary = nil
      for _, line in ipairs(vim.split(res.stdout or "", "\n", { plain = true })) do
        local ok, obj = pcall(vim.json.decode, line)
        if ok and type(obj) == "table" and obj.reason == "compiler-artifact" and obj.executable then
          if is_test then
            if obj.profile and obj.profile.test then
              binary = obj.executable
            elseif not binary then
              binary = obj.executable
            end
          else
            binary = obj.executable
          end
        end
      end

      if not binary or vim.fn.executable(binary) == 0 then
        show_build_error("no debuggable rust executable found", res.stderr or "")
        return
      end

      local args = {}
      if is_test and test_filter then
        args = { test_filter, "--exact", "--nocapture" }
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
          args = args,
          stopOnEntry = false,
        },
      })
    end)
  end)
end

local function compile_and_debug_c_cpp(ft, file)
  local codelldb = require_codelldb()
  if not codelldb then
    return
  end
  local is_cpp = ft == "cpp" or ft == "cxx"
  local compiler = is_cpp and (find_bin("g++") or find_bin("clang++")) or (find_bin("gcc") or find_bin("clang"))
  if not compiler then
    notify("no C/C++ compiler found — install gcc or clang", "fail")
    return
  end

  local out = "/tmp/charm-dap-" .. vim.fn.fnamemodify(file, ":t:r")
  local dir = vim.fn.fnamemodify(file, ":h")
  clear_console()
  build_status = "BUILDING"
  render_toolbar()
  if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
    render_sidebar()
  end

  vim.system({ compiler, "-g", "-O0", file, "-o", out }, { cwd = dir, text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        local detail = (res.stderr and res.stderr ~= "" and res.stderr) or (res.stdout or "")
        show_build_error(vim.fn.fnamemodify(compiler, ":t") .. " compile failed (exit " .. tostring(res.code) .. ")", detail)
        return
      end
      launch_spec({
        adapter_id = "lldb",
        transport = "tcp",
        cmd = codelldb,
        args = { "--port", "{{port}}" },
        cwd = dir,
        launch = {
          type = "lldb",
          request = "launch",
          program = out,
          cwd = dir,
          args = {},
          stopOnEntry = false,
        },
      })
    end)
  end)
end

local function build_go_targets(buf, file, lnum)
  local dir = vim.fn.fnamemodify(file, ":h")
  local fname = vim.fn.fnamemodify(file, ":t")
  local nearest_test = detect_nearest_go_test(buf, lnum)

  local function run_dlv(mode, program, args)
    local dlv = find_bin("dlv")
    if not dlv then
      notify("dlv not found — install dlv (go install github.com/go-delve/delve/cmd/dlv@latest)", "fail")
      return
    end
    local launch = {
      type = "go",
      request = "launch",
      mode = mode,
      program = program,
    }
    if args and #args > 0 then
      launch.args = args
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

  local test_label = nearest_test and ("Debug nearest test (" .. nearest_test .. ")") or "Debug nearest test (all in pkg)"
  return {
    {
      text = "Debug current file",
      sub = fname,
      run = function()
        run_dlv("debug", file, nil)
      end,
    },
    {
      text = "Debug package (.)",
      sub = util.relpath(dir),
      run = function()
        run_dlv("debug", dir, nil)
      end,
    },
    {
      text = test_label,
      sub = "dlv test",
      run = function()
        local targs = nearest_test and { "-test.run", "^" .. nearest_test .. "$" } or nil
        run_dlv("test", dir, targs)
      end,
    },
    {
      text = "Debug with custom args...",
      sub = "dlv debug",
      run = function()
        require("charm.ui.input").ask({
          prompt = "go program arguments",
          placeholder = "e.g. --port 8080 --verbose",
        }, function(val)
          if val == nil then
            return
          end
          run_dlv("debug", dir, parse_cli_args(val))
        end)
      end,
    },
  }
end

local function build_rust_targets(buf, file, lnum)
  local cargo_toml = vim.fs.find("Cargo.toml", { upward = true, path = vim.fn.fnamemodify(file, ":h") })[1]
  local root = cargo_toml and vim.fn.fnamemodify(cargo_toml, ":h") or vim.fn.getcwd()
  local nearest = detect_nearest_rust_test(buf, lnum)
  return {
    {
      text = "Build & Debug cargo binary",
      sub = "cargo build",
      run = function()
        run_cargo_build_and_debug(root, false, nil)
      end,
    },
    {
      text = nearest and ("Debug cargo test (" .. nearest .. ")") or "Debug cargo test",
      sub = "cargo test",
      run = function()
        run_cargo_build_and_debug(root, true, nearest)
      end,
    },
    {
      text = "Debug custom binary...",
      sub = "codelldb",
      run = function()
        prompt_custom_binary_lldb(root)
      end,
    },
  }
end

local function build_c_cpp_targets(ft, file)
  local fname = vim.fn.fnamemodify(file, ":t")
  local dir = vim.fn.fnamemodify(file, ":h")
  return {
    {
      text = "Compile (-g) & Debug current file",
      sub = fname,
      run = function()
        compile_and_debug_c_cpp(ft, file)
      end,
    },
    {
      text = "Debug custom binary...",
      sub = "codelldb",
      run = function()
        prompt_custom_binary_lldb(dir)
      end,
    },
  }
end

local function build_python_targets(buf, file, lnum)
  local dir = vim.fn.fnamemodify(file, ":h")
  local fname = vim.fn.fnamemodify(file, ":t")
  local nearest = detect_nearest_pytest(buf, lnum)

  local function run_py(launch_opts)
    local py = find_debugpy_python()
    if not py then
      notify("debugpy not found — install debugpy (pip install debugpy or :MasonInstall debugpy)", "fail")
      return
    end
    launch_spec({
      adapter_id = "python",
      transport = "stdio",
      cmd = py,
      args = { "-m", "debugpy.adapter" },
      cwd = dir,
      launch = launch_opts,
    })
  end

  return {
    {
      text = "Debug current script",
      sub = fname,
      run = function()
        run_py({
          type = "python",
          request = "launch",
          program = file,
          cwd = dir,
          console = "internalConsole",
          justMyCode = true,
        })
      end,
    },
    {
      text = nearest and ("Debug pytest nearest (" .. nearest .. ")") or "Debug pytest nearest",
      sub = "pytest",
      run = function()
        local pargs = { "-s", file }
        if nearest then
          pargs = { "-s", "-k", nearest, file }
        end
        run_py({
          type = "python",
          request = "launch",
          module = "pytest",
          args = pargs,
          cwd = dir,
          console = "internalConsole",
          justMyCode = true,
        })
      end,
    },
    {
      text = "Debug with custom args...",
      sub = fname,
      run = function()
        require("charm.ui.input").ask({
          prompt = "python script arguments",
          placeholder = "e.g. --input data.csv --limit 10",
        }, function(val)
          if val == nil then
            return
          end
          run_py({
            type = "python",
            request = "launch",
            program = file,
            args = parse_cli_args(val),
            cwd = dir,
            console = "internalConsole",
            justMyCode = true,
          })
        end)
      end,
    },
  }
end

local function build_js_targets(ft, file)
  local dir = vim.fn.fnamemodify(file, ":h")
  local fname = vim.fn.fnamemodify(file, ":t")
  local is_ts = ft == "typescript" or ft == "typescriptreact"
  return {
    {
      text = "Debug current file",
      sub = fname,
      run = function()
        local adapter = find_bin("js-debug-adapter")
        if not adapter then
          notify("js-debug-adapter not found — install js-debug-adapter (:MasonInstall js-debug-adapter)", "fail")
          return
        end
        local runtime = is_ts and (find_bin("tsx") or find_bin("ts-node") or "node") or "node"
        launch_spec({
          adapter_id = "pwa-node",
          transport = "tcp",
          cmd = adapter,
          args = { "{{port}}" },
          cwd = dir,
          launch = {
            type = "pwa-node",
            request = "launch",
            name = "Launch file",
            program = file,
            runtimeExecutable = runtime,
            cwd = dir,
            console = "internalConsole",
          },
        })
      end,
    },
  }
end

local function detect_project_language()
  local cwd = vim.fn.getcwd()
  if vim.fn.filereadable(cwd .. "/go.mod") == 1 then
    return "go"
  elseif vim.fn.filereadable(cwd .. "/Cargo.toml") == 1 then
    return "rust"
  elseif vim.fn.filereadable(cwd .. "/pyproject.toml") == 1 or vim.fn.filereadable(cwd .. "/requirements.txt") == 1 then
    return "python"
  elseif vim.fn.filereadable(cwd .. "/package.json") == 1 then
    return "javascript"
  end
  return nil
end

local function open_launch_picker()
  local buf = vim.api.nvim_get_current_buf()
  local ft = vim.bo[buf].filetype
  local file = norm_path(vim.api.nvim_buf_get_name(buf))
  local lnum = vim.api.nvim_win_get_cursor(0)[1]

  if file == "" or vim.bo[buf].buftype ~= "" then
    local fallback_ft = detect_project_language()
    if fallback_ft == "rust" then
      ft = "rust"
      file = vim.fn.getcwd() .. "/Cargo.toml"
    elseif fallback_ft == "go" then
      ft = "go"
      file = vim.fn.getcwd() .. "/main.go"
    else
      notify("open a source file to start debugging", "warn")
      return
    end
  end

  local items = nil
  if ft == "go" then
    items = build_go_targets(buf, file, lnum)
  elseif ft == "rust" then
    items = build_rust_targets(buf, file, lnum)
  elseif ft == "c" or ft == "cpp" or ft == "cxx" then
    items = build_c_cpp_targets(ft, file)
  elseif ft == "python" then
    items = build_python_targets(buf, file, lnum)
  elseif ft == "javascript" or ft == "javascriptreact" or ft == "typescript" or ft == "typescriptreact" then
    items = build_js_targets(ft, file)
  else
    notify("no built-in debug adapter for filetype: " .. (ft ~= "" and ft or "unknown"), "warn")
    return
  end

  require("charm.ui.picker").open({
    title = "Start Debugging",
    items = items,
    on_close = function(res)
      if res and res.item and type(res.item.run) == "function" then
        res.item.run()
      end
    end,
  })
end

-- ============================================================================
-- Public Control API
-- ============================================================================

function M.is_active()
  return session ~= nil and not session.closed
end

function M.continue()
  if not M.is_active() then
    open_launch_picker()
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
      close_hover()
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
  close_hover()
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
    if path ~= "" and vim.bo[buf].buftype == "" then
      temp_bp = { path = path, line = lnum }
    end
    open_launch_picker()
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
    collapsed.console = false
    append_console("> " .. expression .. "\n", "eval_expr")
    session:request("evaluate", {
      expression = expression,
      frameId = session.active_frame_id,
      context = "repl",
    }, function(err, body)
      if err then
        local msg = "eval error: " .. tostring(err)
        append_console("= " .. msg .. "\n", "error")
        notify(msg, "fail")
        return
      end
      local res = body and body.result or "(nil)"
      append_console("= " .. res .. "\n", "eval")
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
    build_status = nil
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
  load_watches()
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
      load_watches()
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
      if session or build_status then
        render_toolbar()
      end
      if sidebar_win and vim.api.nvim_win_is_valid(sidebar_win) then
        render_sidebar()
      end
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      if session then
        cleanup_session(true)
      end
    end,
  })
end

return M
