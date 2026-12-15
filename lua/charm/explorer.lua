local util = require("charm.util")

local M = {}

local state = {
  win = nil,
  buf = nil,
  cwd = nil,
  rows = {},
}

local ns = vim.api.nvim_create_namespace("charm_explorer")

local function git_mark(path)
  local rel = util.relpath(path)
  local st = require("charm.git").status_of(rel) or require("charm.git").status_of(path)
  if not st then
    return nil, nil
  end
  if st:find("D") then
    return "D", "CharmGitDel"
  end
  if st:find("A") or st:find("?") then
    return "A", "CharmGitAdd"
  end
  if st:find("M") or st:find("R") then
    return "M", "CharmGitMod"
  end
  return vim.trim(st), "CharmWarn"
end

local function list_dir(path)
  local entries = {}
  for name, typ in vim.fs.dir(path) do
    if name ~= ".git" then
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

local function build(dir, depth, open)
  local rows = {}
  local entries = list_dir(dir)
  for _, entry in ipairs(entries) do
    local path = dir .. "/" .. entry.name
    local is_dir = entry.type == "directory"
    rows[#rows + 1] = {
      name = entry.name,
      path = path,
      dir = is_dir,
      depth = depth,
      open = open[path] == true,
    }
    if is_dir and open[path] then
      local child = build(path, depth + 1, open)
      for _, row in ipairs(child) do
        rows[#rows + 1] = row
      end
    end
  end
  return rows
end

local function paint()
  if not state.buf or not vim.api.nvim_buf_is_valid(state.buf) then
    return
  end
  local icons = require("charm.icons")
  local lines = {}
  local marks = {}
  for _, row in ipairs(state.rows) do
    local indent = string.rep("  ", row.depth)
    local arrow = row.dir and (row.open and "▾ " or "▸ ") or "  "
    local ic = row.dir and icons.folder(row.open, row.name) or icons.for_path(row.path)
    local name = row.dir and (row.name .. "/") or row.name
    local prefix = " " .. indent .. arrow
    lines[#lines + 1] = prefix .. ic.glyph .. " " .. name
    marks[#marks + 1] = { col = #prefix, len = #ic.glyph, group = ic.group, dir = row.dir, name = row.name }
  end
  if #lines == 0 then
    lines[1] = "  empty"
  end
  local stay
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    stay = vim.api.nvim_win_get_cursor(state.win)[1]
  end
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  if stay and state.win and vim.api.nvim_win_is_valid(state.win) then
    pcall(vim.api.nvim_win_set_cursor, state.win, { math.min(stay, #lines), 0 })
  end
  vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  for i, row in ipairs(state.rows) do
    local mark, group = git_mark(row.path)
    if mark then
      vim.api.nvim_buf_set_extmark(state.buf, ns, i - 1, 0, {
        virt_text = { { mark, group } },
        virt_text_pos = "right_align",
      })
    end
    local mark = marks[i]
    if mark then
      vim.api.nvim_buf_set_extmark(state.buf, ns, i - 1, mark.col, {
        end_col = mark.col + mark.len,
        hl_group = mark.group,
      })
      if mark.dir then
        local start = lines[i]:find(mark.name, 1, true) or 1
        vim.api.nvim_buf_set_extmark(state.buf, ns, i - 1, start - 1, {
          end_col = #lines[i],
          hl_group = "CharmDir",
        })
      end
    end
  end
  rail()
end

function rail()
  if not state.win or not vim.api.nvim_win_is_valid(state.win) then
    return
  end
  local lnum = vim.api.nvim_win_get_cursor(state.win)[1]
  vim.api.nvim_buf_set_extmark(state.buf, ns, lnum - 1, 0, {
    virt_text = { { "▌", "CharmRail" } },
    virt_text_pos = "overlay",
    id = 1,
  })
end

local function toggle_row()
  local lnum = vim.api.nvim_win_get_cursor(state.win)[1]
  local row = state.rows[lnum]
  if not row then
    return
  end
  if row.dir then
    state.open[row.path] = not state.open[row.path]
    state.rows = build(state.cwd, 0, state.open)
    paint()
    return
  end
  vim.cmd("wincmd p")
  vim.cmd("edit " .. vim.fn.fnameescape(row.path))
end

function M.close()
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    pcall(vim.api.nvim_win_close, state.win, true)
  end
  state.win = nil
  state.buf = nil
end

function M.open()
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    vim.api.nvim_set_current_win(state.win)
    return
  end
  state.cwd = vim.fn.getcwd():gsub("/$", "")
  state.open = state.open or {}
  state.rows = build(state.cwd, 0, state.open)
  vim.cmd("topleft 34vsplit")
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
  vim.wo[win].cursorline = false
  vim.wo[win].winfixwidth = true
  vim.wo[win].statuscolumn = ""
  vim.wo[win].winbar = "%#CharmTitle# files %#CharmFaint# " .. vim.fn.fnamemodify(state.cwd, ":t")
  vim.wo[win].winhighlight = "Normal:CharmFloat,EndOfBuffer:CharmFloat,WinSeparator:CharmBorderFocus"
  state.win = win
  state.buf = buf
  paint()
  local opts = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set("n", "<CR>", toggle_row, opts)
  vim.keymap.set("n", "o", toggle_row, opts)
  vim.keymap.set("n", "l", toggle_row, opts)
  vim.keymap.set("n", "h", function()
    local row = state.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
    if row and row.dir and row.open then
      state.open[row.path] = false
      state.rows = build(state.cwd, 0, state.open)
      paint()
    end
  end, opts)
  vim.keymap.set("n", "q", M.close, opts)
  vim.keymap.set("n", "<esc>", function()
    vim.cmd("wincmd p")
  end, opts)
  vim.keymap.set("n", "R", function()
    require("charm.git").refresh(true)
    state.rows = build(state.cwd, 0, state.open)
    paint()
  end, opts)
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = buf,
    callback = function()
      if not state.buf or not vim.api.nvim_buf_is_valid(state.buf) then
        return
      end
      pcall(vim.api.nvim_buf_del_extmark, state.buf, ns, 1)
      rail()
    end,
  })
end

require("charm.state").on("git", function()
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    paint()
  end
end)

function M.toggle()
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    M.close()
  else
    M.open()
  end
end

return M
