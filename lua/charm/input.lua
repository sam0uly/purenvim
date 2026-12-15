local float = require("charm.float")
local util = require("charm.util")

local M = {}

function M.ask(opts, on_confirm)
  opts = opts or {}
  on_confirm = on_confirm or function() end
  if not util.has_ui() then
    on_confirm(opts.default)
    return
  end
  local done = false
  local win
  local function finish(value)
    if done then
      return
    end
    done = true
    vim.cmd("stopinsert")
    float.scrim_pop()
    float.close(win)
    vim.schedule(function()
      on_confirm(value)
    end)
  end

  float.scrim_push()
  local width = math.max(36, math.min(64, vim.o.columns - 8))
  local buf
  buf, win = float.open({
    title = (opts.prompt or opts.title or "input"):gsub("[:%s]+$", ""),
    lines = { opts.default or "" },
    width = width,
    height = 1,
    enter = true,
    modifiable = true,
    filetype = "charm_input",
    zindex = 70,
    hints = {
      { "enter", "confirm" },
      { "esc", "cancel" },
    },
  })
  vim.bo[buf].modifiable = true
  vim.cmd("startinsert!")
  vim.keymap.set("i", "<CR>", function()
    local text = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
    finish(text)
  end, { buffer = buf, nowait = true })
  vim.keymap.set({ "i", "n" }, "<Esc>", function()
    finish(nil)
  end, { buffer = buf, nowait = true })
  vim.keymap.set({ "i", "n" }, "<C-c>", function()
    finish(nil)
  end, { buffer = buf, nowait = true })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      if not done then
        done = true
        float.scrim_pop()
        vim.schedule(function()
          on_confirm(nil)
        end)
      end
    end,
  })
end

return M
