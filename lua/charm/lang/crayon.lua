local core_state = require("charm.core.state")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_crayon")
local group = vim.api.nvim_create_augroup("charm_crayon", { clear = true })
local diff_hl_group_au = vim.api.nvim_create_augroup("charm_crayon_diff_hl", { clear = true })

local DIFF_CACHE_MAX = 64
local DIFF_PRIORITY = 165
local diff_hl_cache = {}
local diff_cache = {}
local diff_cache_order = {}

vim.api.nvim_create_autocmd("ColorScheme", {
  group = diff_hl_group_au,
  callback = function()
    diff_hl_cache = {}
  end,
})

local function get_diff_bg(diff_kind)
  local candidates = diff_kind == "add"
      and { "CharmDiffAdd", "CrayonDiffAdd", "DiffAdd" }
    or { "CharmDiffDel", "CrayonDiffDel", "DiffDelete" }
  for _, name in ipairs(candidates) do
    local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
    if ok and type(hl) == "table" and hl.bg then
      return hl.bg
    end
  end
  return nil
end

local function diff_hl_group(base_hl, diff_kind)
  if not base_hl or base_hl == "" then
    return base_hl
  end
  if not diff_kind or diff_kind == "ctx" then
    return base_hl
  end
  if diff_kind ~= "add" and diff_kind ~= "del" then
    return base_hl
  end
  local prefix = diff_kind == "add" and "CrayonDiffAdd_" or "CrayonDiffDel_"
  local name = prefix .. base_hl
  if diff_hl_cache[name] then
    return name
  end
  local ok_base, base = pcall(vim.api.nvim_get_hl, 0, { name = base_hl, link = false })
  local bg = get_diff_bg(diff_kind)
  local spec = {}
  if ok_base and type(base) == "table" then
    if base.fg then
      spec.fg = base.fg
    end
    if base.bold then
      spec.bold = true
    end
    if base.italic then
      spec.italic = true
    end
    if base.underline then
      spec.underline = true
    end
  end
  if bg then
    spec.bg = bg
  end
  pcall(vim.api.nvim_set_hl, 0, name, spec)
  diff_hl_cache[name] = true
  return name
end

local function cache_put_diff(key, spans_by_line)
  if diff_cache[key] == nil then
    if #diff_cache_order >= DIFF_CACHE_MAX then
      local oldest = table.remove(diff_cache_order, 1)
      if oldest ~= nil then
        diff_cache[oldest] = nil
      end
    end
    diff_cache_order[#diff_cache_order + 1] = key
  end
  diff_cache[key] = spans_by_line
end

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
  if meta.mode == "lines" then
    if not is_active() or not resp.lang or resp.lang == "" or type(resp.lines) ~= "table" then
      if meta.cb then
        meta.cb(nil)
      end
      return
    end
    local by_line = {}
    for i, spans in ipairs(resp.lines) do
      if type(spans) == "table" and #spans > 0 then
        local out = {}
        for _, sp in ipairs(spans) do
          local s = tonumber(sp[1]) or 0
          local e = tonumber(sp[2]) or 0
          local cls = sp[3]
          if cls and cls ~= "" and cls ~= "Plain" and e > s then
            out[#out + 1] = {
              col = s,
              end_col = e,
              hl_group = "Crayon" .. cls,
            }
          end
        end
        if #out > 0 then
          by_line[i - 1] = out
        end
      end
    end
    if meta.cache_key then
      cache_put_diff(meta.cache_key, by_line)
    end
    if meta.cb then
      meta.cb(by_line)
    end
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
      local pending = state.pending
      state.job = nil
      state.stdout_buf = ""
      state.pending = {}
      for _, meta in pairs(pending) do
        if meta.mode == "lines" and meta.cb then
          pcall(meta.cb, nil)
        end
      end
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

  local row_offset = opts.row_offset or 0
  local end_row = opts.end_row or -1
  local lines
  if type(opts.lines) == "table" then
    lines = opts.lines
  else
    lines = vim.api.nvim_buf_get_lines(buf, row_offset, end_row, false)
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

function M.highlight_lines(filename, lines, cb)
  if type(cb) ~= "function" then
    return false
  end
  if not is_active() or type(lines) ~= "table" or #lines == 0 then
    cb(nil)
    return false
  end
  local fname = type(filename) == "string" and filename or ""
  if fname == "" then
    cb(nil)
    return false
  end
  local content = table.concat(lines, "\n")
  if #content == 0 or #content > MAX_BYTES then
    cb(nil)
    return false
  end

  local cache_key = fname .. "\0" .. content
  local cached = diff_cache[cache_key]
  if cached ~= nil then
    cb(cached)
    return true
  end

  local job = ensure_job()
  if not job then
    cb(nil)
    return false
  end

  state.seq = state.seq + 1
  local id = state.seq
  state.pending[id] = {
    mode = "lines",
    cb = cb,
    cache_key = cache_key,
  }

  local ok, payload = pcall(vim.json.encode, {
    id = id,
    name = fname,
    ft = "",
    src = content,
  })
  if not ok then
    state.pending[id] = nil
    cb(nil)
    return false
  end

  local sent = vim.fn.chansend(job, payload .. "\n")
  if sent <= 0 then
    state.pending[id] = nil
    state.job = nil
    cb(nil)
    return false
  end
  return true
end

function M.highlight_diff(filename, entries, cb)
  if type(cb) ~= "function" then
    return false
  end
  if not is_active() or type(entries) ~= "table" or #entries == 0 then
    cb(nil)
    return false
  end
  local fname = type(filename) == "string" and filename or ""
  if fname == "" then
    cb(nil)
    return false
  end

  local req_entries = {}
  local sig_parts = {}
  for i, e in ipairs(entries) do
    local kind = e.kind or "ctx"
    local src = e.src or e.code or ""
    local req = { kind = kind, src = src }
    if e.reset then
      req.reset = true
    end
    req_entries[i] = req
    sig_parts[i] = kind .. "\1" .. src
  end
  local content = table.concat(sig_parts, "\n")
  if #content == 0 or #content > MAX_BYTES then
    cb(nil)
    return false
  end

  local cache_key = "D\0" .. fname .. "\0" .. content
  local cached = diff_cache[cache_key]
  if cached ~= nil then
    cb(cached)
    return true
  end

  local job = ensure_job()
  if not job then
    cb(nil)
    return false
  end

  state.seq = state.seq + 1
  local id = state.seq
  state.pending[id] = {
    mode = "lines",
    cb = cb,
    cache_key = cache_key,
  }

  local ok, payload = pcall(vim.json.encode, {
    id = id,
    name = fname,
    ft = "",
    diff = req_entries,
  })
  if not ok then
    state.pending[id] = nil
    cb(nil)
    return false
  end

  local sent = vim.fn.chansend(job, payload .. "\n")
  if sent <= 0 then
    state.pending[id] = nil
    state.job = nil
    cb(nil)
    return false
  end
  return true
end

function M.apply_diff_highlights(buf, diff_ns, filename, entries, opts)
  if not buf or not vim.api.nvim_buf_is_valid(buf) or not diff_ns then
    return false
  end
  if type(entries) ~= "table" or #entries == 0 then
    return false
  end
  if not is_active() then
    return false
  end
  opts = opts or {}

  return M.highlight_diff(filename, entries, function(by_line)
    if not by_line or not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    if type(opts.guard) == "function" and not opts.guard() then
      return
    end
    local line_count = vim.api.nvim_buf_line_count(buf)
    local prio = opts.priority or DIFF_PRIORITY
    for i = 1, #entries do
      local spans = by_line[i - 1]
      local entry = entries[i]
      if spans and entry and entry.l0 ~= nil and entry.l0 >= 0 and entry.l0 < line_count then
        local buf_line = vim.api.nvim_buf_get_lines(buf, entry.l0, entry.l0 + 1, false)[1] or ""
        local line_len = #buf_line
        local col_off = entry.col_offset or 0
        if line_len > 0 then
          for _, span in ipairs(spans) do
            local s = col_off + (span.col or 0)
            local e = col_off + (span.end_col or 0)
            if s < 0 then
              s = 0
            end
            if e > line_len then
              e = line_len
            end
            if s < line_len and e > s and span.hl_group then
              pcall(vim.api.nvim_buf_set_extmark, buf, diff_ns, entry.l0, s, {
                end_col = e,
                hl_group = diff_hl_group(span.hl_group, entry.kind),
                priority = prio,
              })
            end
          end
        end
      end
    end
  end)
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
