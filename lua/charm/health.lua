local util = require("charm.util")

local M = {}

function M.check()
  vim.health.start("charm")
  local ok, err = pcall(function()
    require("charm.theme").apply()
    local line = require("charm.chrome").statusline()
    assert(type(line) == "string" and #line > 0, "empty statusline")
    local tab = require("charm.chrome").tabline()
    assert(type(tab) == "string" and #tab > 0, "empty tabline")
  end)
  if ok then
    vim.health.ok("chrome renders")
  else
    vim.health.error("chrome: " .. tostring(err))
  end
  local hl = vim.api.nvim_get_hl(0, { name = "Normal" })
  if hl.bg then
    vim.health.ok("charmtone applied")
  else
    vim.health.error("Normal has no background")
  end
  if util.executable("rg") then
    vim.health.ok("rg available")
  else
    vim.health.warn("rg missing; file search falls back to find, grep is disabled")
  end
  if util.executable("git") then
    vim.health.ok("git available")
  else
    vim.health.warn("git missing; branch and signs stay quiet")
  end
  local servers = { "lua-language-server", "gopls", "typescript-language-server", "pyright-langserver", "rust-analyzer", "clangd" }
  local found = {}
  for _, bin in ipairs(servers) do
    if util.executable(bin) then
      found[#found + 1] = bin
    end
  end
  if #found > 0 then
    vim.health.ok("lsp: " .. table.concat(found, ", "))
  else
    vim.health.info("no language servers on PATH; editing still works")
  end
end

function M.selfcheck()
  require("charm.theme").apply()
  local line = require("charm.chrome").statusline()
  assert(type(line) == "string" and #line > 0, "statusline")
  local tab = require("charm.chrome").tabline()
  assert(type(tab) == "string" and #tab > 0, "tabline")
  local bar = require("charm.chrome").winbar()
  assert(type(bar) == "string", "winbar")
  local sc = util.score("mn", "src/main.go")
  assert(sc and sc > 0, "score hit")
  assert(util.score("zzz", "src/main.go") == nil, "score miss")
  local hl = vim.api.nvim_get_hl(0, { name = "Normal" })
  assert(hl.bg, "normal bg")
  assert(vim.api.nvim_get_hl(0, { name = "CharmChip0" }).bg, "gradient")
  local ic = require("charm.icons").for_path("init.lua")
  assert(ic.glyph and ic.group == "CharmIconlua", "lua icon")
  assert(require("charm.icons").for_path("main.go").group == "CharmIcongo", "go icon")
  assert(require("charm.icons").for_path("app.spec.ts").id == "test", "spec.ts")
  assert(require("charm.icons").for_path("types.d.ts").id == "typescript-def", "d.ts")
  assert(#util.chars("█▀▀▄ █   █ ▀█▀ █▄ ▄█") == 20, "chars")
  local store = require("charm.state")
  store.set("crush.status", "off")
  store.set("crush.busy", true)
  assert(store.get("crush.busy") == true, "state")
  store.set("crush.busy", false)
  assert(type(require("charm.crush").socket_path()) == "string", "socket")
  require("charm.notify").push("selfcheck", "okay")
  print("charm ok")
end

return M
