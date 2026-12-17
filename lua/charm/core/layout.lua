local state = require("charm.core.state")

local M = {}

local PANEL_FT = {
  charm_explorer = true,
  charm_crush = true,
  charm_crush_input = true,
  charm_runner = true,
  charm_dap = true,
  charm_browser = true,
  charm_help = true,
  qf = true,
  help = true,
}

local MODAL_FT = {
  charm_picker = true,
  charm_help = true,
  charm_forge = true,
  charm_glow = true,
  charm_input = true,
  charm_modal = true,
  charm_menu = true,
  charm_float = true,
  charm_lsp_info = true,
  charm_lazygit = true,
}

local last_editor_win = nil
local zoomed = false
local saved_layout = nil

function M.is_float_win(win)
  win = win or vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  local cfg = vim.api.nvim_win_get_config(win)
  return cfg and cfg.relative and cfg.relative ~= ""
end

function M.is_panel_win(win)
  win = win or vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local ft = vim.bo[buf].filetype
  local bt = vim.bo[buf].buftype
  return PANEL_FT[ft] == true or bt == "terminal"
end

function M.is_modal_win(win)
  win = win or vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  if not M.is_float_win(win) then
    return false
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local ft = vim.bo[buf].filetype
  return MODAL_FT[ft] == true or vim.bo[buf].buftype == "nofile" or vim.bo[buf].buftype == "terminal"
end

function M.is_editor_win(win)
  win = win or vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  return not M.is_float_win(win) and not M.is_panel_win(win)
end

function M.restore_editor_win_opts(win)
  win = win or vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(win) or M.is_float_win(win) or M.is_panel_win(win) then
    return
  end
  local buf = vim.api.nvim_win_get_buf(win)
  if vim.bo[buf].filetype == "charm_dash" then
    return
  end
  if state.get("ui.zen") == true then
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].signcolumn = "no"
    vim.wo[win].winbar = ""
    return
  end
  vim.wo[win].number = true
  vim.wo[win].relativenumber = state.get("ui.relativenumber") ~= false
  vim.wo[win].signcolumn = "yes"
  vim.wo[win].cursorline = true
  vim.wo[win].list = true
  vim.wo[win].wrap = state.get("ui.wrap") == true
end

function M.editor_wins()
  local out = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if M.is_editor_win(win) then
      out[#out + 1] = win
    end
  end
  return out
end

function M.ensure_editor_win()
  local cur = vim.api.nvim_get_current_win()
  if M.is_editor_win(cur) then
    last_editor_win = cur
    return cur
  end
  if last_editor_win and M.is_editor_win(last_editor_win) then
    vim.api.nvim_set_current_win(last_editor_win)
    return last_editor_win
  end
  local wins = M.editor_wins()
  if #wins > 0 then
    last_editor_win = wins[1]
    vim.api.nvim_set_current_win(wins[1])
    return wins[1]
  end
  vim.cmd("botright vnew")
  local win = vim.api.nvim_get_current_win()
  last_editor_win = win
  M.restore_editor_win_opts(win)
  return win
end

function M.open_file(path, how, pos)
  if not path or path == "" then
    return
  end
  local win = M.ensure_editor_win()
  local full = vim.fn.fnamemodify(path, ":p")
  if how == "vsplit" then
    vim.cmd("vsplit " .. vim.fn.fnameescape(full))
  elseif how == "split" then
    vim.cmd("split " .. vim.fn.fnameescape(full))
  elseif how == "tab" then
    vim.cmd("tabedit " .. vim.fn.fnameescape(full))
  else
    vim.cmd("edit " .. vim.fn.fnameescape(full))
  end
  win = vim.api.nvim_get_current_win()
  last_editor_win = win
  M.restore_editor_win_opts(win)
  if pos and pos.lnum then
    local total = vim.api.nvim_buf_line_count(0)
    local lnum = math.max(1, math.min(tonumber(pos.lnum) or 1, total))
    local col = math.max(0, (tonumber(pos.col) or 1) - 1)
    pcall(vim.api.nvim_win_set_cursor, win, { lnum, col })
    pcall(vim.cmd, "normal! zz")
  end
end

function M.open_buf(bufnr, how)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  M.ensure_editor_win()
  if how == "vsplit" then
    vim.cmd("vsplit")
  elseif how == "split" then
    vim.cmd("split")
  elseif how == "tab" then
    vim.cmd("tabnew")
  end
  vim.api.nvim_set_current_buf(bufnr)
  local win = vim.api.nvim_get_current_win()
  last_editor_win = win
  M.restore_editor_win_opts(win)
end

function M.new_file()
  M.ensure_editor_win()
  vim.cmd("enew")
  M.restore_editor_win_opts(vim.api.nvim_get_current_win())
end

function M.cycle_buf(dir)
  M.ensure_editor_win()
  local listed = vim.fn.getbufinfo({ buflisted = 1 })
  if #listed <= 1 then
    return
  end
  local cur = vim.api.nvim_get_current_buf()
  local idx = 1
  for i, info in ipairs(listed) do
    if info.bufnr == cur then
      idx = i
      break
    end
  end
  local next_idx = ((idx - 1 + dir) % #listed) + 1
  vim.api.nvim_set_current_buf(listed[next_idx].bufnr)
  M.restore_editor_win_opts(vim.api.nvim_get_current_win())
end

function M.next_buf()
  M.cycle_buf(1)
end

function M.prev_buf()
  M.cycle_buf(-1)
end

function M.split_h()
  M.ensure_editor_win()
  vim.cmd("split")
  M.restore_editor_win_opts(vim.api.nvim_get_current_win())
end

function M.split_v()
  M.ensure_editor_win()
  vim.cmd("vsplit")
  M.restore_editor_win_opts(vim.api.nvim_get_current_win())
end

function M.equalize()
  zoomed = false
  saved_layout = nil
  vim.cmd("wincmd =")
  require("charm.ui.notify").push("equalized splits", "info")
end

function M.zoom()
  local cur = vim.api.nvim_get_current_win()
  if M.is_float_win(cur) then
    return
  end
  if zoomed and saved_layout then
    pcall(vim.cmd, saved_layout)
    zoomed = false
    saved_layout = nil
    require("charm.ui.notify").push("restored layout", "info")
    return
  end
  if #M.editor_wins() <= 1 and #vim.api.nvim_tabpage_list_wins(0) <= 1 then
    return
  end
  saved_layout = vim.fn.winrestcmd()
  vim.cmd("wincmd _")
  vim.cmd("wincmd |")
  zoomed = true
  require("charm.ui.notify").push("zoomed window", "info")
end

function M.nav(dir)
  local cur = vim.api.nvim_get_current_win()
  if M.is_modal_win(cur) then
    return
  end
  if vim.fn.mode():sub(1, 1) == "t" then
    if M.is_float_win(cur) then
      return
    end
    vim.cmd("stopinsert")
  elseif vim.fn.mode():sub(1, 1) == "i" then
    vim.cmd("stopinsert")
  end
  vim.cmd("wincmd " .. dir)
end

function M.move(dir)
  local cur = vim.api.nvim_get_current_win()
  if M.is_float_win(cur) then
    return
  end
  pcall(vim.cmd, "wincmd " .. dir:upper())
end

function M.swap(delta)
  local wins = M.editor_wins()
  if #wins < 2 then
    return
  end
  local cur = vim.api.nvim_get_current_win()
  local idx = 1
  for i, w in ipairs(wins) do
    if w == cur then
      idx = i
      break
    end
  end
  local other = wins[((idx - 1 + (delta or 1)) % #wins) + 1]
  if other == cur then
    return
  end
  local b1 = vim.api.nvim_win_get_buf(cur)
  local b2 = vim.api.nvim_win_get_buf(other)
  local c1 = vim.api.nvim_win_get_cursor(cur)
  local c2 = vim.api.nvim_win_get_cursor(other)
  vim.api.nvim_win_set_buf(cur, b2)
  vim.api.nvim_win_set_buf(other, b1)
  pcall(vim.api.nvim_win_set_cursor, cur, c2)
  pcall(vim.api.nvim_win_set_cursor, other, c1)
  vim.api.nvim_set_current_win(other)
end

function M.rotate()
  local cur = vim.api.nvim_get_current_win()
  if M.is_float_win(cur) then
    return
  end
  pcall(vim.cmd, "wincmd r")
end

function M.resize(dir, amount)
  local cur = vim.api.nvim_get_current_win()
  if M.is_float_win(cur) then
    return
  end
  amount = amount or 4
  if dir == "up" or dir == "+" then
    pcall(vim.cmd, "resize +" .. amount)
  elseif dir == "down" or dir == "-" then
    pcall(vim.cmd, "resize -" .. amount)
  elseif dir == "right" or dir == ">" then
    pcall(vim.cmd, "vertical resize +" .. amount)
  elseif dir == "left" or dir == "<" then
    pcall(vim.cmd, "vertical resize -" .. amount)
  end
end

function M.close_others()
  local cur = M.ensure_editor_win()
  for _, w in ipairs(M.editor_wins()) do
    if w ~= cur and vim.api.nvim_win_is_valid(w) then
      pcall(vim.api.nvim_win_close, w, false)
    end
  end
end

function M.break_to_tab()
  local cur = vim.api.nvim_get_current_win()
  if M.is_float_win(cur) or M.is_panel_win(cur) then
    return
  end
  pcall(vim.cmd, "wincmd T")
end

function M.pick_win()
  local wins = {}
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not M.is_float_win(w) then
      wins[#wins + 1] = w
    end
  end
  if #wins <= 1 then
    return
  end
  local labels = "ASDFGHJKLQWERTYUIOP"
  local overlays = {}
  local map = {}
  for i, w in ipairs(wins) do
    local ch = labels:sub(i, i)
    if ch == "" then
      break
    end
    map[ch:lower()] = w
    local ww = vim.api.nvim_win_get_width(w)
    local wh = vim.api.nvim_win_get_height(w)
    local b = vim.api.nvim_create_buf(false, true)
    vim.bo[b].buftype = "nofile"
    vim.bo[b].bufhidden = "wipe"
    vim.api.nvim_buf_set_lines(b, 0, -1, false, { "  " .. ch .. "  " })
    local ok, ow = pcall(vim.api.nvim_open_win, b, false, {
      relative = "win",
      win = w,
      row = math.max(0, math.floor(wh / 2) - 1),
      col = math.max(0, math.floor((ww - 5) / 2)),
      width = 5,
      height = 1,
      style = "minimal",
      border = "rounded",
      focusable = false,
      zindex = 90,
      noautocmd = true,
    })
    if ok then
      vim.wo[ow].winhighlight = "Normal:CharmSelect,FloatBorder:FloatBorder"
      overlays[#overlays + 1] = ow
    end
  end
  pcall(vim.cmd.redraw)
  local ok_ch, key = pcall(vim.fn.getcharstr)
  for _, ow in ipairs(overlays) do
    if vim.api.nvim_win_is_valid(ow) then
      pcall(vim.api.nvim_win_close, ow, true)
    end
  end
  if ok_ch and key then
    local target = map[key:lower()]
    if target and vim.api.nvim_win_is_valid(target) then
      vim.api.nvim_set_current_win(target)
    end
  end
end

function M.close_win()
  local cur = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_win_get_buf(cur)
  local ft = vim.bo[buf].filetype
  if ft == "charm_explorer" then
    require("charm.ui.explorer").close()
    return
  elseif ft == "charm_crush" or ft == "charm_crush_input" then
    require("charm.tools.crush").close()
    return
  elseif ft == "charm_runner" then
    require("charm.lang.runner").toggle_output()
    return
  elseif vim.bo[buf].buftype == "terminal" then
    if M.is_float_win(cur) then
      pcall(vim.api.nvim_win_close, cur, true)
    else
      pcall(vim.api.nvim_win_hide, cur)
    end
    return
  end
  if #M.editor_wins() > 1 then
    pcall(vim.api.nvim_win_close, cur, false)
  else
    require("charm.core.edit").close()
  end
end

function M.setup()
  local group = vim.api.nvim_create_augroup("charm_layout", { clear = true })

  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if M.is_editor_win(win) then
        last_editor_win = win
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if M.is_editor_win(win) then
        M.restore_editor_win_opts(win)
      end
    end,
  })

  -- Prevent getting stranded with only sidebars when quitting the last code window.
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function()
      vim.schedule(function()
        if #vim.api.nvim_list_tabpages() > 1 then
          return
        end
        local wins = vim.api.nvim_tabpage_list_wins(0)
        if #wins == 0 then
          return
        end
        local has_editor = false
        local has_panel = false
        for _, w in ipairs(wins) do
          if not M.is_float_win(w) then
            if M.is_panel_win(w) then
              has_panel = true
            else
              has_editor = true
            end
          end
        end
        if has_panel and not has_editor then
          pcall(vim.cmd, "qa")
        end
      end)
    end,
  })
end

return M
