local util = require("charm.util")

local M = {}

local scrim_win
local scrim_count = 0

function M.winhl()
  return table.concat({
    "Normal:CharmFloat",
    "NormalFloat:CharmFloat",
    "FloatBorder:FloatBorder",
    "FloatTitle:CharmTitle",
    "FloatFooter:CharmFooter",
    "CursorLine:CursorLine",
    "EndOfBuffer:CharmFloat",
  }, ",")
end

function M.title(text, width)
  local chunks = { { " " .. text .. " ", "CharmTitle" } }
  local used = util.display_width(text) + 4
  local room = math.max(3, (width or 48) - used)
  local n = math.min(10, room)
  for i = 0, n - 1 do
    local idx = math.floor(i * 11 / math.max(n - 1, 1))
    chunks[#chunks + 1] = { "╱", "CharmSlash" .. idx }
  end
  return chunks
end

function M.hints(pairs)
  local chunks = {}
  for i, pair in ipairs(pairs) do
    if i > 1 then
      chunks[#chunks + 1] = { " • ", "CharmSep" }
    end
    chunks[#chunks + 1] = { pair[1], "CharmHintKey" }
    chunks[#chunks + 1] = { " " .. pair[2], "CharmHintDesc" }
  end
  return chunks
end

function M.place(width, height)
  width = math.max(20, math.min(width, vim.o.columns - 4))
  height = math.max(1, math.min(height, vim.o.lines - 4))
  local row = math.max(1, math.floor((vim.o.lines - height) / 2) - 1)
  local col = math.max(1, math.floor((vim.o.columns - width) / 2))
  return row, col, width, height
end

function M.scrim_push()
  if not util.has_ui() then
    return
  end
  scrim_count = scrim_count + 1
  if scrim_win and vim.api.nvim_win_is_valid(scrim_win) then
    return
  end
  local buf = vim.api.nvim_create_buf(false, true)
  local ok, win = pcall(vim.api.nvim_open_win, buf, false, {
    relative = "editor",
    row = 0,
    col = 0,
    width = math.max(1, vim.o.columns),
    height = math.max(1, vim.o.lines),
    style = "minimal",
    focusable = false,
    zindex = 30,
    border = "none",
    noautocmd = true,
  })
  if not ok then
    return
  end
  scrim_win = win
  vim.wo[win].winhighlight = "Normal:CharmScrim"
  vim.wo[win].winblend = 24
end

function M.scrim_pop()
  scrim_count = math.max(0, scrim_count - 1)
  if scrim_count > 0 then
    return
  end
  if scrim_win and vim.api.nvim_win_is_valid(scrim_win) then
    pcall(vim.api.nvim_win_close, scrim_win, true)
  end
  scrim_win = nil
end

function M.open(opts)
  opts = opts or {}
  local lines = opts.lines or { "" }
  local width = opts.width or 56
  local height = opts.height or math.max(1, math.min(#lines, 18))
  local row, col, w, h = M.place(width, height)
  if opts.row then
    row = opts.row
  end
  if opts.col then
    col = opts.col
  end
  local buf = opts.buf or vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = opts.filetype or "charm_float"
  if opts.lines then
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = opts.modifiable == true
  end
  local enter = opts.enter ~= false
  local config = {
    relative = opts.relative or "editor",
    row = row,
    col = col,
    width = w,
    height = h,
    style = "minimal",
    border = opts.border or "rounded",
    zindex = opts.zindex or 50,
    focusable = opts.focusable ~= false,
    title = opts.title and M.title(opts.title, w) or nil,
    title_pos = "left",
    footer = opts.hints and M.hints(opts.hints) or opts.footer,
    footer_pos = "left",
  }
  local win = vim.api.nvim_open_win(buf, enter, config)
  vim.wo[win].winhighlight = opts.winhighlight or M.winhl()
  vim.wo[win].wrap = opts.wrap == true
  vim.wo[win].cursorline = false
  vim.wo[win].sidescrolloff = 0
  return buf, win
end

function M.close(win)
  if win and vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_win_close, win, true)
  end
end

return M
