local util = require("charm.core.util")
local state = require("charm.core.state")
local palette = require("charm.theme.palette")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_help_drawer")
local drawer = {
  buf = nil,
  win = nil,
  prev_win = nil,
  prev_laststatus = nil,
}

local COLUMNS = {
  {
    { "spc ff", "find files" },
    { "spc /", "live grep" },
    { "spc fr", "recent files" },
    { "spc fp", "projects" },
    { "spc e", "file tree" },
    { "spc E", "reveal in tree" },
    { "spc bb", "buffers" },
    { "spc bd", "close buffer" },
  },
  {
    { "c-h/j/k/l", "switch window" },
    { "s-h / s-l", "prev / next buf" },
    { "spc - / |", "h / v split" },
    { "spc wm", "zoom window" },
    { "spc wd", "close window" },
    { "spc w=", "equalize splits" },
    { "spc qs", "restore session" },
    { "c-s", "save file" },
  },
  {
    { "gd / gr", "def / refs" },
    { "K / ca", "hover / action" },
    { "spc cr", "rename symbol" },
    { "spc cf", "format buffer" },
    { "]d / [d", "next / prev diag" },
    { "spc cx", "run file" },
    { "spc Tr", "run nearest test" },
    { "spc Tt", "run file tests" },
  },
  {
    { "spc G", "git" },
    { "spc gp", "preview hunk" },
    { "spc gS", "stage hunk" },
    { "spc k", "crush panel" },
    { "c-.", "focus crush" },
    { "spc M", "glow reader" },
    { "spc tt", "float terminal" },
    { "spc spc", "command palette" },
  },
}

local function apply_drawer_hl()
  local s = palette.current()
  local bg = s.light and "#EAE9F0" or "#1B1A20"
  vim.api.nvim_set_hl(0, "CharmHelpBg", { fg = s.fg_faint, bg = bg })
  vim.api.nvim_set_hl(0, "CharmHelpKey", { fg = s.fg_muted, bg = bg })
  vim.api.nvim_set_hl(0, "CharmHelpDesc", { fg = s.fg_faint, bg = bg })
end

local function is_open()
  return drawer.win ~= nil and vim.api.nvim_win_is_valid(drawer.win)
end

local function restore_status()
  if state.get("ui.zen") == true then
    vim.o.laststatus = 0
  else
    vim.o.laststatus = drawer.prev_laststatus or 3
  end
  drawer.prev_laststatus = nil
end

function M.close()
  local win = drawer.win
  local prev = drawer.prev_win
  drawer.win = nil
  drawer.prev_win = nil
  restore_status()
  if win and vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_win_close, win, true)
  end
  if prev and vim.api.nvim_win_is_valid(prev) then
    pcall(vim.api.nvim_set_current_win, prev)
  end
  pcall(vim.cmd.redrawstatus)
end

local function render(buf, total_width)
  apply_drawer_hl()
  local num_cols = total_width >= 116 and 4 or (total_width >= 86 and 3 or (total_width >= 58 and 2 or 1))
  local col_w = math.max(24, math.floor((total_width - 4) / num_cols))
  local key_w = 11

  local groups = {}
  if num_cols == 4 then
    groups = COLUMNS
  else
    for c = 1, num_cols do
      groups[c] = {}
    end
    local idx = 1
    for _, col in ipairs(COLUMNS) do
      for _, pair in ipairs(col) do
        local target = ((idx - 1) % num_cols) + 1
        groups[target][#groups[target] + 1] = pair
        idx = idx + 1
      end
    end
  end

  local max_rows = 0
  for _, g in ipairs(groups) do
    if #g > max_rows then
      max_rows = #g
    end
  end

  local lines = { "" }
  local highlights = {}

  for r = 1, max_rows do
    local row_parts = { "  " }
    local byte_col = 2
    for c = 1, num_cols do
      local pair = groups[c] and groups[c][r]
      if pair then
        local k = util.pad(pair[1], key_w)
        local desc_w = math.max(6, col_w - key_w - 2)
        local d = util.pad(pair[2], desc_w)
        local seg = k .. " " .. d .. " "
        highlights[#highlights + 1] = {
          row = r,
          col_start = byte_col,
          col_end = byte_col + #k,
          hl = "CharmHelpKey",
        }
        highlights[#highlights + 1] = {
          row = r,
          col_start = byte_col + #k + 1,
          col_end = byte_col + #k + 1 + #d,
          hl = "CharmHelpDesc",
        }
        row_parts[#row_parts + 1] = seg
        byte_col = byte_col + #seg
      else
        local blank = string.rep(" ", col_w)
        row_parts[#row_parts + 1] = blank
        byte_col = byte_col + #blank
      end
    end
    lines[#lines + 1] = table.concat(row_parts)
  end

  lines[#lines + 1] = ""

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, h in ipairs(highlights) do
    pcall(vim.api.nvim_buf_set_extmark, buf, ns, h.row, h.col_start, {
      end_col = h.col_end,
      hl_group = h.hl,
    })
  end

  return #lines
end

function M.open()
  if is_open() then
    M.close()
    return
  end

  drawer.prev_win = vim.api.nvim_get_current_win()
  drawer.prev_laststatus = vim.o.laststatus

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "charm_help"
  vim.bo[buf].buflisted = false

  local height = render(buf, vim.o.columns)
  height = math.min(height, math.max(6, math.floor(vim.o.lines * 0.4)))

  vim.cmd("botright " .. height .. "split")
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, buf)

  drawer.buf = buf
  drawer.win = win

  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].cursorline = false
  vim.wo[win].wrap = false
  vim.wo[win].list = false
  vim.wo[win].winfixheight = true
  vim.wo[win].winbar = ""
  vim.wo[win].winhighlight = "Normal:CharmHelpBg,EndOfBuffer:CharmHelpBg,StatusLine:CharmHelpBg,StatusLineNC:CharmHelpBg"

  -- With laststatus=0, Neovim draws ONE statusline on the split directly above this drawer
  -- and NO statusline at the bottom of the drawer, cleanly pushing the bottom bar up!
  vim.o.laststatus = 0

  -- Return focus to previous window so the pushed-up statusbar keeps showing the active file,
  -- while <leader>? / g? / <F1> / clicking ? Help toggles it right back closed.
  if drawer.prev_win and vim.api.nvim_win_is_valid(drawer.prev_win) then
    vim.api.nvim_set_current_win(drawer.prev_win)
  end

  local opts = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set("n", "q", M.close, opts)
  vim.keymap.set("n", "<Esc>", M.close, opts)
  vim.keymap.set("n", "?", M.close, opts)
  vim.keymap.set("n", "<PageDown>", "<C-f>", opts)
  vim.keymap.set("n", "<PageUp>", "<C-b>", opts)
  vim.keymap.set("n", "<ScrollWheelDown>", "3<C-e>", opts)
  vim.keymap.set("n", "<ScrollWheelUp>", "3<C-y>", opts)

  local group = vim.api.nvim_create_augroup("charm_help_drawer", { clear = true })
  vim.api.nvim_create_autocmd({ "WinClosed", "BufWipeout" }, {
    group = group,
    buffer = buf,
    once = true,
    callback = function()
      drawer.win = nil
      restore_status()
    end,
  })
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    buffer = buf,
    callback = function()
      if is_open() and vim.api.nvim_buf_is_valid(buf) then
        local h = render(buf, vim.o.columns)
        pcall(vim.api.nvim_win_set_height, drawer.win, math.min(h, math.max(6, math.floor(vim.o.lines * 0.4))))
      end
    end,
  })
end

M.toggle = M.open

return M
