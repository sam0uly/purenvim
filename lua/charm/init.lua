local M = {}

function M.setup()
  require("charm.options").setup()
  require("charm.theme").setup()
  require("charm.chrome").setup()
  require("charm.notify").setup()
  require("charm.git").setup()
  require("charm.lsp").setup()
  require("charm.picker").setup()
  require("charm.keys").setup()
  require("charm.edit").setup()
  require("charm.terminal").setup()
  require("charm.crush").setup()
  require("charm.dashboard").setup()
end

return M
