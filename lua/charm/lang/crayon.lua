local core_state = require("charm.core.state")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_crayon")
local group = vim.api.nvim_create_augroup("charm_crayon", { clear = true })

local SKIP_FT = {
  charm_dash = true,
  charm_explorer = true,
  charm_picker = true,
  charm_input = true,
  charm_help = true,
  charm_menu = true,
  charm_dap = true,
  charm_forge = true,
  charm_glow = true,
  charm_lazygit = true,
  charm_twig = true,
  charm_modal = true,
  charm_whichkey = true,
  charm_cmdline = true,
  charm_terminal = true,
  charm_crush = true,
}

local ALLOW_SPECIAL_FT = {
  charm_forge_preview = true,
  charm_preview = true,
  diff = true,
  patch = true,
  git = true,
  gitcommit = true,
  gitconfig = true,
  gitrebase = true,
}

local MAX_BYTES = 2 * 1024 * 1024
local MAX_LINES = 25000
local DEBOUNCE_MS = 25
local PRIORITY = 115

local state = {
  enabled = true,
  job = nil,
  bin = nil,
  bin_checked = false,
  seq = 0,
  stdout_buf = "",
  pending = {},
  timers = {},
  latest_req = {},
  active_bufs = {},
}

local function resolve_bin()
  if state.bin_checked then
    return state.bin
  end
  state.bin_checked = true
  local home = vim.uv.os_homedir() or ""
  local candidates = {
    vim.fn.stdpath("data") .. "/bin/crayon-nvim",
    home ~= "" and (home .. "/.local/share/nvim-charm/bin/crayon-nvim") or "",
    vim.fn.exepath("crayon-nvim"),
  }
  for _, path in ipairs(candidates) do
    if path and path ~= "" and vim.fn.executable(path) == 1 then
      state.bin = path
      return path
    end
  end
  return nil
end

function M.available()
  return resolve_bin() ~= nil
end

function M.bin_path()
  return resolve_bin()
end

local function syntax_engine()
  local eng = core_state.get("lang.syntax_engine")
  if eng == "crayon" or eng == "treesitter" or eng == "builtin" or eng == "auto" then
    return eng
  end
  return "auto"
end

local function engine_allows_crayon()
  local eng = syntax_engine()
  return eng == "auto" or eng == "crayon"
end

local function is_active()
  return state.enabled and engine_allows_crayon() and M.available()
end

local function apply_fallback_syntax(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  if vim.bo[buf].buftype ~= "" then
    return
  end
  local ft = vim.bo[buf].filetype or ""
  if ft == "" or SKIP_FT[ft] or ft:sub(1, 6) == "charm_" then
    return
  end
  local eng = syntax_engine()
  if eng == "builtin" then
    if vim.treesitter.highlighter and vim.treesitter.highlighter.active[buf] then
      pcall(vim.treesitter.stop, buf)
    end
    pcall(function()
      vim.bo[buf].syntax = ft
    end)
    return
  end
  local ok = pcall(vim.treesitter.start, buf)
  if not ok then
    pcall(function()
      vim.bo[buf].syntax = ft
    end)
  end
end

local function stop_timer(buf)
  local t = state.timers[buf]
  if t then
    state.timers[buf] = nil
    if not t:is_closing() then
      pcall(function()
        t:stop()
        t:close()
      end)
    end
  end
end

local function should_highlight(buf, opts)
  if not is_active() then
    return false
  end
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  if not vim.api.nvim_buf_is_loaded(buf) then
    return false
  end
  local ft = (opts and opts.ft) or vim.bo[buf].filetype or ""
  if not (opts and opts.force) and SKIP_FT[ft] then
    return false
  end
  local bt = vim.bo[buf].buftype
  if bt ~= "" and not ALLOW_SPECIAL_FT[ft] and not (opts and opts.force) then
    return false
  end
  local count = vim.api.nvim_buf_line_count(buf)
  if count == 0 or count > MAX_LINES then
    return false
  end
  return true
end

local function apply_response(resp)
  if type(resp) ~= "table" or not resp.id then
    return
  end
  local meta = state.pending[resp.id]
  state.pending[resp.id] = nil
  if not meta then
    return
  end
  local buf = meta.buf
  if not is_active() or not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if state.latest_req[buf] ~= resp.id then
    return
  end
  if meta.tick and vim.api.nvim_buf_get_changedtick(buf) ~= meta.tick then
    return
  end

  local row_offset = meta.row_offset or 0
  local col_offset = meta.col_offset or 0
  local end_row = meta.end_row or -1

  if not resp.lang or resp.lang == "" or type(resp.lines) ~= "table" then
    vim.api.nvim_buf_clear_namespace(buf, ns, row_offset, end_row)
    state.active_bufs[buf] = nil
    return
  end

  -- Disable built-in regex :syntax and Treesitter highlighter on buffers
  -- highlighted by Crayon so Crayon remains the single source of truth for
  -- syntax colors (code and diffs).
  if not meta.keep_syntax then
    if vim.treesitter.highlighter and vim.treesitter.highlighter.active[buf] then
      pcall(vim.treesitter.stop, buf)
    end
    if vim.bo[buf].syntax ~= "" then
      pcall(function()
        vim.bo[buf].syntax = ""
      end)
    end
  end

  vim.api.nvim_buf_clear_namespace(buf, ns, row_offset, end_row)
  local line_count = vim.api.nvim_buf_line_count(buf)
  local buf_lines = vim.api.nvim_buf_get_lines(buf, row_offset, end_row == -1 and line_count or math.min(end_row, line_count), false)
  local prio = meta.priority or PRIORITY

  for i, spans in ipairs(resp.lines) do
    local target_row = row_offset + i - 1
    if target_row >= line_count then
      break
    end
    local line_text = buf_lines[i]
    local line_len = line_text and #line_text or 0
    if type(spans) == "table" and line_len > 0 then
      for _, sp in ipairs(spans) do
        local s = (tonumber(sp[1]) or 0) + col_offset
        local e = (tonumber(sp[2]) or 0) + col_offset
        local cls = sp[3]
        if cls and cls ~= "" and cls ~= "Plain" and s < line_len and e > s then
          if s < 0 then
            s = 0
          end
          if e > line_len then
            e = line_len
          end
          pcall(vim.api.nvim_buf_set_extmark, buf, ns, target_row, s, {
            end_row = target_row,
            end_col = e,
            hl_group = "Crayon" .. cls,
            priority = prio,
          })
        end
      end
    end
  end

  state.active_bufs[buf] = resp.lang
end

local function handle_stdout(data)
  if type(data) ~= "table" then
    return
  end
  for i, chunk in ipairs(data) do
    if i == 1 then
      state.stdout_buf = state.stdout_buf .. chunk
    else
      local line = state.stdout_buf
      state.stdout_buf = chunk
      if line ~= "" then
        local ok, resp = pcall(vim.json.decode, line)
        if ok and resp then
          apply_response(resp)
        end
      end
    end
  end
end

local function ensure_job()
  if state.job and state.job > 0 then
    return state.job
  end
  local bin = resolve_bin()
  if not bin then
    return nil
  end
  state.stdout_buf = ""
  local job = vim.fn.jobstart({ bin }, {
    stdin = "pipe",
    stdout_buffered = false,
    on_stdout = function(_, data)
      handle_stdout(data)
    end,
    on_exit = function()
      state.job = nil
      state.stdout_buf = ""
      state.pending = {}
    end,
  })
  if job and job > 0 then
    state.job = job
    return job
  end
  return nil
end

function M.highlight_buf(buf, opts)
  buf = buf or vim.api.nvim_get_current_buf()
  opts = opts or {}
  if not should_highlight(buf, opts) then
    return false
  end
  local job = ensure_job()
  if not job then
    return false
  end

  local lines
  if type(opts.lines) == "table" then
    lines = opts.lines
  else
    lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end
  local src = table.concat(lines, "\n")
  if #src == 0 or #src > MAX_BYTES then
    vim.api.nvim_buf_clear_namespace(buf, ns, opts.row_offset or 0, opts.end_row or -1)
    return false
  end

  local ft = opts.ft
  if ft == nil then
    ft = vim.bo[buf].filetype or ""
  end
  local name = opts.name
  if name == nil then
    name = vim.api.nvim_buf_get_name(buf) or ""
  end

  state.seq = state.seq + 1
  local id = state.seq
  state.latest_req[buf] = id
  state.pending[id] = {
    buf = buf,
    tick = opts.lines and nil or vim.api.nvim_buf_get_changedtick(buf),
    row_offset = opts.row_offset or 0,
    col_offset = opts.col_offset or 0,
    end_row = opts.end_row or -1,
    priority = opts.priority or PRIORITY,
    keep_syntax = opts.keep_syntax == true,
  }

  local ok, payload = pcall(vim.json.encode, {
    id = id,
    name = name,
    ft = ft,
    src = src,
  })
  if not ok then
    state.pending[id] = nil
    return false
  end

  local sent = vim.fn.chansend(job, payload .. "\n")
  if sent <= 0 then
    state.pending[id] = nil
    state.job = nil
    return false
  end
  return true
end

function M.highlight_preview(buf, opts)
  opts = vim.tbl_extend("force", {
    force = true,
    keep_syntax = false,
  }, opts or {})
  if opts.ft == nil and buf and vim.api.nvim_buf_is_valid(buf) then
    local bft = vim.bo[buf].filetype or ""
    if bft == "charm_preview" or bft == "charm_forge_preview" then
      opts.ft = ""
    end
  end
  return M.highlight_buf(buf, opts)
end

local function schedule_highlight(buf)
  if not is_active() or not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  stop_timer(buf)
  local timer = vim.uv.new_timer()
  state.timers[buf] = timer
  timer:start(
    DEBOUNCE_MS,
    0,
    vim.schedule_wrap(function()
      stop_timer(buf)
      if is_active() and vim.api.nvim_buf_is_valid(buf) then
        M.highlight_buf(buf)
      end
    end)
  )
end

function M.clear_buf(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if buf and vim.api.nvim_buf_is_valid(buf) then
    stop_timer(buf)
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    state.active_bufs[buf] = nil
    state.latest_req[buf] = nil
  end
end

function M.refresh_all()
  if is_active() then
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) then
        if vim.treesitter.highlighter and vim.treesitter.highlighter.active[buf] then
          pcall(vim.treesitter.stop, buf)
        end
        M.highlight_buf(buf)
      end
    end
  else
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_valid(buf) then
        M.clear_buf(buf)
        if vim.api.nvim_buf_is_loaded(buf) then
          apply_fallback_syntax(buf)
        end
      end
    end
  end
end

function M.toggle()
  state.enabled = not state.enabled
  M.refresh_all()
  if is_active() then
    pcall(function()
      require("charm.ui.notify").push("crayon highlighting enabled", "okay")
    end)
  else
    pcall(function()
      require("charm.ui.notify").push("crayon highlighting disabled", "info")
    end)
  end
  return is_active()
end

function M.is_enabled()
  return is_active()
end

function M.setup()
  vim.api.nvim_clear_autocmds({ group = group })

  vim.api.nvim_create_autocmd({ "BufEnter", "BufReadPost", "BufNewFile", "FileType" }, {
    group = group,
    callback = function(ev)
      if is_active() then
        M.highlight_buf(ev.buf)
      else
        apply_fallback_syntax(ev.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = group,
    callback = function(ev)
      if is_active() then
        schedule_highlight(ev.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev)
      stop_timer(ev.buf)
      state.active_bufs[ev.buf] = nil
      state.latest_req[ev.buf] = nil
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      for buf in pairs(state.timers) do
        stop_timer(buf)
      end
      if state.job and state.job > 0 then
        pcall(vim.fn.jobstop, state.job)
        state.job = nil
      end
    end,
  })

  M.refresh_all()
end

return M
