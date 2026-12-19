local kitty = require("charm.theme.kitty")
local util = require("charm.core.util")

local M = {}

local LOGO = {
  "█▄  █ █▀▀▀ █▀▀█ █   █ ▀█▀ █▄ ▄█",
  "█ █▄█ █▀▀  █  █ █   █  █  █ ▀ █",
  "█  ▀█ █▄▄▄ █▄▄█ ▀▄ ▄▀ ▄█▄ █   █",
}

local RIGHT_STEPS = { 7, 5, 3 }

local ns = vim.api.nvim_create_namespace("charm_dash")
local items = {}
local cursor = 1
local bufnr
local row_of = {}
local painting = false
local kitty_repaint = false

local function safe_call(mod, fn, ...)
  local args = { ... }
  return function()
    local ok, m = pcall(require, mod)
    if not ok or type(m[fn]) ~= "function" then
      require("charm.ui.notify").push(mod .. "." .. fn .. " unavailable", "warn")
      return
    end
    m[fn](unpack(args))
  end
end

local function load_recent()
  local out = {}
  local ok, picker = pcall(require, "charm.ui.picker")
  if ok and type(picker.recent_list) == "function" then
    local list = picker.recent_list() or {}
    for _, entry in ipairs(list) do
      if type(entry) == "string" then
        local st = vim.uv.fs_stat(entry)
        out[#out + 1] = { path = entry, time = st and st.mtime and st.mtime.sec or 0 }
      elseif type(entry) == "table" and entry.path then
        local t = tonumber(entry.time or entry.mtime)
        if not t then
          local st = vim.uv.fs_stat(entry.path)
          t = st and st.mtime and st.mtime.sec or 0
        end
        out[#out + 1] = { path = entry.path, time = t }
      end
    end
    return out
  end
  local raw = util.read_json(util.data_dir() .. "/recent.json") or {}
  for _, entry in ipairs(raw) do
    local p = type(entry) == "table" and entry.path or entry
    if type(p) == "string" then
      local t = type(entry) == "table" and tonumber(entry.time or entry.mtime) or nil
      if not t then
        local st = vim.uv.fs_stat(p)
        t = st and st.mtime and st.mtime.sec or 0
      end
      out[#out + 1] = { path = p, time = t }
    end
  end
  return out
end

local function actions()
  local rows = {
    { section = "go", label = "find files", key = "f", run = safe_call("charm.ui.picker", "files") },
    { section = "go", label = "live grep", key = "/", run = safe_call("charm.ui.picker", "grep") },
    { section = "go", label = "recent files", key = "r", run = safe_call("charm.ui.picker", "recent") },
    { section = "go", label = "restore session", key = "s", run = safe_call("charm.core.session", "restore") },
    { section = "go", label = "projects", key = "p", run = safe_call("charm.ui.picker", "projects") },
    { section = "go", label = "file tree", key = "e", run = safe_call("charm.ui.explorer", "toggle") },
    { section = "go", label = "git", key = "G", run = safe_call("charm.tools.forge", "open") },
    { section = "go", label = "github", key = "H", run = safe_call("charm.tools.github", "open") },
    { section = "go", label = "glow stash", key = "M", run = safe_call("charm.tools.glow", "stash") },
    { section = "go", label = "crush panel", key = "c", run = safe_call("charm.tools.crush", "toggle") },
    { section = "go", label = "settings", key = "S", run = safe_call("charm.ui.settings", "open") },
    { section = "go", label = "help", key = "?", run = safe_call("charm.ui.help", "open") },
  }
  local shown = 0
  for _, entry in ipairs(load_recent()) do
    if shown >= 6 then
      break
    end
    if entry.path and vim.fn.filereadable(entry.path) == 1 then
      shown = shown + 1
      local path = entry.path
      rows[#rows + 1] = {
        section = "recent",
        label = util.relpath(path),
        path = path,
        time = entry.time,
        key = tostring(shown),
        run = function()
          require("charm.core.layout").open_file(path, "edit")
        end,
      }
    end
  end
  return rows
end

local function crush_status()
  local crush = require("charm.core.state").get("crush") or {}
  if crush.busy then
    return "●", "CharmSuccess", "crush busy", "CharmSuccess"
  end
  if crush.pending then
    return "●", "CharmHey", "crush waiting", "CharmHeyText"
  end
  if crush.status == "ready" then
    local lbl = (crush.model and crush.model ~= "") and ("crush · " .. util.truncate(crush.model, 16)) or "crush"
    return "●", "CharmSuccess", lbl, "CharmDim"
  end
  if crush.status == "starting" then
    return "●", "CharmWarn", "crush…", "CharmFaint"
  end
  return "●", "CharmFaint", "crush", "CharmFaint"
end

local function join(parts)
  local text, spans, at = {}, {}, 1
  for _, part in ipairs(parts) do
    local piece = part[1]
    text[#text + 1] = piece
    if part[2] and #piece > 0 then
      spans[#spans + 1] = { at, #piece, part[2], part[3] }
    end
    at = at + #piece
  end
  return table.concat(text), spans
end

local function shift(text, spans, n)
  if n <= 0 then
    return text, spans
  end
  local pad = string.rep(" ", n)
  local moved = {}
  for _, span in ipairs(spans) do
    moved[#moved + 1] = { span[1] + n, span[2], span[3], span[4] }
  end
  return pad .. text, moved
end

local function banner_line(line, row_idx, with_sides)
  local parts = {}
  if with_sides then
    for i = 0, 2 do
      parts[#parts + 1] = { "╱", "CharmSlash" .. (i * 2) }
    end
    parts[#parts + 1] = { "  ", nil }
  end
  local chars = util.chars(line)
  for i, ch in ipairs(chars) do
    if ch ~= " " then
      local idx = math.floor((i - 1) * 23 / math.max(#chars - 1, 1))
      parts[#parts + 1] = { ch, "CharmWord" .. idx }
    else
      parts[#parts + 1] = { ch, nil }
    end
  end
  if with_sides then
    parts[#parts + 1] = { "  ", nil }
    local count = RIGHT_STEPS[row_idx] or 3
    for i = 0, count - 1 do
      local s_idx = math.min(11, 4 + i)
      parts[#parts + 1] = { "╱", "CharmSlash" .. s_idx }
    end
    local max_step = RIGHT_STEPS[1]
    if count < max_step then
      parts[#parts + 1] = { string.rep(" ", max_step - count), nil }
    end
  end
  return join(parts)
end

local function paint()
  if painting or not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local win = vim.fn.bufwinid(bufnr)
  if win == -1 or not vim.api.nvim_win_is_valid(win) then
    return
  end
  painting = true
  local width = vim.api.nvim_win_get_width(win)
  local height = vim.api.nvim_win_get_height(win)
  if width < 24 or height < 10 then
    painting = false
    return
  end

  local with_sides = width >= 50
  local key_w = 5
  local list_w = math.min(54, math.max(36, width - 8))
  local blocks = {}
  local function add(text, spans, idx, align)
    blocks[#blocks + 1] = { text = text, spans = spans or {}, idx = idx, align = align or "left" }
  end

  -- Crush™ tag aligned above the wordmark
  local tag_prefix = with_sides and "     " or ""
  local tag_text, tag_spans = join({
    { tag_prefix, nil },
    { "Charm™", "CharmSecondary" },
  })
  add(tag_text, tag_spans, nil, "center")

  for i, line in ipairs(LOGO) do
    local t, sp = banner_line(line, i, with_sides)
    add(t, sp, nil, "center")
  end
  add("")

  -- Live status pill line: project ·  branch +N -N · ● crush · theme label
  local project = vim.fn.fnamemodify(vim.fn.getcwd(), ":t")
  if project == "" then
    project = "neovim"
  end
  local git = require("charm.core.state").get("git") or {}
  local branch = git.branch or ""
  local added = git.added or 0
  local deleted = git.deleted or 0
  local dot, dot_hl, c_label, c_hl = crush_status()
  local theme_label = require("charm.theme.palette").current().label or "charmtone"

  local function pill_parts(with_theme, with_diff, with_branch)
    local parts = {
      { util.truncate(project, 16), "CharmPrimary" },
    }
    if with_branch and branch ~= "" then
      parts[#parts + 1] = { "  ·  ", "CharmSep" }
      parts[#parts + 1] = { " " .. util.truncate(branch, 14), "CharmGitBranch" }
      if with_diff and (added > 0 or deleted > 0) then
        parts[#parts + 1] = { " ", nil }
        if added > 0 then
          parts[#parts + 1] = { "+" .. added, "CharmGitAdd" }
        end
        if added > 0 and deleted > 0 then
          parts[#parts + 1] = { " ", nil }
        end
        if deleted > 0 then
          parts[#parts + 1] = { "-" .. deleted, "CharmGitDel" }
        end
      end
    end
    parts[#parts + 1] = { "  ·  ", "CharmSep" }
    parts[#parts + 1] = { dot .. " ", dot_hl }
    parts[#parts + 1] = { c_label, c_hl }
    if with_theme then
      parts[#parts + 1] = { "  ·  ", "CharmSep" }
      parts[#parts + 1] = { theme_label, "CharmAccent" }
    end
    return parts
  end

  local max_meta = math.min(width - 6, 68)
  local meta_text, meta_spans = join(pill_parts(true, true, true))
  if util.display_width(meta_text) > max_meta then
    meta_text, meta_spans = join(pill_parts(true, false, true))
  end
  if util.display_width(meta_text) > max_meta then
    meta_text, meta_spans = join(pill_parts(false, false, true))
  end
  if util.display_width(meta_text) > max_meta then
    meta_text, meta_spans = join(pill_parts(false, false, false))
  end
  add(meta_text, meta_spans, nil, "center")
  add("")

  -- Quick actions section
  local have_recent = false
  for _, item in ipairs(items) do
    if item.section == "recent" then
      have_recent = true
      break
    end
  end

  for i, item in ipairs(items) do
    if item.section == "recent" then
      break
    end
    local key = item.key or ""
    local selected = i == cursor
    local cell = util.pad(key, key_w)
    local label = util.truncate(item.label, list_w - key_w - 4)
    local text, spans = join({
      { key, selected and "CharmPrimary" or "CharmHintKey" },
      { cell:sub(#key + 1), nil },
      { label, selected and "Normal" or "CharmDim" },
    })
    add(text, spans, i, "left")
  end

  -- Glow-style Recent Files section
  if have_recent then
    local function schedule_paint()
      if kitty_repaint then
        return
      end
      kitty_repaint = true
      vim.schedule(function()
        kitty_repaint = false
        paint()
      end)
    end
    add("")
    add("recent files", { { 1, 12, "CharmSection" } }, nil, "left")
    for i, item in ipairs(items) do
      if item.section == "recent" then
        local ic = require("charm.theme.icons").for_path(item.path or item.label)
        local kic = ic and ic.svg and kitty.get(ic.svg, schedule_paint) or nil
        local icon_text = kic and kic.text or ic.glyph
        local icon_hl = kic and kic.hl or ic.group
        local icon_w = kic and kic.width or util.display_width(ic.glyph)
        local selected = i == cursor
        local key = item.key or ""
        local cell = util.pad(key, key_w)
        local ago = item.time and item.time > 0 and util.relative_time(item.time) or ""
        local ago_w = ago ~= "" and (util.display_width(ago) + 2) or 0
        local max_label = math.max(12, list_w - key_w - icon_w - 2 - ago_w)
        local label = util.truncate(item.label, max_label)
        local gap = math.max(2, list_w - key_w - icon_w - 2 - util.display_width(label) - util.display_width(ago))
        local parts = {
          { key, selected and "CharmPrimary" or "CharmFaint" },
          { cell:sub(#key + 1), nil },
          { icon_text, icon_hl, kic and 200 or nil },
          { "  ", nil },
          { label, selected and "Normal" or "CharmMuted" },
        }
        if ago ~= "" then
          parts[#parts + 1] = { string.rep(" ", gap), nil }
          parts[#parts + 1] = { ago, "CharmFaint" }
        end
        local text, spans = join(parts)
        add(text, spans, i, "left")
      end
    end
  end

  add("")
  local hint, hint_spans = join({
    { "↑ ↓", "CharmHintKey" },
    { "  move", "CharmHintDesc" },
    { "  •  ", "CharmSep" },
    { "enter", "CharmHintKey" },
    { "  open", "CharmHintDesc" },
    { "  •  ", "CharmSep" },
    { "q", "CharmHintKey" },
    { "  quit", "CharmHintDesc" },
  })
  add(hint, hint_spans, nil, "center")

  -- Layout centering
  local block_w = list_w
  for _, block in ipairs(blocks) do
    if block.align == "center" then
      block_w = math.max(block_w, util.display_width(block.text))
    end
  end
  block_w = math.min(block_w, width - 4)
  local list_inset = math.max(0, math.floor((block_w - list_w) / 2))
  local left = math.max(3, math.floor((width - block_w) / 2) + 1)

  for _, block in ipairs(blocks) do
    local extra = list_inset
    if block.align == "center" then
      extra = math.max(0, math.floor((block_w - util.display_width(block.text)) / 2))
    end
    block.text, block.spans = shift(block.text, block.spans, left - 1 + extra)
    if util.display_width(block.text) > width then
      block.text = util.truncate(block.text, width)
    end
  end

  local top = math.max(0, math.floor((height - #blocks) / 2))
  local lines = {}
  local placed = {}
  row_of = {}
  for _ = 1, top do
    lines[#lines + 1] = ""
    placed[#placed + 1] = {}
  end
  local selected_row
  for _, block in ipairs(blocks) do
    lines[#lines + 1] = block.text
    placed[#placed + 1] = block.spans
    if block.idx then
      row_of[#lines] = block.idx
      if block.idx == cursor then
        selected_row = #lines
      end
    end
  end
  while #lines < height do
    lines[#lines + 1] = ""
    placed[#placed + 1] = {}
  end

  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)

  for row, spans in ipairs(placed) do
    local line = lines[row] or ""
    for _, span in ipairs(spans) do
      local start = span[1] - 1
      local stop = start + span[2]
      if start >= 0 and start < #line and stop > start then
        local ext = {
          end_col = math.min(#line, stop),
          hl_group = span[3],
        }
        if span[4] then
          ext.priority = span[4]
        end
        pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, row - 1, start, ext)
      end
    end
  end

  if selected_row then
    local rail_col = math.max(0, left + list_inset - 3)
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, selected_row - 1, rail_col, {
      virt_text = { { "▌", "CharmRail" } },
      virt_text_pos = "overlay",
    })
    if vim.api.nvim_get_current_buf() == bufnr then
      pcall(vim.api.nvim_win_set_cursor, 0, { selected_row, rail_col })
    end
  end
  painting = false
end

local function activate()
  local item = items[cursor]
  if item and item.run then
    item.run()
  end
end

local function move(delta)
  if #items == 0 then
    return
  end
  cursor = cursor + delta
  if cursor < 1 then
    cursor = #items
  elseif cursor > #items then
    cursor = 1
  end
  paint()
end

local function follow_cursor()
  if painting or not bufnr or vim.api.nvim_get_current_buf() ~= bufnr then
    return
  end
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  local idx = row_of[lnum]
  if idx and idx ~= cursor then
    cursor = idx
    paint()
  end
end

local function has_other_editor_wins(dash_buf)
  local ok_l, layout = pcall(require, "charm.core.layout")
  if not ok_l or type(layout.editor_wins) ~= "function" then
    return false
  end
  for _, w in ipairs(layout.editor_wins()) do
    if vim.api.nvim_win_is_valid(w) and vim.api.nvim_win_get_buf(w) ~= dash_buf then
      return true
    end
  end
  return false
end

local function sync_dash_tabline(dash_buf)
  local state = require("charm.core.state")
  if state.get("ui.zen") == true then
    vim.o.showtabline = 0
    return
  end
  if vim.api.nvim_get_current_buf() == dash_buf and not has_other_editor_wins(dash_buf) then
    vim.o.showtabline = 0
  else
    vim.o.showtabline = 2
  end
end

function M.open()
  items = actions()
  cursor = 1
  local cur = vim.api.nvim_get_current_buf()
  local reuse = vim.api.nvim_buf_get_name(cur) == "" and vim.bo[cur].buftype == "" and not vim.bo[cur].modified
  local buf = reuse and cur or vim.api.nvim_create_buf(false, true)
  if not reuse then
    vim.api.nvim_set_current_buf(buf)
  end
  pcall(vim.api.nvim_buf_set_name, buf, "charm://welcome")
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "charm_dash"
  vim.bo[buf].modifiable = true
  bufnr = buf
  vim.wo.number = false
  vim.wo.relativenumber = false
  vim.wo.signcolumn = "no"
  vim.wo.cursorline = false
  vim.wo.colorcolumn = ""
  vim.wo.winbar = ""
  vim.wo.list = false
  vim.wo.wrap = false
  vim.wo.statuscolumn = ""
  sync_dash_tabline(buf)
  paint()
  local opts = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set("n", "j", function() move(1) end, opts)
  vim.keymap.set("n", "k", function() move(-1) end, opts)
  vim.keymap.set("n", "<Down>", function() move(1) end, opts)
  vim.keymap.set("n", "<Up>", function() move(-1) end, opts)
  vim.keymap.set("n", "<C-n>", function() move(1) end, opts)
  vim.keymap.set("n", "<Tab>", function() move(1) end, opts)
  vim.keymap.set("n", "<S-Tab>", function() move(-1) end, opts)
  vim.keymap.set("n", "<CR>", activate, opts)
  vim.keymap.set("n", "<MouseMove>", function()
    if painting or not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end
    local pos = vim.fn.getmousepos()
    if not pos or not pos.winid or pos.winid == 0 or not vim.api.nvim_win_is_valid(pos.winid) then
      return
    end
    if vim.api.nvim_win_get_buf(pos.winid) ~= bufnr then
      return
    end
    local idx = pos.line and row_of[pos.line]
    if idx and idx ~= cursor then
      cursor = idx
      paint()
    end
  end, opts)
  vim.keymap.set("n", "<LeftMouse>", function()
    local pos = vim.fn.getmousepos()
    if not pos or not pos.winid or pos.winid == 0 or not vim.api.nvim_win_is_valid(pos.winid) then
      return
    end
    if vim.api.nvim_win_get_buf(pos.winid) ~= bufnr then
      pcall(vim.api.nvim_set_current_win, pos.winid)
      return
    end
    local idx = pos.line and row_of[pos.line]
    if idx then
      cursor = idx
      paint()
      activate()
    end
  end, opts)
  vim.keymap.set("n", "q", function()
    local layout = require("charm.core.layout")
    local other_editors = 0
    for _, w in ipairs(layout.editor_wins()) do
      if vim.api.nvim_win_get_buf(w) ~= buf then
        other_editors = other_editors + 1
      end
    end
    if other_editors == 0 then
      vim.cmd("qa")
    else
      vim.cmd("quit")
    end
  end, opts)
  for _, item in ipairs(items) do
    if item.key and item.key ~= "j" and item.key ~= "k" then
      vim.keymap.set("n", item.key, item.run, opts)
    end
  end
  vim.api.nvim_create_autocmd("BufEnter", {
    buffer = buf,
    callback = function()
      sync_dash_tabline(buf)
    end,
  })
  vim.api.nvim_create_autocmd("BufLeave", {
    buffer = buf,
    callback = function()
      vim.schedule(function()
        local state = require("charm.core.state")
        if state.get("ui.zen") == true then
          return
        end
        local cur_buf = vim.api.nvim_get_current_buf()
        if vim.api.nvim_buf_is_valid(cur_buf) and vim.bo[cur_buf].filetype ~= "charm_dash" then
          vim.o.showtabline = 2
        end
      end)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      if bufnr == buf then
        bufnr = nil
        row_of = {}
      end
      vim.schedule(function()
        local state = require("charm.core.state")
        if state.get("ui.zen") == true then
          return
        end
        local cur_buf = vim.api.nvim_get_current_buf()
        if vim.api.nvim_buf_is_valid(cur_buf) and vim.bo[cur_buf].filetype ~= "charm_dash" then
          vim.o.showtabline = 2
        end
      end)
    end,
  })
  vim.api.nvim_create_autocmd("VimResized", {
    buffer = buf,
    callback = function()
      if bufnr == buf then
        paint()
      end
    end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = buf,
    callback = follow_cursor,
  })
end

function M.setup()
  local function redraw()
    if bufnr and vim.api.nvim_buf_is_valid(bufnr) and util.has_ui() then
      paint()
    end
  end
  require("charm.core.state").on("crush", redraw)
  require("charm.core.state").on("git", redraw)
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = vim.api.nvim_create_augroup("charm_dash_tabline", { clear = true }),
    callback = function(ev)
      local state = require("charm.core.state")
      if state.get("ui.zen") == true then
        return
      end
      local b = ev.buf
      if not vim.api.nvim_buf_is_valid(b) then
        return
      end
      local ft = vim.bo[b].filetype
      local bt = vim.bo[b].buftype
      if ft == "charm_dash" then
        if not has_other_editor_wins(b) then
          vim.o.showtabline = 0
        end
      elseif bt == "" and not ft:match("^charm_") then
        vim.o.showtabline = 2
      end
    end,
  })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("charm_dash_theme", { clear = true }),
    callback = redraw,
  })
  vim.api.nvim_create_autocmd("StdinReadPre", {
    group = vim.api.nvim_create_augroup("charm_stdin", { clear = true }),
    callback = function()
      vim.g.charm_stdin = true
    end,
  })
  vim.api.nvim_create_autocmd("VimEnter", {
    group = vim.api.nvim_create_augroup("charm_dash", { clear = true }),
    callback = function()
      if vim.g.charm_stdin then
        return
      end
      local argc = vim.fn.argc()
      if argc == 1 and vim.fn.isdirectory(vim.fn.argv(0)) == 1 then
        vim.cmd.cd(vim.fn.argv(0))
        vim.cmd("enew")
        pcall(function()
          require("charm.ui.explorer").open()
          vim.cmd("wincmd p")
        end)
        M.open()
        return
      end
      if argc == 0 then
        local ok, err = pcall(M.open)
        if not ok then
          vim.schedule(function()
            vim.notify("welcome: " .. tostring(err), vim.log.levels.ERROR)
          end)
        end
      end
    end,
  })
end

return M
