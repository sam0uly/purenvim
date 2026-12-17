local util = require("charm.core.util")
local charm_state = require("charm.core.state")

local M = {}

local expanded = {}
local view = {
  win = nil,
  buf = nil,
  cwd = nil,
  rows = {},
  filter = nil,
  active_path = nil,
  header_lines = 0,
}

local ns = vim.api.nvim_create_namespace("charm_explorer")
local rail_ns = vim.api.nvim_create_namespace("charm_explorer_rail")
local hover_ns = vim.api.nvim_create_namespace("charm_explorer_hover")
local rail_id = 1
local hover_lnum = nil
local au_group = vim.api.nvim_create_augroup("charm_explorer_events", { clear = true })
local repaint_timer = nil

local function norm(path)
  if not path or path == "" then
    return ""
  end
  return (vim.fs.normalize(path):gsub("/+$", ""))
end

local function show_hidden()
  return charm_state.get("explorer.show_hidden") == true
end

local function is_open()
  if not (view.win ~= nil and vim.api.nvim_win_is_valid(view.win) and view.buf ~= nil and vim.api.nvim_buf_is_valid(view.buf)) then
    return false
  end
  return vim.api.nvim_win_get_tabpage(view.win) == vim.api.nvim_get_current_tabpage()
end

local function current_file_path()
  local cur_win = vim.api.nvim_get_current_win()
  if is_open() and cur_win == view.win then
    return view.active_path
  end
  local buf = vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
    return view.active_path
  end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" then
    return view.active_path
  end
  return norm(name)
end

local function git_mark(path, is_dir)
  local git = require("charm.tools.git")
  local root = git.root()
  local rel = util.relpath(path, root or view.cwd)
  local st = git.status_of(rel) or git.status_of(path)
  if not st and is_dir then
    local prefix = rel:gsub("/+$", "") .. "/"
    for fpath, fst in pairs(git.files()) do
      if fpath:sub(1, #prefix) == prefix then
        st = fst
        break
      end
    end
  end
  if not st then
    return nil, nil
  end
  if st:find("D") then
    return "D", "CharmGitDel"
  end
  if st:find("%?") then
    return "?", "CharmGitAdd"
  end
  if st:find("A") then
    return "A", "CharmGitAdd"
  end
  if st:find("M") or st:find("R") then
    return "M", "CharmGitMod"
  end
  local trimmed = vim.trim(st)
  if trimmed == "" then
    return nil, nil
  end
  return trimmed:sub(1, 1), "CharmWarn"
end

local function diag_map()
  local map = {}
  for _, d in ipairs(vim.diagnostic.get(nil)) do
    if d.bufnr and vim.api.nvim_buf_is_valid(d.bufnr) then
      local name = vim.api.nvim_buf_get_name(d.bufnr)
      if name ~= "" then
        local key = norm(name)
        local entry = map[key]
        if not entry then
          entry = { e = 0, w = 0 }
          map[key] = entry
        end
        if d.severity == vim.diagnostic.severity.ERROR then
          entry.e = entry.e + 1
        elseif d.severity == vim.diagnostic.severity.WARN then
          entry.w = entry.w + 1
        end
      end
    end
  end
  return map
end

local function list_dir(path)
  local entries = {}
  local hidden = show_hidden()
  local ok, iter = pcall(vim.fs.dir, path)
  if not ok or not iter then
    return entries
  end
  for name, typ in iter do
    if name ~= ".git" and (hidden or name:sub(1, 1) ~= ".") then
      entries[#entries + 1] = { name = name, type = typ }
    end
  end
  table.sort(entries, function(a, b)
    if a.type ~= b.type then
      return a.type == "directory"
    end
    return a.name:lower() < b.name:lower()
  end)
  return entries
end

local function build(dir, depth)
  local rows = {}
  local entries = list_dir(dir)
  for _, entry in ipairs(entries) do
    local path = dir .. "/" .. entry.name
    local is_dir = entry.type == "directory"
    local is_exp = is_dir and expanded[path] == true
    rows[#rows + 1] = {
      name = entry.name,
      path = path,
      dir = is_dir,
      depth = depth,
      open = is_exp,
    }
    if is_exp then
      local child = build(path, depth + 1)
      for _, row in ipairs(child) do
        rows[#rows + 1] = row
      end
    end
  end
  return rows
end

local SKIP_FILTER_DIRS = {
  node_modules = true,
  [".git"] = true,
  target = true,
  dist = true,
  build = true,
  [".next"] = true,
  [".nuxt"] = true,
  __pycache__ = true,
  vendor = true,
}

local function build_filtered(dir, depth, query, max_depth, budget)
  if depth > max_depth or budget.left <= 0 then
    return {}
  end
  local rows = {}
  local entries = list_dir(dir)
  for _, entry in ipairs(entries) do
    if budget.left <= 0 then
      break
    end
    local path = dir .. "/" .. entry.name
    local is_dir = entry.type == "directory"
    local matched = entry.name:lower():find(query, 1, true) ~= nil
    if is_dir then
      local children = {}
      if not SKIP_FILTER_DIRS[entry.name] then
        children = build_filtered(path, depth + 1, query, max_depth, budget)
      end
      if matched or #children > 0 then
        budget.left = budget.left - 1
        rows[#rows + 1] = {
          name = entry.name,
          path = path,
          dir = true,
          depth = depth,
          open = #children > 0,
        }
        for _, child in ipairs(children) do
          rows[#rows + 1] = child
        end
      end
    elseif matched then
      budget.left = budget.left - 1
      rows[#rows + 1] = {
        name = entry.name,
        path = path,
        dir = false,
        depth = depth,
        open = false,
      }
    end
  end
  return rows
end

local function rail()
  if not is_open() then
    return
  end
  local lnum = vim.api.nvim_win_get_cursor(view.win)[1]
  vim.api.nvim_buf_clear_namespace(view.buf, rail_ns, 0, -1)
  pcall(vim.api.nvim_buf_set_extmark, view.buf, rail_ns, lnum - 1, 0, {
    virt_text = { { "▌", "CharmRail" } },
    virt_text_pos = "overlay",
    id = rail_id,
    priority = 60,
  })
end

local paint

local function schedule_repaint()
  if repaint_timer then
    return
  end
  repaint_timer = vim.uv.new_timer()
  if not repaint_timer then
    vim.schedule(function()
      if is_open() then
        paint()
      end
    end)
    return
  end
  repaint_timer:start(40, 0, function()
    if repaint_timer then
      pcall(function()
        repaint_timer:stop()
        repaint_timer:close()
      end)
      repaint_timer = nil
    end
    vim.schedule(function()
      if is_open() then
        paint()
      end
    end)
  end)
end

paint = function(focus_path)
  if not is_open() then
    return
  end
  local icons = require("charm.theme.icons")
  local kitty = require("charm.theme.kitty")
  local diags = diag_map()
  local lines = {}
  local meta = {}
  local focus_line
  local active_norm = view.active_path and norm(view.active_path) or nil

  view.header_lines = 0
  if view.filter and view.filter ~= "" then
    lines[1] = "  / " .. view.filter .. "  (esc clear)"
    view.header_lines = 1
  end

  local offset = view.header_lines
  for i, row in ipairs(view.rows) do
    local line_idx = i + offset
    -- Always use explicit 3-space nesting per depth level (matches 2-cell icon + 1 space)
    local indent = string.rep("   ", row.depth)
    local ic = row.dir and icons.for_dir(row.name, row.open) or icons.for_path(row.path)
    local kic = ic.svg and kitty.get(ic.svg, schedule_repaint) or nil
    local icon_text = kic and kic.text or ic.glyph
    local icon_hl = kic and kic.hl or ic.group

    local name = row.dir and (row.name .. "/") or row.name
    local prefix = "  " .. indent
    local icon_col = 2 + #indent
    local name_col = icon_col + #icon_text + 1
    lines[line_idx] = prefix .. icon_text .. " " .. name

    local row_norm = norm(row.path)
    meta[line_idx] = {
      row = row,
      row_norm = row_norm,
      depth = row.depth,
      icon_col = icon_col,
      icon_len = #icon_text,
      icon_hl = icon_hl,
      name_col = name_col,
      is_active = (not row.dir) and active_norm ~= nil and row_norm == active_norm,
    }
    if focus_path and row_norm == norm(focus_path) then
      focus_line = line_idx
    end
  end

  if #view.rows == 0 then
    lines[offset + 1] = view.filter and "  no matches" or "  empty"
  end

  local stay = vim.api.nvim_win_get_cursor(view.win)[1]
  vim.bo[view.buf].modifiable = true
  vim.api.nvim_buf_set_lines(view.buf, 0, -1, false, lines)
  vim.bo[view.buf].modifiable = false

  local min_line = math.min(#lines, offset + 1)
  local target_line = focus_line or math.max(min_line, math.min(stay, #lines))
  pcall(vim.api.nvim_win_set_cursor, view.win, { math.max(1, target_line), 0 })

  vim.api.nvim_buf_clear_namespace(view.buf, ns, 0, -1)

  if view.header_lines == 1 then
    local ftext = lines[1]
    vim.api.nvim_buf_set_extmark(view.buf, ns, 0, 2, {
      end_col = 3,
      hl_group = "CharmPrompt",
    })
    local q_end = 4 + #view.filter
    vim.api.nvim_buf_set_extmark(view.buf, ns, 0, 4, {
      end_col = q_end,
      hl_group = "CharmSecondary",
    })
    vim.api.nvim_buf_set_extmark(view.buf, ns, 0, q_end, {
      end_col = #ftext,
      hl_group = "CharmFaint",
    })
  end

  if #view.rows == 0 then
    vim.api.nvim_buf_set_extmark(view.buf, ns, offset, 0, {
      end_col = #lines[offset + 1],
      hl_group = "CharmFaint",
    })
  end

  for line_idx, m in pairs(meta) do
    local l0 = line_idx - 1
    local row = m.row

    -- Icon (Kitty PNG placeholder or Nerd Font glyph; high priority so CursorLine never clobbers Kitty ID fg)
    vim.api.nvim_buf_set_extmark(view.buf, ns, l0, m.icon_col, {
      end_col = m.icon_col + m.icon_len,
      hl_group = m.icon_hl,
      priority = 300,
    })

    -- Git status & diagnostics
    local gmark, ggroup = git_mark(row.path, row.dir)
    local d = diags[m.row_norm]

    -- Filename / directory name highlight
    local name_hl
    if m.is_active then
      name_hl = "CharmSecondary"
    elseif row.dir then
      name_hl = "CharmDir"
    elseif ggroup then
      name_hl = ggroup
    else
      name_hl = "CharmFile"
    end
    vim.api.nvim_buf_set_extmark(view.buf, ns, l0, m.name_col, {
      end_col = #lines[line_idx],
      hl_group = name_hl,
    })

    -- Right-aligned badges: active dot, diagnostics, git status
    local badges = {}
    if m.is_active then
      badges[#badges + 1] = { "●", "CharmSecondary" }
    end
    if d then
      if d.e > 0 then
        if #badges > 0 then
          badges[#badges + 1] = { " ", "Normal" }
        end
        badges[#badges + 1] = { "E" .. tostring(d.e), "DiagnosticError" }
      end
      if d.w > 0 then
        if #badges > 0 then
          badges[#badges + 1] = { " ", "Normal" }
        end
        badges[#badges + 1] = { "W" .. tostring(d.w), "DiagnosticWarn" }
      end
    end
    if gmark then
      if #badges > 0 then
        badges[#badges + 1] = { " ", "Normal" }
      end
      badges[#badges + 1] = { gmark, ggroup }
    end
    if #badges > 0 then
      badges[#badges + 1] = { " ", "Normal" }
      vim.api.nvim_buf_set_extmark(view.buf, ns, l0, 0, {
        virt_text = badges,
        virt_text_pos = "right_align",
      })
    end
  end

  vim.wo[view.win].winbar = " "
  vim.wo[view.win].cursorline = true
  rail()
end

local function rebuild(focus_path)
  if not view.cwd then
    return
  end
  if view.filter and view.filter ~= "" then
    local q = view.filter:lower()
    view.rows = build_filtered(view.cwd, 0, q, 6, { left = 400 })
  else
    view.rows = build(view.cwd, 0)
  end
  paint(focus_path)
end

local function current_row()
  if not is_open() then
    return nil
  end
  local lnum = vim.api.nvim_win_get_cursor(view.win)[1]
  local idx = lnum - view.header_lines
  if idx < 1 then
    return nil, lnum
  end
  return view.rows[idx], lnum
end

function M.row_at(lnum)
  if not is_open() or not lnum then
    return nil
  end
  local idx = lnum - view.header_lines
  if idx < 1 or idx > #view.rows then
    return nil
  end
  local row = view.rows[idx]
  if not row then
    return nil
  end
  return {
    name = row.name,
    path = row.path,
    dir = row.dir == true,
    open = row.open == true,
  }
end

local function clear_hover()
  hover_lnum = nil
  if view.buf and vim.api.nvim_buf_is_valid(view.buf) then
    pcall(vim.api.nvim_buf_clear_namespace, view.buf, hover_ns, 0, -1)
  end
end

local function set_hover(lnum)
  if not is_open() then
    return
  end
  if not lnum or not M.row_at(lnum) then
    clear_hover()
    return
  end
  if hover_lnum == lnum then
    return
  end
  hover_lnum = lnum
  pcall(vim.api.nvim_buf_clear_namespace, view.buf, hover_ns, 0, -1)
  pcall(vim.api.nvim_buf_set_extmark, view.buf, hover_ns, lnum - 1, 0, {
    line_hl_group = "CursorLine",
    priority = 30,
  })
end

local function open_file(path, mode)
  view.active_path = norm(path)
  require("charm.core.layout").open_file(path, mode)
end

local function toggle_row()
  local row = current_row()
  if not row then
    return
  end
  if row.dir then
    expanded[row.path] = not expanded[row.path]
    rebuild(row.path)
    return
  end
  open_file(row.path, "edit")
end

local function collapse_or_parent()
  local row = current_row()
  if not row then
    return
  end
  if row.dir and row.open then
    expanded[row.path] = false
    rebuild(row.path)
    return
  end
  local parent = norm(vim.fs.dirname(row.path))
  if parent == "" or parent == norm(view.cwd) then
    return
  end
  for i, r in ipairs(view.rows) do
    if norm(r.path) == parent then
      pcall(vim.api.nvim_win_set_cursor, view.win, { i + view.header_lines, 0 })
      rail()
      return
    end
  end
end

local function prompt_filter()
  require("charm.ui.input").ask({
    prompt = "filter files",
    default = view.filter or "",
  }, function(input)
    if input == nil then
      return
    end
    local clean = vim.trim(input)
    view.filter = clean ~= "" and clean or nil
    rebuild()
  end)
end

local function clear_filter()
  if view.filter then
    view.filter = nil
    rebuild()
    return true
  end
  return false
end

local function open_help()
  local modal = require("charm.ui.modal")
  local shortcuts = {
    { "<CR> / l / o", "open file or toggle folder" },
    { "h", "collapse folder or jump to parent" },
    { "v / s / t", "open in vsplit / split / tab" },
    { "a", "new file (trailing / for folder)" },
    { "A", "new file/folder at project root" },
    { "r", "rename entry" },
    { "d", "delete entry" },
    { "c", "copy full path" },
    { "/", "filter tree by filename" },
    { "f / <Esc>", "clear filter (or return to editor)" },
    { "H / .", "toggle hidden files" },
    { "R", "refresh tree & git status" },
    { "?", "show this help" },
    { "q", "close explorer" },
  }
  local lines = { "" }
  for _, item in ipairs(shortcuts) do
    lines[#lines + 1] = string.format("  %-14s %s", item[1], item[2])
  end
  lines[#lines + 1] = ""

  local buf = modal.open({
    title = "explorer shortcuts",
    lines = lines,
    width = 52,
    height = #lines,
    readonly = true,
    enter = true,
    hints = {
      { "q / esc", "close" },
    },
  })
  local hns = vim.api.nvim_create_namespace("charm_explorer_help")
  for idx = 1, #shortcuts do
    vim.api.nvim_buf_set_extmark(buf, hns, idx, 2, {
      end_col = 16,
      hl_group = "CharmHintKey",
    })
    vim.api.nvim_buf_set_extmark(buf, hns, idx, 17, {
      end_col = #lines[idx + 1],
      hl_group = "CharmDim",
    })
  end
end

local function create_in_dir(base_dir, is_folder)
  local target_base = norm(base_dir or view.cwd or vim.fn.getcwd())
  local prompt = is_folder and "new folder" or "new file (trailing / for dir)"
  require("charm.ui.input").ask({
    prompt = prompt,
    default = "",
  }, function(input)
    if not input or vim.trim(input) == "" then
      return
    end
    local clean = vim.trim(input):gsub("^/+", "")
    local is_dir = is_folder or clean:sub(-1) == "/"
    local target = norm(target_base .. "/" .. clean)
    if is_dir then
      vim.fn.mkdir(target, "p")
    else
      vim.fn.mkdir(vim.fs.dirname(target), "p")
      if vim.fn.filereadable(target) == 0 then
        vim.fn.writefile({}, target)
      end
    end
    expanded[target_base] = true
    local p = norm(vim.fs.dirname(target))
    while p ~= "" and #p >= #norm(view.cwd) do
      expanded[p] = true
      if p == norm(view.cwd) then
        break
      end
      p = norm(vim.fs.dirname(p))
    end
    rebuild(target)
    require("charm.ui.notify").push("created " .. util.relpath(target, view.cwd), "okay")
  end)
end

local function create_entry()
  local row = current_row()
  local base_dir = view.cwd
  if row then
    base_dir = row.dir and row.path or vim.fs.dirname(row.path)
  end
  create_in_dir(base_dir, false)
end

function M.root()
  return view.cwd
end

function M.create_in(base_dir, is_folder)
  if not is_open() then
    return
  end
  create_in_dir(base_dir or view.cwd, is_folder == true)
end

function M.create_in_root(is_folder)
  if not is_open() then
    M.open()
  end
  create_in_dir(view.cwd, is_folder == true)
end

function M.focus_root()
  if not is_open() then
    M.open()
    return
  end
  vim.api.nvim_set_current_win(view.win)
  local max_l = vim.api.nvim_buf_line_count(view.buf)
  local target = math.max(1, math.min(max_l, view.header_lines + 1))
  pcall(vim.api.nvim_win_set_cursor, view.win, { target, 0 })
  rail()
end

function M.collapse_all()
  if not is_open() then
    return
  end
  expanded = {}
  rebuild()
end

local function rename_entry()
  local row = current_row()
  if not row then
    return
  end
  require("charm.ui.input").ask({
    prompt = "rename " .. row.name,
    default = row.name,
  }, function(input)
    if not input or vim.trim(input) == "" or input == row.name then
      return
    end
    local new_path = norm(vim.fs.dirname(row.path) .. "/" .. vim.trim(input))
    vim.fn.mkdir(vim.fs.dirname(new_path), "p")
    local ok, err = vim.uv.fs_rename(row.path, new_path)
    if not ok then
      require("charm.ui.notify").push("rename failed: " .. tostring(err), "fail")
      return
    end
    if expanded[row.path] then
      expanded[row.path] = nil
      expanded[new_path] = true
    end
    rebuild(new_path)
    require("charm.ui.notify").push("renamed to " .. vim.fn.fnamemodify(new_path, ":t"), "okay")
  end)
end

local function delete_entry()
  local row = current_row()
  if not row then
    return
  end
  require("charm.ui.modal").confirm({
    title = "delete",
    message = "Delete " .. row.name .. "?",
    danger = true,
    default = false,
  }, function(ok)
    if not ok then
      return
    end
    local res = vim.fn.delete(row.path, row.dir and "rf" or "")
    if res ~= 0 then
      require("charm.ui.notify").push("delete failed: " .. row.name, "fail")
      return
    end
    expanded[row.path] = nil
    rebuild()
    require("charm.ui.notify").push("deleted " .. row.name, "okay")
  end)
end

local function copy_path()
  local row = current_row()
  if not row then
    return
  end
  vim.fn.setreg("+", row.path)
  require("charm.ui.notify").push("copied " .. util.relpath(row.path, view.cwd), "okay")
end

local function toggle_hidden()
  local val = charm_state.toggle("explorer.show_hidden")
  rebuild()
  require("charm.ui.notify").push("hidden files " .. (val and "shown" or "hidden"), "info")
end

function M.toggle_hidden()
  toggle_hidden()
end

function M.refresh()
  if not is_open() then
    return
  end
  require("charm.tools.git").refresh(true, function()
    if is_open() then
      rebuild()
    end
  end)
  rebuild()
end

function M.win_width()
  if is_open() then
    return vim.api.nvim_win_get_width(view.win)
  end
  return 0
end

function M.close()
  if view.win and vim.api.nvim_win_is_valid(view.win) then
    pcall(vim.api.nvim_win_close, view.win, true)
  end
  view.win = nil
  view.buf = nil
  view.filter = nil
end

function M.open(root)
  local target_cwd = norm(root or vim.fn.getcwd())
  view.active_path = current_file_path()

  if is_open() then
    vim.wo[view.win].winfixwidth = true
    vim.wo[view.win].winbar = " "
    if root and target_cwd ~= view.cwd then
      view.cwd = target_cwd
      view.filter = nil
      rebuild()
    else
      paint()
    end
    vim.api.nvim_set_current_win(view.win)
    return
  end

  view.cwd = target_cwd
  view.rows = view.filter and build_filtered(view.cwd, 0, view.filter:lower(), 6, { left = 400 })
    or build(view.cwd, 0)

  local width = charm_state.get("explorer.width") or 34
  vim.cmd("topleft " .. tostring(width) .. "vsplit")
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(win, buf)

  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "charm_explorer"
  vim.bo[buf].modifiable = false
  pcall(vim.api.nvim_buf_set_name, buf, "charm://files")

  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].winfixwidth = true
  vim.wo[win].statuscolumn = ""
  vim.wo[win].winbar = " "
  vim.wo[win].wrap = false
  vim.wo[win].winhighlight = "Normal:CharmFloat,EndOfBuffer:CharmFloat,WinSeparator:CharmBorderFocus,CursorLine:CursorLine"

  view.win = win
  view.buf = buf
  paint()
  vim.wo[win].cursorline = true
  pcall(vim.cmd.redrawtabline)

  vim.defer_fn(function()
    if is_open() then
      paint()
      pcall(vim.cmd.redrawtabline)
    end
  end, 60)

  local opts = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set("n", "<CR>", toggle_row, opts)
  vim.keymap.set("n", "o", toggle_row, opts)
  vim.keymap.set("n", "l", toggle_row, opts)
  vim.keymap.set("n", "h", collapse_or_parent, opts)
  vim.keymap.set("n", "v", function()
    local row = current_row()
    if row and not row.dir then
      open_file(row.path, "vsplit")
    end
  end, opts)
  vim.keymap.set("n", "s", function()
    local row = current_row()
    if row and not row.dir then
      open_file(row.path, "split")
    end
  end, opts)
  vim.keymap.set("n", "t", function()
    local row = current_row()
    if row and not row.dir then
      open_file(row.path, "tab")
    end
  end, opts)
  vim.keymap.set("n", "a", create_entry, opts)
  vim.keymap.set("n", "A", function()
    M.create_in_root(false)
  end, opts)
  vim.keymap.set("n", "r", rename_entry, opts)
  vim.keymap.set("n", "d", delete_entry, opts)
  vim.keymap.set("n", "c", copy_path, opts)
  vim.keymap.set("n", "/", prompt_filter, opts)
  vim.keymap.set("n", "f", function()
    if not clear_filter() then
      prompt_filter()
    end
  end, opts)
  vim.keymap.set("n", "?", open_help, opts)
  vim.keymap.set("n", "H", toggle_hidden, opts)
  vim.keymap.set("n", ".", toggle_hidden, opts)
  vim.keymap.set("n", "R", function()
    require("charm.tools.git").refresh(true, function()
      if is_open() then
        rebuild()
      end
    end)
    rebuild()
  end, opts)
  vim.keymap.set("n", "q", M.close, opts)
  vim.keymap.set("n", "<Esc>", function()
    if clear_filter() then
      return
    end
    require("charm.core.layout").ensure_editor_win()
  end, opts)
  vim.keymap.set("n", "<MouseMove>", function()
    local pos = vim.fn.getmousepos()
    if pos and pos.winid == view.win and pos.line and pos.line > 0 then
      set_hover(pos.line)
    else
      clear_hover()
    end
  end, opts)
  vim.keymap.set("n", "<LeftMouse>", function()
    local pos = vim.fn.getmousepos()
    if not pos or not pos.winid or pos.winid == 0 then
      return
    end
    if pos.winid ~= view.win then
      clear_hover()
      if vim.api.nvim_win_is_valid(pos.winid) then
        pcall(vim.api.nvim_set_current_win, pos.winid)
        if pos.line and pos.line > 0 then
          local tbuf = vim.api.nvim_win_get_buf(pos.winid)
          local max_l = vim.api.nvim_buf_line_count(tbuf)
          local line = math.max(1, math.min(pos.line, max_l))
          local col = math.max(0, (pos.column or 1) - 1)
          pcall(vim.api.nvim_win_set_cursor, pos.winid, { line, col })
        end
      end
      return
    end
    if not is_open() or not pos.line or pos.line < 1 then
      return
    end
    pcall(vim.api.nvim_set_current_win, view.win)
    local max_l = vim.api.nvim_buf_line_count(view.buf)
    local target = math.max(1, math.min(pos.line, max_l))
    pcall(vim.api.nvim_win_set_cursor, view.win, { target, 0 })
    local row = M.row_at(target)
    if not row then
      return
    end
    if row.dir then
      expanded[row.path] = not expanded[row.path]
      rebuild(row.path)
    else
      open_file(row.path, "edit")
    end
  end, opts)

  local function page_tree(dir)
    if not is_open() then
      return
    end
    local max_l = vim.api.nvim_buf_line_count(view.buf)
    if max_l < 1 then
      return
    end
    local min_l = math.min(view.header_lines + 1, max_l)
    local step = math.max(1, vim.api.nvim_win_get_height(view.win) - 2)
    local cur = vim.api.nvim_win_get_cursor(view.win)[1]
    local target = math.max(min_l, math.min(max_l, cur + dir * step))
    pcall(vim.api.nvim_win_set_cursor, view.win, { target, 0 })
    rail()
  end
  vim.keymap.set("n", "<PageDown>", function()
    page_tree(1)
  end, opts)
  vim.keymap.set("n", "<PageUp>", function()
    page_tree(-1)
  end, opts)

  vim.api.nvim_create_autocmd({ "BufLeave", "WinLeave" }, {
    buffer = buf,
    callback = clear_hover,
  })

  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = buf,
    callback = function()
      if not is_open() then
        return
      end
      rail()
    end,
  })

  vim.api.nvim_create_autocmd("BufWinEnter", {
    buffer = buf,
    callback = function()
      if is_open() then
        schedule_repaint()
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      if view.buf == buf then
        view.win = nil
        view.buf = nil
        vim.schedule(function()
          pcall(vim.cmd.redrawtabline)
        end)
      end
    end,
  })
end

function M.reveal()
  local file = norm(vim.api.nvim_buf_get_name(0))
  local root = norm(vim.fn.getcwd())
  if file ~= "" and file:sub(1, #root + 1) ~= root .. "/" and file ~= root then
    local git_root = require("charm.tools.git").root()
    if git_root and file:sub(1, #norm(git_root) + 1) == norm(git_root) .. "/" then
      root = norm(git_root)
    else
      root = norm(vim.fs.dirname(file))
    end
  end

  if file ~= "" then
    view.active_path = file
    local rel = util.relpath(file, root)
    for seg in rel:gmatch("[^/]+") do
      if seg:sub(1, 1) == "." and not show_hidden() then
        charm_state.set("explorer.show_hidden", true)
        break
      end
    end
    local dir = norm(vim.fs.dirname(file))
    while dir ~= "" and #dir > #root do
      expanded[dir] = true
      local parent = norm(vim.fs.dirname(dir))
      if parent == dir then
        break
      end
      dir = parent
    end
  end

  M.open(root)
  if file ~= "" then
    view.filter = nil
    rebuild(file)
  end
end

function M.toggle()
  if is_open() then
    M.close()
  else
    M.open()
  end
end

charm_state.on("git", function()
  if is_open() then
    paint()
  end
end)

charm_state.on("explorer", function(_, val)
  if is_open() then
    local w = charm_state.get("explorer.width")
    if type(w) == "number" and w >= 18 and w <= 80 then
      pcall(vim.api.nvim_win_set_width, view.win, w)
    end
    rebuild()
    pcall(vim.cmd.redrawtabline)
  end
end)

vim.api.nvim_create_autocmd("DirChanged", {
  group = au_group,
  callback = function()
    local next_cwd = norm(vim.fn.getcwd())
    if next_cwd ~= "" and next_cwd ~= view.cwd then
      view.cwd = next_cwd
      expanded = {}
      view.filter = nil
      if is_open() then
        rebuild()
        pcall(vim.cmd.redrawtabline)
      end
    end
  end,
})

vim.api.nvim_create_autocmd("TabEnter", {
  group = au_group,
  callback = function()
    pcall(vim.cmd.redrawtabline)
  end,
})

vim.api.nvim_create_autocmd("WinClosed", {
  group = au_group,
  callback = function(ev)
    if view.win and tostring(view.win) == tostring(ev.match) then
      view.win = nil
      view.buf = nil
      vim.schedule(function()
        pcall(vim.cmd.redrawtabline)
      end)
    end
  end,
})

vim.api.nvim_create_autocmd("DiagnosticChanged", {
  group = au_group,
  callback = function()
    if is_open() then
      paint()
    end
  end,
})

vim.api.nvim_create_autocmd("BufEnter", {
  group = au_group,
  callback = function(ev)
    if not is_open() then
      return
    end
    local buf = ev.buf
    if not buf or not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    if vim.bo[buf].buftype ~= "" then
      return
    end
    local name = vim.api.nvim_buf_get_name(buf)
    if name == "" then
      return
    end
    local p = norm(name)
    if p ~= view.active_path then
      view.active_path = p
      paint()
    end
  end,
})

return M
