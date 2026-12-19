local util = require("charm.core.util")
local charm_state = require("charm.core.state")

local M = {}

local cache = {
  root = nil,
  branch = "",
  added = 0,
  deleted = 0,
  files = {},
  at = 0,
  pending = false,
  rerun = false,
  callbacks = {},
  rerun_callbacks = {},
}

-- Per-buffer hunk & base-content cache
local hunks_by_buf = {}
local base_by_buf = {}
local paint_timers = {}
local blame_timer = nil
local last_blame_buf = nil
local last_blame_lnum = nil

local ns = vim.api.nvim_create_namespace("charm_git")
local blame_ns = vim.api.nvim_create_namespace("charm_git_blame")

local function git(args, cwd, cb, stdin)
  if not util.executable("git") then
    if cb then
      cb(nil, "git not found")
    end
    return
  end
  local cmd = { "git" }
  for _, a in ipairs(args) do
    cmd[#cmd + 1] = a
  end
  local opts = {
    cwd = cwd or cache.root or vim.fn.getcwd(),
    text = true,
  }
  if stdin ~= nil then
    opts.stdin = stdin
  end
  vim.system(cmd, opts, function(obj)
    vim.schedule(function()
      if cb then
        if obj.code == 0 then
          cb(obj.stdout or "", nil)
        else
          cb(nil, obj.stderr or "")
        end
      end
    end)
  end)
end

function M.run(args, cwd, cb, stdin)
  git(args, cwd, cb, stdin)
end

function M.root()
  return cache.root
end

function M.branch()
  return cache.branch or ""
end

function M.delta()
  return cache.added or 0, cache.deleted or 0
end

function M.status_of(path)
  if not path or path == "" then
    return nil
  end
  if cache.files[path] then
    return cache.files[path]
  end
  if cache.root then
    local rel = util.relpath(path, cache.root)
    if cache.files[rel] then
      return cache.files[rel]
    end
  end
  return cache.files[vim.fn.fnamemodify(path, ":.")]
end

function M.files()
  return cache.files
end

local function publish()
  charm_state.set("git", {
    branch = cache.branch or "",
    added = cache.added or 0,
    deleted = cache.deleted or 0,
    files = cache.files or {},
  })
end

local function flush_callbacks()
  local cbs = cache.callbacks
  cache.callbacks = {}
  for _, fn in ipairs(cbs) do
    pcall(fn)
  end
end

local function apply_status(text)
  cache.files = {}
  if not text then
    return
  end
  for line in text:gmatch("[^\n]+") do
    local st = line:sub(1, 2)
    local path = line:sub(4)
    path = path:gsub("^%./", "")
    -- Unquote git-quoted paths if any
    if path:sub(1, 1) == '"' and path:sub(-1) == '"' then
      path = path:sub(2, -2)
    end
    local arrow = path:find(" -> ")
    if arrow then
      path = path:sub(arrow + 4)
    end
    cache.files[path] = st
  end
end

local function apply_numstat(text)
  cache.added, cache.deleted = 0, 0
  if not text then
    return
  end
  for line in text:gmatch("[^\n]+") do
    local a, d = line:match("^(%d+)%s+(%d+)")
    if a and d then
      cache.added = cache.added + (tonumber(a) or 0)
      cache.deleted = cache.deleted + (tonumber(d) or 0)
    end
  end
end

function M.refresh(force, cb)
  if cache.pending then
    if force then
      cache.rerun = true
      if type(cb) == "function" then
        cache.rerun_callbacks[#cache.rerun_callbacks + 1] = cb
      end
    elseif type(cb) == "function" then
      cache.callbacks[#cache.callbacks + 1] = cb
    end
    return
  end
  if type(cb) == "function" then
    cache.callbacks[#cache.callbacks + 1] = cb
  end
  local now = vim.uv.hrtime()
  if not force and (now - cache.at) < 1.2e9 then
    flush_callbacks()
    return
  end
  cache.pending = true
  cache.at = now

  local function finish_refresh()
    cache.pending = false
    publish()
    flush_callbacks()
    if cache.rerun then
      cache.rerun = false
      local next_cbs = cache.rerun_callbacks
      cache.rerun_callbacks = {}
      for _, fn in ipairs(next_cbs) do
        cache.callbacks[#cache.callbacks + 1] = fn
      end
      M.refresh(true)
    end
  end

  local cwd = vim.fn.getcwd()
  git({ "rev-parse", "--show-toplevel" }, cwd, function(root)
    if not root then
      cache.root = nil
      cache.branch = ""
      cache.added, cache.deleted = 0, 0
      cache.files = {}
      finish_refresh()
      return
    end
    cache.root = vim.trim(root)
    local remaining = 3
    local function done_one()
      remaining = remaining - 1
      if remaining <= 0 then
        finish_refresh()
      end
    end

    git({ "rev-parse", "--abbrev-ref", "HEAD" }, cache.root, function(branch)
      cache.branch = branch and vim.trim(branch) or ""
      done_one()
    end)

    git({ "diff", "--numstat", "HEAD" }, cache.root, function(text)
      if text == nil then
        git({ "diff", "--numstat" }, cache.root, function(fallback)
          apply_numstat(fallback)
          done_one()
        end)
        return
      end
      apply_numstat(text)
      done_one()
    end)

    git({ "status", "--porcelain", "-uall" }, cache.root, function(text)
      apply_status(text)
      done_one()
    end)
  end)
end

local function buf_relpath(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" then
    return nil, nil
  end
  local root = cache.root
  if not root then
    return nil, name
  end
  local norm_root = root:gsub("/+$", "") .. "/"
  local norm_name = vim.fs.normalize(name)
  if norm_name:sub(1, #norm_root) == norm_root then
    return norm_name:sub(#norm_root + 1), norm_name
  end
  return nil, norm_name
end

local function render_hunks(buf, base_text)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if not base_text then
    hunks_by_buf[buf] = {}
    return
  end

  local cur_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local cur_text = table.concat(cur_lines, "\n")
  if #cur_lines > 0 then
    cur_text = cur_text .. "\n"
  end

  local norm_base = base_text
  if norm_base ~= "" and norm_base:sub(-1) ~= "\n" then
    norm_base = norm_base .. "\n"
  end

  local ok, indices = pcall(vim.diff, norm_base, cur_text, { result_type = "indices" })
  if not ok or type(indices) ~= "table" then
    hunks_by_buf[buf] = {}
    return
  end

  local base_lines = {}
  if norm_base ~= "" then
    base_lines = vim.split(norm_base:sub(1, -2), "\n", { plain = true })
  end
  base_by_buf[buf] = { text = norm_base, lines = base_lines }

  local parsed = {}
  local max_line = math.max(1, #cur_lines)

  for _, h in ipairs(indices) do
    local old_start, old_count, new_start, new_count = h[1], h[2], h[3], h[4]
    local kind
    if old_count == 0 and new_count > 0 then
      kind = "add"
    elseif new_count == 0 and old_count > 0 then
      kind = "del"
    else
      kind = "mod"
    end
    local anchor = math.max(1, math.min(new_start == 0 and 1 or new_start, max_line))
    local end_line = new_count > 0 and math.min(new_start + new_count - 1, max_line) or anchor
    parsed[#parsed + 1] = {
      line = anchor,
      end_line = end_line,
      kind = kind,
      old_start = old_start,
      old_count = old_count,
      new_start = new_start,
      new_count = new_count,
    }

    if kind == "del" then
      pcall(vim.api.nvim_buf_set_extmark, buf, ns, anchor - 1, 0, {
        sign_text = "▁",
        sign_hl_group = "CharmGitDel",
        priority = 10,
      })
    elseif kind == "add" then
      for l = new_start, new_start + new_count - 1 do
        if l >= 1 and l <= max_line then
          pcall(vim.api.nvim_buf_set_extmark, buf, ns, l - 1, 0, {
            sign_text = "▎",
            sign_hl_group = "CharmGitAdd",
            priority = 10,
          })
        end
      end
    else
      for l = new_start, new_start + new_count - 1 do
        if l >= 1 and l <= max_line then
          pcall(vim.api.nvim_buf_set_extmark, buf, ns, l - 1, 0, {
            sign_text = "▎",
            sign_hl_group = "CharmGitMod",
            priority = 10,
          })
        end
      end
    end
  end

  hunks_by_buf[buf] = parsed
end

function M.paint(buf, reuse_base)
  buf = buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if vim.bo[buf].buftype ~= "" then
    return
  end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" then
    return
  end

  if reuse_base and base_by_buf[buf] and base_by_buf[buf].text ~= nil then
    render_hunks(buf, base_by_buf[buf].text)
    return
  end

  local rel = buf_relpath(buf)
  if not rel then
    -- Try resolving root lazily if cache.root isn't populated yet
    local dir = vim.fs.dirname(name)
    git({ "rev-parse", "--show-toplevel" }, dir, function(root)
      if not root or not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      cache.root = vim.trim(root)
      local r = buf_relpath(buf)
      if r then
        git({ "show", ":" .. r }, cache.root, function(base)
          if vim.api.nvim_buf_is_valid(buf) then
            render_hunks(buf, base)
          end
        end)
      end
    end)
    return
  end

  git({ "show", ":" .. rel }, cache.root, function(base)
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    render_hunks(buf, base)
  end)
end

local function schedule_paint(buf, reuse_base)
  if paint_timers[buf] then
    pcall(vim.fn.timer_stop, paint_timers[buf])
  end
  paint_timers[buf] = vim.fn.timer_start(140, function()
    paint_timers[buf] = nil
    if vim.api.nvim_buf_is_valid(buf) then
      M.paint(buf, reuse_base)
    end
  end)
end

function M.hunks(buf)
  return hunks_by_buf[buf or vim.api.nvim_get_current_buf()] or {}
end

local function hunk_at_cursor(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local list = M.hunks(buf)
  local cur = vim.fn.line(".")
  for _, h in ipairs(list) do
    if cur >= h.line and cur <= h.end_line then
      return h
    end
  end
  -- Fallback: nearest hunk within 1 line (helpful for deletion signs)
  for _, h in ipairs(list) do
    if math.abs(cur - h.line) <= 1 then
      return h
    end
  end
  return nil
end

function M.jump(dir)
  local buf = vim.api.nvim_get_current_buf()
  local list = M.hunks(buf)
  if #list == 0 then
    M.paint(buf)
    require("charm.ui.notify").push("no git hunks in buffer", "info")
    return
  end
  local cur = vim.fn.line(".")
  local target
  if dir > 0 then
    for _, h in ipairs(list) do
      if h.line > cur then
        target = h.line
        break
      end
    end
    target = target or list[1].line
  else
    for i = #list, 1, -1 do
      if list[i].line < cur then
        target = list[i].line
        break
      end
    end
    target = target or list[#list].line
  end
  if target then
    vim.api.nvim_win_set_cursor(0, { target, 0 })
  end
end

local function hunk_diff_lines(buf, h)
  local base_entry = base_by_buf[buf]
  local base_lines = base_entry and base_entry.lines or {}
  local cur_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local header = string.format("@@ -%d,%d +%d,%d @@", h.old_start, h.old_count, h.new_start, h.new_count)
  local lines = { header }
  if h.old_count > 0 then
    for i = h.old_start, h.old_start + h.old_count - 1 do
      lines[#lines + 1] = "-" .. (base_lines[i] or "")
    end
  end
  if h.new_count > 0 then
    for i = h.new_start, h.new_start + h.new_count - 1 do
      lines[#lines + 1] = "+" .. (cur_lines[i] or "")
    end
  end
  return lines
end

function M.preview_hunk()
  local buf = vim.api.nvim_get_current_buf()
  local h = hunk_at_cursor(buf)
  if not h then
    require("charm.ui.notify").push("no git hunk under cursor", "info")
    return
  end
  local lines = hunk_diff_lines(buf, h)
  local max_w = 42
  for _, l in ipairs(lines) do
    max_w = math.max(max_w, util.display_width(l) + 2)
  end
  local width = math.min(max_w, math.max(40, math.floor(vim.o.columns * 0.75)))
  local height = math.min(#lines, math.max(4, math.floor(vim.o.lines * 0.5)))

  local float = require("charm.ui.float")
  local fbuf, fwin = float.open({
    title = "hunk preview (" .. h.kind .. ")",
    lines = lines,
    width = width,
    height = height,
    filetype = "diff",
    border = "rounded",
    enter = true,
    modifiable = false,
    hints = {
      { "s", "stage" },
      { "r", "reset" },
      { "q/esc", "close" },
    },
  })

  local pns = vim.api.nvim_create_namespace("charm_hunk_preview")
  local hunk_crayon_ns = vim.api.nvim_create_namespace("charm_hunk_crayon")
  local diff_entries = {}
  for i, l in ipairs(lines) do
    local first = l:sub(1, 1)
    if l:sub(1, 2) == "@@" then
      vim.api.nvim_buf_set_extmark(fbuf, pns, i - 1, 0, { line_hl_group = "diffLine" })
    elseif first == "+" then
      vim.api.nvim_buf_set_extmark(fbuf, pns, i - 1, 0, { line_hl_group = "DiffAdd" })
      diff_entries[#diff_entries + 1] = {
        l0 = i - 1,
        col_offset = 1,
        code = l:sub(2),
        kind = "add",
      }
    elseif first == "-" then
      vim.api.nvim_buf_set_extmark(fbuf, pns, i - 1, 0, { line_hl_group = "DiffDelete" })
      diff_entries[#diff_entries + 1] = {
        l0 = i - 1,
        col_offset = 1,
        code = l:sub(2),
        kind = "del",
      }
    elseif first == " " then
      diff_entries[#diff_entries + 1] = {
        l0 = i - 1,
        col_offset = 1,
        code = l:sub(2),
        kind = "ctx",
      }
    end
  end

  local filename = vim.api.nvim_buf_get_name(buf)
  if filename and filename ~= "" and #diff_entries > 0 then
    pcall(function()
      require("charm.lang.crayon").apply_diff_highlights(fbuf, hunk_crayon_ns, filename, diff_entries)
    end)
  end

  local opts = { buffer = fbuf, nowait = true, silent = true }
  local function close()
    float.close(fwin)
  end
  vim.keymap.set("n", "q", close, opts)
  vim.keymap.set("n", "<Esc>", close, opts)
  vim.keymap.set("n", "s", function()
    close()
    M.stage_hunk()
  end, opts)
  vim.keymap.set("n", "r", function()
    close()
    M.reset_hunk()
  end, opts)
end

function M.stage_hunk()
  local buf = vim.api.nvim_get_current_buf()
  local rel = buf_relpath(buf)
  if not rel then
    require("charm.ui.notify").push("buffer is not in a git repo", "warn")
    return
  end
  local h = hunk_at_cursor(buf)
  if not h then
    require("charm.ui.notify").push("no git hunk under cursor", "info")
    return
  end
  local body = hunk_diff_lines(buf, h)
  local patch = table.concat({
    "diff --git a/" .. rel .. " b/" .. rel,
    "--- a/" .. rel,
    "+++ b/" .. rel,
    table.concat(body, "\n"),
    "",
  }, "\n")

  git({ "apply", "--cached", "--unidiff-zero", "--whitespace=nowarn", "-" }, cache.root, function(out, err)
    if out == nil then
      require("charm.ui.notify").push("stage hunk failed: " .. vim.trim(err or ""), "fail")
      return
    end
    require("charm.ui.notify").push("staged hunk", "okay")
    M.paint(buf, false)
    M.refresh(true)
  end, patch)
end

function M.reset_hunk()
  local buf = vim.api.nvim_get_current_buf()
  local h = hunk_at_cursor(buf)
  if not h then
    require("charm.ui.notify").push("no git hunk under cursor", "info")
    return
  end
  local base_entry = base_by_buf[buf]
  if not base_entry then
    require("charm.ui.notify").push("no git index baseline for buffer", "warn")
    return
  end
  local replacement = {}
  if h.old_count > 0 then
    for i = h.old_start, h.old_start + h.old_count - 1 do
      replacement[#replacement + 1] = base_entry.lines[i] or ""
    end
  end
  local s, e
  if h.new_count == 0 then
    s = h.new_start
    e = h.new_start
  else
    s = h.new_start - 1
    e = h.new_start - 1 + h.new_count
  end
  vim.api.nvim_buf_set_lines(buf, s, e, false, replacement)
  require("charm.ui.notify").push("reset hunk", "okay")
  M.paint(buf, true)
  M.refresh(true)
end

function M.stage_file(path, cb)
  local target = path
  local buf = vim.api.nvim_get_current_buf()
  if not target then
    target = buf_relpath(buf)
  end
  if not target or target == "" then
    require("charm.ui.notify").push("no file to stage", "warn")
    return
  end
  git({ "add", "--", target }, cache.root, function(out, err)
    if out == nil then
      require("charm.ui.notify").push("stage failed: " .. vim.trim(err or ""), "fail")
      if cb then
        cb(false)
      end
      return
    end
    require("charm.ui.notify").push("staged " .. target, "okay")
    M.paint(buf, false)
    M.refresh(true, function()
      if cb then
        cb(true)
      end
    end)
  end)
end

local function parse_porcelain_blame(text)
  if not text or text == "" then
    return nil
  end
  local info = {}
  local first = true
  for line in text:gmatch("[^\n]+") do
    if first then
      info.sha = line:match("^(%x+)")
      first = false
    else
      local k, v = line:match("^(%S+)%s+(.*)$")
      if k == "author" then
        info.author = v
      elseif k == "author-mail" then
        info.mail = v
      elseif k == "author-time" then
        info.time = tonumber(v)
      elseif k == "summary" then
        info.summary = v
      elseif line:sub(1, 1) == "\t" then
        info.code = line:sub(2)
      end
    end
  end
  if not info.sha then
    return nil
  end
  info.uncommitted = info.sha:match("^0+$") ~= nil
  info.short = info.uncommitted and "0000000" or info.sha:sub(1, 7)
  return info
end

function M.blame_line()
  local buf = vim.api.nvim_get_current_buf()
  local rel = buf_relpath(buf)
  if not rel then
    require("charm.ui.notify").push("buffer is not in a git repo", "warn")
    return
  end
  local lnum = vim.fn.line(".")
  git({ "blame", "--porcelain", "-L", lnum .. "," .. lnum, "--", rel }, cache.root, function(text)
    local info = parse_porcelain_blame(text)
    if not info then
      require("charm.ui.notify").push("no git blame for line " .. lnum, "info")
      return
    end
    local function show_float(extra_lines)
      local date_str = info.time and os.date("%Y-%m-%d %H:%M", info.time) or ""
      local rel_str = info.time and util.relative_time(info.time) or ""
      local lines = {
        "commit  " .. (info.uncommitted and "Not Committed Yet" or info.sha),
        "author  " .. (info.author or "") .. " " .. (info.mail or ""),
        "date    " .. date_str .. (rel_str ~= "" and (" (" .. rel_str .. ")") or ""),
        "summary " .. (info.summary or ""),
      }
      if extra_lines and #extra_lines > 0 then
        lines[#lines + 1] = string.rep("─", 48)
        for _, l in ipairs(extra_lines) do
          lines[#lines + 1] = l
        end
      end
      local max_w = 54
      for _, l in ipairs(lines) do
        max_w = math.max(max_w, util.display_width(l) + 2)
      end
      local float = require("charm.ui.float")
      local fbuf, fwin = float.open({
        title = "git blame :" .. lnum,
        lines = lines,
        width = math.min(max_w, math.floor(vim.o.columns * 0.75)),
        height = math.min(#lines, math.floor(vim.o.lines * 0.55)),
        filetype = "git",
        border = "rounded",
        enter = true,
        hints = { { "q/esc", "close" } },
      })
      local opts = { buffer = fbuf, nowait = true, silent = true }
      vim.keymap.set("n", "q", function() float.close(fwin) end, opts)
      vim.keymap.set("n", "<Esc>", function() float.close(fwin) end, opts)
    end

    if info.uncommitted then
      show_float(nil)
      return
    end
    git({ "show", "--stat", "--format=%B", info.sha }, cache.root, function(detail)
      local extra = detail and vim.split(vim.trim(detail), "\n", { plain = true }) or nil
      show_float(extra)
    end)
  end)
end

local function clear_inline_blame(buf)
  if buf and vim.api.nvim_buf_is_valid(buf) then
    vim.api.nvim_buf_clear_namespace(buf, blame_ns, 0, -1)
    return
  end
  last_blame_buf = nil
  last_blame_lnum = nil
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) then
      vim.api.nvim_buf_clear_namespace(b, blame_ns, 0, -1)
    end
  end
end

local function update_inline_blame(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
    return
  end
  clear_inline_blame(buf)
  if charm_state.get("ui.blame") ~= true then
    return
  end
  local rel = buf_relpath(buf)
  if not rel then
    return
  end
  local lnum = vim.fn.line(".")
  last_blame_buf = buf
  last_blame_lnum = lnum
  git({ "blame", "--porcelain", "-L", lnum .. "," .. lnum, "--", rel }, cache.root, function(text)
    if not vim.api.nvim_buf_is_valid(buf) or charm_state.get("ui.blame") ~= true then
      return
    end
    if vim.api.nvim_get_current_buf() ~= buf or vim.fn.line(".") ~= lnum then
      return
    end
    local info = parse_porcelain_blame(text)
    if not info then
      return
    end
    local chunks
    if info.uncommitted then
      chunks = {
        { "  ● ", "CharmGitMod" },
        { "uncommitted", "CharmGitBlame" },
      }
    else
      local rel_t = util.relative_time(info.time)
      local summary = util.truncate(info.summary or "", 46)
      chunks = {
        { "  " .. info.short, "CharmGitHash" },
        { " · ", "CharmSep" },
        { info.author or "", "CharmMuted" },
        { ", " .. rel_t, "CharmFaint" },
        { " · " .. summary, "CharmGitBlame" },
      }
    end
    clear_inline_blame(buf)
    pcall(vim.api.nvim_buf_set_extmark, buf, blame_ns, lnum - 1, 0, {
      virt_text = chunks,
      virt_text_pos = "eol",
      hl_mode = "combine",
      priority = 5,
    })
  end)
end

local blame_hover = { win = nil, buf = nil, lnum = nil, timer = nil }

local function close_blame_hover()
  if blame_hover.timer then
    pcall(vim.fn.timer_stop, blame_hover.timer)
    blame_hover.timer = nil
  end
  if blame_hover.win and vim.api.nvim_win_is_valid(blame_hover.win) then
    pcall(vim.api.nvim_win_close, blame_hover.win, true)
  end
  blame_hover.win = nil
  blame_hover.buf = nil
  blame_hover.lnum = nil
end

function M.hover_blame_at(win, lnum)
  if not win or not vim.api.nvim_win_is_valid(win) or not cache.root then
    return
  end
  local buf = vim.api.nvim_win_get_buf(win)
  if vim.bo[buf].buftype ~= "" then
    return
  end
  local name = vim.api.nvim_buf_get_name(buf)
  local rel = rel_to_root(name)
  if not rel then
    return
  end
  git({ "blame", "--porcelain", "-L", lnum .. "," .. lnum, "--", rel }, cache.root, function(text)
    if not text or not vim.api.nvim_win_is_valid(win) then
      return
    end
    local info = parse_porcelain_blame(text)
    if not info then
      return
    end
    close_blame_hover()
    local float = require("charm.ui.float")
    local lines
    if info.uncommitted then
      lines = {
        "",
        "",
        "  Not committed yet",
        "  Working tree changes on line " .. tostring(lnum),
        "",
      }
    else
      local date_s = info.time and os.date("%Y-%m-%d %H:%M", info.time) or ""
      local rel_t = util.relative_time(info.time)
      lines = {
        "",
        "",
        "  " .. (info.summary or ""),
        "  " .. (info.author or "") .. " " .. (info.mail or ""),
        "  " .. date_s .. " (" .. rel_t .. ")",
        "",
      }
    end
    local max_w = 34
    for _, l in ipairs(lines) do
      max_w = math.max(max_w, util.display_width(l) + 2)
    end
    local w = math.min(64, max_w)
    local hbuf = vim.api.nvim_create_buf(false, true)
    vim.bo[hbuf].buftype = "nofile"
    vim.bo[hbuf].bufhidden = "wipe"
    vim.api.nvim_buf_set_lines(hbuf, 0, -1, false, lines)
    vim.bo[hbuf].modifiable = false

    local ok, hwin = pcall(vim.api.nvim_open_win, hbuf, false, {
      relative = "mouse",
      row = 1,
      col = 1,
      width = w,
      height = #lines,
      style = "minimal",
      border = "rounded",
      focusable = false,
      zindex = 68,
      noautocmd = true,
    })
    if not ok then
      pcall(vim.api.nvim_buf_delete, hbuf, { force = true })
      return
    end
    blame_hover.win = hwin
    blame_hover.buf = hbuf
    blame_hover.lnum = lnum
    vim.wo[hwin].winhighlight = float.winhl()
    local bns = vim.api.nvim_create_namespace("charm_blame_hover")
    float.render_line_chunks(hbuf, bns, 0, float.title(info.uncommitted and "Uncommitted" or ("Commit " .. info.short), w))
    if not info.uncommitted then
      pcall(vim.api.nvim_buf_set_extmark, hbuf, bns, 2, 0, { end_col = #lines[3], hl_group = "CharmPrimary" })
      pcall(vim.api.nvim_buf_set_extmark, hbuf, bns, 3, 0, { end_col = #lines[4], hl_group = "CharmDim" })
      pcall(vim.api.nvim_buf_set_extmark, hbuf, bns, 4, 0, { end_col = #lines[5], hl_group = "CharmFaint" })
    end
  end)
end

local function schedule_inline_blame(buf, force)
  if charm_state.get("ui.blame") ~= true then
    return
  end
  local lnum = vim.fn.line(".")
  if not force and buf == last_blame_buf and lnum == last_blame_lnum then
    return
  end
  last_blame_buf = buf
  last_blame_lnum = lnum
  if blame_timer then
    pcall(vim.fn.timer_stop, blame_timer)
    blame_timer = nil
  end
  blame_timer = vim.fn.timer_start(220, function()
    blame_timer = nil
    update_inline_blame(buf)
  end)
end

function M.toggle_blame()
  local enabled = charm_state.toggle("ui.blame")
  if enabled then
    update_inline_blame(vim.api.nvim_get_current_buf())
    require("charm.ui.notify").push("inline git blame on", "info")
  else
    clear_inline_blame()
    require("charm.ui.notify").push("inline git blame off", "info")
  end
  return enabled
end

function M.diff_text(path, cb)
  git({ "diff", "--", path }, cache.root, cb)
end

function M.status_items()
  local items = {}
  for path, st in pairs(cache.files) do
    local staged = st:sub(1, 1) ~= " " and st:sub(1, 1) ~= "?"
    items[#items + 1] = {
      text = st .. "  " .. path,
      path = path,
      status = st,
      staged = staged,
    }
  end
  table.sort(items, function(a, b)
    if a.staged ~= b.staged then
      return a.staged
    end
    return a.path < b.path
  end)
  return items
end

function M.log_items(cb)
  git({ "log", "-n", "80", "--pretty=format:%h%x09%s%x09%an%x09%cr" }, cache.root, function(text)
    local items = {}
    if text then
      for line in text:gmatch("[^\n]+") do
        local hash, subject, author, reltime = line:match("^(%S+)\t(.-)\t(.-)\t(.*)$")
        if hash then
          items[#items + 1] = {
            text = hash .. "  " .. subject,
            path = hash,
            hash = hash,
            subject = subject,
            author = author,
            reltime = reltime,
          }
        end
      end
    end
    cb(items)
  end)
end

function M.branches(cb)
  git({
    "branch",
    "-a",
    "--sort=-committerdate",
    "--format=%(HEAD)%09%(refname:short)%09%(objectname:short)%09%(contents:subject)",
  }, cache.root, function(text)
    local items = {}
    if text then
      for line in text:gmatch("[^\n]+") do
        local head, name, hash, subject = line:match("^(.-)\t(.-)\t(.-)\t(.*)$")
        if name and name ~= "" then
          local current = head == "*"
          items[#items + 1] = {
            name = name,
            current = current,
            hash = hash,
            subject = subject,
            text = (current and "* " or "  ") .. name,
          }
        end
      end
    end
    cb(items)
  end)
end

function M.stash_list(cb)
  git({ "stash", "list", "--pretty=format:%gd%x09%cr%x09%gs" }, cache.root, function(text)
    local items = {}
    if text then
      for line in text:gmatch("[^\n]+") do
        local ref, reltime, subject = line:match("^(%S+)\t(.-)\t(.*)$")
        if ref then
          items[#items + 1] = {
            ref = ref,
            reltime = reltime,
            subject = subject,
            text = ref .. "  " .. subject,
          }
        end
      end
    end
    cb(items)
  end)
end

function M.setup()
  local group = vim.api.nvim_create_augroup("charm_git", { clear = true })

  vim.api.nvim_create_autocmd({ "VimEnter", "DirChanged", "FocusGained", "BufWritePost" }, {
    group = group,
    callback = function()
      M.refresh(true)
    end,
  })

  vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost" }, {
    group = group,
    callback = function(ev)
      if vim.bo[ev.buf].buftype == "" then
        M.paint(ev.buf, false)
        if charm_state.get("ui.blame") == true then
          schedule_inline_blame(ev.buf, ev.event == "BufWritePost")
        end
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "InsertLeave" }, {
    group = group,
    callback = function(ev)
      if vim.bo[ev.buf].buftype == "" then
        schedule_paint(ev.buf, true)
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "CursorHold", "CursorMoved" }, {
    group = group,
    callback = function(ev)
      close_blame_hover()
      if vim.bo[ev.buf].buftype == "" and charm_state.get("ui.blame") == true then
        schedule_inline_blame(ev.buf)
      end
    end,
  })

  vim.keymap.set("n", "<MouseMove>", function()
    if charm_state.get("ui.blame") ~= true then
      close_blame_hover()
      return "<MouseMove>"
    end
    local pos = vim.fn.getmousepos()
    if not pos or pos.winid <= 0 or not vim.api.nvim_win_is_valid(pos.winid) then
      close_blame_hover()
      return "<MouseMove>"
    end
    local buf = vim.api.nvim_win_get_buf(pos.winid)
    if vim.bo[buf].buftype ~= "" then
      close_blame_hover()
      return "<MouseMove>"
    end
    local lnum = pos.line
    if lnum <= 0 then
      close_blame_hover()
      return "<MouseMove>"
    end
    local line_text = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
    -- Trigger hover card when mouse hovers over the end-of-line inline git blame text
    if pos.column > #line_text and lnum == last_blame_lnum and buf == last_blame_buf then
      if blame_hover.lnum ~= lnum then
        if blame_hover.timer then
          pcall(vim.fn.timer_stop, blame_hover.timer)
        end
        blame_hover.timer = vim.fn.timer_start(280, function()
          blame_hover.timer = nil
          M.hover_blame_at(pos.winid, lnum)
        end)
      end
    else
      close_blame_hover()
    end
    return "<MouseMove>"
  end, { expr = true, silent = true })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev)
      hunks_by_buf[ev.buf] = nil
      base_by_buf[ev.buf] = nil
      if last_blame_buf == ev.buf then
        last_blame_buf = nil
        last_blame_lnum = nil
      end
      if paint_timers[ev.buf] then
        pcall(vim.fn.timer_stop, paint_timers[ev.buf])
        paint_timers[ev.buf] = nil
      end
    end,
  })

  charm_state.on("ui.blame", function(_, val)
    if val == true then
      update_inline_blame(vim.api.nvim_get_current_buf())
    else
      clear_inline_blame()
    end
  end)

  vim.defer_fn(function()
    M.refresh(true)
  end, 30)
end

return M
