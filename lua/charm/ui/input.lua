local float = require("charm.ui.float")
local util = require("charm.core.util")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_input")
local frame_ns = vim.api.nvim_create_namespace("charm_input_frame")

function M.ask(opts, on_confirm)
  opts = opts or {}
  on_confirm = on_confirm or function() end
  if not util.has_ui() then
    on_confirm(opts.default)
    return
  end

  local title = (opts.prompt or opts.title or "input"):gsub("[:%s]+$", "")
  local placeholder = opts.placeholder or "Type to enter..."
  local width = math.max(38, math.min(72, vim.o.columns - 6))
  local hints = opts.hints or {
    { "enter", "confirm" },
    { "esc", "cancel" },
  }

  local row, col, w, h = float.place(width, 5)

  local frame_buf, frame_win = float.open({
    lines = { "", "", "", "", "" },
    width = w,
    height = h,
    row = row,
    col = col,
    enter = false,
    focusable = false,
    modifiable = false,
    chrome = false,
    scrim = true,
    border = "rounded",
    filetype = "charm_input_frame",
    zindex = 70,
  })
  if not frame_buf or not frame_win then
    on_confirm(nil)
    return
  end

  local buf, win = float.open({
    lines = { opts.default or "" },
    width = w,
    height = 1,
    row = row + 1 + 2,
    col = col + 1,
    enter = true,
    focusable = true,
    modifiable = true,
    chrome = false,
    border = "none",
    filetype = "charm_input",
    zindex = 72,
  })
  if not buf or not win then
    float.close(frame_win)
    on_confirm(nil)
    return
  end

  vim.bo[buf].modifiable = true

  local done = false
  local resize_au

  local function finish(value)
    if done then
      return
    end
    done = true
    if resize_au then
      pcall(vim.api.nvim_del_autocmd, resize_au)
      resize_au = nil
    end
    if vim.fn.mode():match("^[iR]") then
      vim.cmd("stopinsert")
    end
    float.close(win)
    float.close(frame_win)
    vim.schedule(function()
      on_confirm(value)
    end)
  end

  local function render_frame()
    if done or not vim.api.nvim_buf_is_valid(frame_buf) or not vim.api.nvim_win_is_valid(frame_win) then
      return
    end
    local fw = vim.api.nvim_win_get_width(frame_win)
    vim.api.nvim_buf_clear_namespace(frame_buf, frame_ns, 0, -1)
    float.render_line_chunks(frame_buf, frame_ns, 0, float.title(title, fw), { priority = 100 })
    float.render_line_chunks(frame_buf, frame_ns, 4, float.hints(hints, fw), { priority = 100 })
  end

  local function render_input()
    if done or not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_win_is_valid(win) then
      return
    end
    local line = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)

    vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, {
      virt_text = {
        { " ", "CharmFloat" },
        { "> ", "CharmAccent" },
      },
      virt_text_pos = "inline",
      right_gravity = false,
      priority = 90,
    })

    if line == "" then
      vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, {
        virt_text = { { placeholder, "CharmFaint" } },
        virt_text_pos = "eol",
        priority = 80,
      })
    end
  end

  render_frame()
  render_input()
  vim.cmd("startinsert!")

  local function confirm()
    local text = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
    finish(text)
  end

  vim.keymap.set({ "i", "n" }, "<CR>", confirm, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set({ "i", "n" }, "<Esc>", function()
    finish(nil)
  end, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set({ "i", "n" }, "<C-c>", function()
    finish(nil)
  end, { buffer = buf, nowait = true, silent = true })
  for _, lhs in ipairs({ "<C-h>", "<C-j>", "<C-k>", "<C-l>" }) do
    vim.keymap.set({ "i", "n" }, lhs, "<Nop>", { buffer = buf, nowait = true, silent = true })
  end

  vim.api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    buffer = buf,
    callback = function()
      if done or not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      if vim.api.nvim_buf_line_count(buf) > 1 then
        local all = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
        local merged = table.concat(all, " ")
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { merged })
        pcall(vim.api.nvim_win_set_cursor, win, { 1, #merged })
      end
      render_input()
    end,
  })

  resize_au = vim.api.nvim_create_autocmd("VimResized", {
    callback = function()
      if done or not vim.api.nvim_win_is_valid(frame_win) or not vim.api.nvim_win_is_valid(win) then
        return
      end
      local nw = math.max(38, math.min(72, vim.o.columns - 6))
      local nr, nc, fw, fh = float.place(nw, 5)
      pcall(vim.api.nvim_win_set_config, frame_win, {
        relative = "editor",
        row = nr,
        col = nc,
        width = fw,
        height = fh,
      })
      pcall(vim.api.nvim_win_set_config, win, {
        relative = "editor",
        row = nr + 1 + 2,
        col = nc + 1,
        width = fw,
        height = 1,
      })
      render_frame()
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      finish(nil)
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(frame_win),
    once = true,
    callback = function()
      finish(nil)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      finish(nil)
    end,
  })
end

return M
