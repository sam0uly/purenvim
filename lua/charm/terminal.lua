local M = {}

local buf
local win

local function valid()
  return win and vim.api.nvim_win_is_valid(win) and buf and vim.api.nvim_buf_is_valid(buf)
end

function M.toggle()
  if valid() then
    vim.api.nvim_win_close(win, true)
    win = nil
    return
  end
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    buf = vim.api.nvim_create_buf(false, true)
  end
  vim.cmd("botright 14split")
  win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, buf)
  if vim.bo[buf].buftype ~= "terminal" then
    vim.fn.termopen(vim.o.shell)
  end
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].winbar = "%#CharmTitle# term %#CharmSlash2#╱%#CharmSlash5#╱%#CharmSlash8#╱ %#CharmFaint#c-t hide"
  vim.wo[win].winhighlight = "WinSeparator:CharmBorderFocus,Normal:Normal"
  vim.cmd("startinsert")
end

function M.setup()
  vim.keymap.set("t", "<C-t>", function()
    M.toggle()
  end, { nowait = true, silent = true })
  vim.keymap.set("t", "<Esc>", [[<C-\><C-n>]], { nowait = true, silent = true })
end

return M
