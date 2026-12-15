local M = {}

local registry = {
  { key = "f", desc = "find files", group = "find", run = function() require("charm.picker").files() end },
  { key = "/", desc = "live grep", group = "find", run = function() require("charm.picker").grep() end },
  { key = "e", desc = "explorer", group = "find", run = function() require("charm.explorer").toggle() end },
  { key = "b", desc = "buffers", group = "find", run = function() require("charm.picker").buffers() end },
  { key = "r", desc = "recent", group = "find", run = function() require("charm.picker").recent() end },
  { key = "s", desc = "symbols", group = "code", run = function() require("charm.lsp").symbols() end },
  { key = "a", desc = "code action", group = "code", run = function() vim.lsp.buf.code_action() end },
  { key = "n", desc = "rename", group = "code", run = function() vim.lsp.buf.rename() end },
  { key = "d", desc = "diagnostics", group = "code", run = function() require("charm.picker").diagnostics() end },
  { key = "=", desc = "format", group = "code", run = function() require("charm.edit").format() end },
  { key = "g", desc = "git status", group = "git", run = function() require("charm.picker").git_status() end },
  { key = "l", desc = "git log", group = "git", run = function() require("charm.picker").git_log() end },
  { key = "w", desc = "write", group = "file", run = function()
    vim.cmd.write()
    require("charm.notify").push("wrote " .. vim.fn.expand("%:t"), "okay")
  end },
  { key = "q", desc = "close", group = "file", run = function() require("charm.edit").close() end },
  { key = "y", desc = "yank path", group = "file", run = function() require("charm.edit").yank_path() end },
  { key = "k", desc = "crush", group = "meta", run = function() require("charm.crush").toggle() end },
  { key = "t", desc = "terminal", group = "meta", run = function() require("charm.terminal").toggle() end },
  { key = "u", desc = "undo", group = "meta", run = function() require("charm.edit").undo() end },
  { key = "h", desc = "help", group = "meta", run = function() require("charm.help").open() end },
  { key = "?", desc = "help", group = "meta", run = function() require("charm.help").open() end },
  { key = "p", desc = "palette", group = "meta", run = function() require("charm.theme").swatches() end },
  { key = "T", desc = "theme", group = "meta", run = function() require("charm.theme").toggle() end },
  { key = "z", desc = "zen", group = "meta", run = function() require("charm.chrome").zen() end },
  { key = "m", desc = "marks", group = "meta", run = function() require("charm.picker").marks() end },
  { key = "j", desc = "jumps", group = "meta", run = function() require("charm.picker").jumps() end },
  { key = "c", desc = "commands", group = "meta", run = function() require("charm.picker").commands() end },
}

function M.registry()
  return registry
end

function M.menu()
  local items = {}
  for _, action in ipairs(registry) do
    items[#items + 1] = {
      text = action.key .. "   " .. action.desc,
      key = action.key,
      run = action.run,
      group = action.group,
    }
  end
  require("charm.picker").open({
    title = "do",
    items = items,
    hints = {
      { "enter", "run" },
      { "esc", "close" },
    },
    on_close = function(res)
      if res and res.item and res.item.run then
        res.item.run()
      end
    end,
  })
end

function M.run(key)
  for _, action in ipairs(registry) do
    if action.key == key then
      action.run()
      return true
    end
  end
  return false
end

function M.setup()
  for _, action in ipairs(registry) do
    vim.keymap.set("n", "<leader>" .. action.key, action.run, { silent = true, desc = action.desc })
  end
  vim.keymap.set("n", "<leader>", M.menu, { silent = true, desc = "menu" })
  vim.keymap.set("n", "<leader><leader>", M.menu, { silent = true, desc = "menu" })
  vim.keymap.set("n", "<C-p>", M.menu, { silent = true, desc = "menu" })
  vim.keymap.set("n", "<Esc>", function()
    vim.cmd.nohlsearch()
    pcall(vim.lsp.buf.clear_references)
  end, { silent = true })
  vim.keymap.set("n", "]d", function()
    vim.diagnostic.jump({ count = 1, float = true })
  end, { silent = true })
  vim.keymap.set("n", "[d", function()
    vim.diagnostic.jump({ count = -1, float = true })
  end, { silent = true })
  vim.keymap.set("n", "]c", function()
    require("charm.git").jump(1)
  end, { silent = true })
  vim.keymap.set("n", "[c", function()
    require("charm.git").jump(-1)
  end, { silent = true })
  vim.keymap.set("n", "]b", "<cmd>bnext<CR>", { silent = true })
  vim.keymap.set("n", "[b", "<cmd>bprevious<CR>", { silent = true })
  vim.keymap.set("n", "<leader>D", function()
    vim.diagnostic.open_float({ border = "rounded" })
  end, { silent = true })

  vim.api.nvim_create_user_command("Charm", M.menu, {})
  vim.api.nvim_create_user_command("CharmFiles", function() require("charm.picker").files() end, {})
  vim.api.nvim_create_user_command("CharmGrep", function(o) require("charm.picker").grep(o.args) end, { nargs = "?" })
  vim.api.nvim_create_user_command("CharmTheme", function() require("charm.theme").toggle() end, {})
  vim.api.nvim_create_user_command("CharmPalette", function() require("charm.theme").swatches() end, {})
  vim.api.nvim_create_user_command("CharmHelp", function() require("charm.help").open() end, {})
  vim.api.nvim_create_user_command("CharmExplorer", function() require("charm.explorer").toggle() end, {})
end

return M
