local M = {}

local function boot(name)
  local ok, mod = pcall(require, "charm." .. name)
  if ok and type(mod) == "table" and type(mod.setup) == "function" then
    mod.setup()
  end
end

function M.setup()
  require("charm.core.options").setup()

  local state = require("charm.core.state")
  state.load_prefs()

  local wrap = state.get("ui.wrap")
  if wrap ~= nil then
    vim.o.wrap = wrap == true
  end
  local rnu = state.get("ui.relativenumber")
  if rnu ~= nil then
    vim.o.relativenumber = rnu == true
  end

  require("charm.core.layout").setup()

  local order = {
    "theme.theme",
    "lang.treesitter",
    "lang.crayon",
    "ui.chrome",
    "ui.notify",
    "ui.cmdline",
    "tools.git",
    "lang.lsp",
    "ui.picker",
    "tools.glow",
    "lang.runner",
    "lang.dap",
    "core.session",
    "core.keys",
    "ui.menu",
    "core.edit",
    "tools.terminal",
    "tools.crush",
    "tools.media",
    "tools.browser",
    "tools.presence",
    "ui.dashboard",
  }
  for _, name in ipairs(order) do
    boot(name)
  end
end

return M
