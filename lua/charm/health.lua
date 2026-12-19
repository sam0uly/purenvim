local util = require("charm.core.util")

local M = {}

local CORE_MODULES = {
  "core.options",
  "core.state",
  "core.util",
  "core.layout",
  "core.session",
  "core.keys",
  "core.edit",
  "theme.palette",
  "theme.themes",
  "theme.theme",
  "theme.icons",
  "theme.kitty",
  "ui.float",
  "ui.modal",
  "ui.input",
  "ui.picker",
  "ui.replace",
  "ui.chrome",
  "ui.notify",
  "ui.cmdline",
  "ui.whichkey",
  "ui.menu",
  "ui.settings",
  "ui.help",
  "ui.dashboard",
  "ui.explorer",
  "lang.lsp",
  "lang.treesitter",
  "lang.crayon",
  "lang.dap",
  "lang.runner",
  "tools.git",
  "tools.forge",
  "tools.gh_api",
  "tools.github",
  "tools.glow",
  "tools.terminal",
  "tools.crush",
  "tools.media",
  "tools.browser",
  "tools.presence",
}

local LSP_SERVERS = {
  "lua-language-server",
  "gopls",
  "typescript-language-server",
  "pyright-langserver",
  "rust-analyzer",
  "clangd",
  "bash-language-server",
  "vscode-json-language-server",
  "yaml-language-server",
}

local FORMATTERS = {
  "stylua",
  "gofmt",
  "goimports",
  "prettier",
  "prettierd",
  "black",
  "ruff",
  "rustfmt",
  "clang-format",
  "shfmt",
}

local DEBUG_ADAPTERS = {
  { bin = "dlv", lang = "Go" },
  { bin = "codelldb", lang = "Rust/C/C++" },
}

function M.check()
  vim.health.start("charm")

  -- Neovim version >= 0.11
  if vim.fn.has("nvim-0.11") == 1 then
    local v = vim.version()
    vim.health.ok(string.format("Neovim %d.%d.%d (>= 0.11)", v.major, v.minor, v.patch))
  else
    vim.health.error("Neovim >= 0.11 is required")
  end

  -- Chrome & theme
  local ok, err = pcall(function()
    require("charm.theme.theme").apply()
    local line = require("charm.ui.chrome").statusline()
    assert(type(line) == "string" and #line > 0, "empty statusline")
    local tab = require("charm.ui.chrome").tabline()
    assert(type(tab) == "string" and #tab > 0, "empty tabline")
  end)
  if ok then
    vim.health.ok("chrome renders")
  else
    vim.health.error("chrome: " .. tostring(err))
  end

  local hl = vim.api.nvim_get_hl(0, { name = "Normal" })
  if hl.bg then
    vim.health.ok("charmtone applied (" .. require("charm.theme.palette").current().label .. ")")
  else
    vim.health.error("Normal has no background")
  end

  -- Kitty graphics & Charmed Icons
  local kitty_ok, kitty = pcall(require, "charm.theme.kitty")
  if kitty_ok and type(kitty.supported) == "function" and kitty.supported() then
    vim.health.ok("kitty graphics protocol supported")
  else
    vim.health.info("kitty graphics protocol unavailable; falling back to Nerd Font icons")
  end

  local converters = {}
  if util.executable("rsvg-convert") then
    converters[#converters + 1] = "rsvg-convert"
  end
  if util.executable("magick") then
    converters[#converters + 1] = "magick"
  end
  if #converters > 0 then
    vim.health.ok("charmed-icons SVG→PNG converter: " .. table.concat(converters, ", "))
  else
    vim.health.info("neither rsvg-convert nor magick found; charmed-icons SVG→PNG rasterization unavailable (optional)")
  end

  local repo_candidates = {
    vim.fn.stdpath("data") .. "/charmed-icons/repo/icons",
    (vim.uv.os_homedir() or "") .. "/.local/share/nvim-charm/charmed-icons/repo/icons",
  }
  local repo_found = nil
  for _, dir in ipairs(repo_candidates) do
    if dir ~= "" and vim.fn.isdirectory(dir) == 1 then
      repo_found = dir
      break
    end
  end
  if repo_found then
    vim.health.ok("charmed-icons SVG repo available (" .. repo_found .. ")")
  else
    vim.health.info("charmed-icons SVG repo not found; using Nerd Font icons (optional)")
  end

  -- Crayon syntax & diff highlighter
  local crayon_ok, crayon = pcall(require, "charm.lang.crayon")
  if crayon_ok and type(crayon.available) == "function" and crayon.available() then
    vim.health.ok("crayon-nvim available (" .. (crayon.bin_path() or "PATH") .. ")")
  else
    vim.health.warn("crayon-nvim missing; build tools/crayon-nvim into ~/.local/share/nvim-charm/bin/crayon-nvim for Crayon syntax & diff highlighting")
  end

  -- CLI tools
  local tools = {
    { bin = "rg", req = "warn", msg = "rg missing; file search falls back to find, grep is limited" },
    { bin = "fd", req = "info", msg = "fd missing; file picker falls back to rg/find" },
    { bin = "git", req = "warn", msg = "git missing; branch, signs, and soft-forge stay quiet" },
    { bin = "twig", req = "info", msg = "twig missing; Twig git TUI falls back to Soft-Forge (optional)" },
    { bin = "crush", req = "info", msg = "crush missing; AI panel unavailable (optional)" },
    { bin = "glow", req = "info", msg = "glow missing; built-in Lua Glamour reader still works (optional)" },
    { bin = "lazygit", req = "info", msg = "lazygit missing; <leader>gG unavailable, Soft-Forge <leader>G still works (optional)" },
    { bin = "ffmpeg", req = "info", msg = "ffmpeg missing; media thumbnail/frame extraction unavailable (optional)" },
    { bin = "bun", req = "info", msg = "bun missing; built-in <leader>B Chromium web browser unavailable (optional)" },
  }
  for _, t in ipairs(tools) do
    if util.executable(t.bin) then
      vim.health.ok(t.bin .. " available")
    elseif t.req == "warn" then
      vim.health.warn(t.msg)
    else
      vim.health.info(t.msg)
    end
  end

  local browsers = {}
  for _, bin in ipairs({ "google-chrome", "google-chrome-stable", "brave", "chromium", "chromium-browser" }) do
    if util.executable(bin) then
      browsers[#browsers + 1] = bin
    end
  end
  if #browsers > 0 then
    vim.health.ok("chromium browser: " .. table.concat(browsers, ", "))
  else
    vim.health.info("no Chromium browser (google-chrome/brave/chromium) found; <leader>B web browser unavailable (optional)")
  end

  -- Language servers
  local found_lsp = {}
  for _, bin in ipairs(LSP_SERVERS) do
    if util.executable(bin) then
      found_lsp[#found_lsp + 1] = bin
    end
  end
  if #found_lsp > 0 then
    vim.health.ok("lsp: " .. table.concat(found_lsp, ", "))
  else
    vim.health.info("no language servers on PATH; editing still works")
  end

  -- Formatters
  local found_fmt = {}
  for _, bin in ipairs(FORMATTERS) do
    if util.executable(bin) then
      found_fmt[#found_fmt + 1] = bin
    end
  end
  if #found_fmt > 0 then
    vim.health.ok("formatters: " .. table.concat(found_fmt, ", "))
  else
    vim.health.info("no external formatters on PATH; LSP formatting still works")
  end

  -- Debug adapters (DAP)
  local found_dap = {}
  for _, adapter in ipairs(DEBUG_ADAPTERS) do
    if util.executable(adapter.bin) then
      found_dap[#found_dap + 1] = adapter.bin .. " (" .. adapter.lang .. ")"
    else
      vim.health.info(adapter.bin .. " missing; " .. adapter.lang .. " debugging via <leader>dc unavailable (optional)")
    end
  end
  if #found_dap > 0 then
    vim.health.ok("debug adapters: " .. table.concat(found_dap, ", "))
  end
end

function M.selfcheck()
  local missing = {}
  for _, name in ipairs(CORE_MODULES) do
    local ok, mod = pcall(require, "charm." .. name)
    if not ok or type(mod) ~= "table" then
      missing[#missing + 1] = name .. " (" .. tostring(mod) .. ")"
    end
  end
  assert(#missing == 0, "failed modules: " .. table.concat(missing, ", "))

  require("charm.theme.theme").apply()
  local line = require("charm.ui.chrome").statusline()
  assert(type(line) == "string" and #line > 0, "statusline")
  local tab = require("charm.ui.chrome").tabline()
  assert(type(tab) == "string" and #tab > 0, "tabline")
  local bar = require("charm.ui.chrome").winbar()
  assert(type(bar) == "string", "winbar")

  local sc = util.score("mn", "src/main.go")
  assert(sc and sc > 0, "score hit")
  assert(util.score("zzz", "src/main.go") == nil, "score miss")

  local hl = vim.api.nvim_get_hl(0, { name = "Normal" })
  assert(hl.bg, "normal bg")
  assert(vim.api.nvim_get_hl(0, { name = "CharmChip0" }).bg, "gradient")

  local ic = require("charm.theme.icons").for_path("init.lua")
  assert(ic.glyph and ic.group == "CharmIconlua", "lua icon")
  assert(require("charm.theme.icons").for_path("main.go").group == "CharmIcongo", "go icon")
  assert(require("charm.theme.icons").for_path("app.spec.ts").id == "test", "spec.ts")
  assert(require("charm.theme.icons").for_path("types.d.ts").id == "typescript-def", "d.ts")
  assert(#util.chars("█▄  █ █▀▀▀ █▀▀█ █   █ ▀█▀ █▄ ▄█") == 31, "chars")

  local store = require("charm.core.state")
  store.set("crush.status", "off")
  store.set("crush.busy", true)
  assert(store.get("crush.busy") == true, "state")
  store.set("crush.busy", false)

  local crush = require("charm.tools.crush")
  assert(type(crush.toggle) == "function", "crush.toggle")
  assert(type(crush.toggle_float) == "function", "crush.toggle_float")
  assert(type(crush.focus) == "function", "crush.focus")
  assert(type(crush.close) == "function", "crush.close")
  assert(type(crush.prompt) == "function", "crush.prompt")
  assert(type(crush.send_file) == "function", "crush.send_file")
  assert(type(crush.send_selection) == "function", "crush.send_selection")
  assert(type(crush.send_diagnostics) == "function", "crush.send_diagnostics")
  assert(type(crush.toggle_mode) == "function", "crush.toggle_mode")
  assert(type(crush.cycle_permission_mode) == "function", "crush.cycle_permission_mode")
  assert(type(crush.cancel) == "function", "crush.cancel")
  assert(type(crush.new_session) == "function", "crush.new_session")
  assert(type(crush.sessions) == "function", "crush.sessions")
  assert(type(crush.push_theme) == "function", "crush.push_theme")

  local session = require("charm.core.session")
  assert(type(session.session_path()) == "string", "session path")

  require("charm.ui.notify").push("selfcheck", "okay")
  print("charm ok")
end

return M
