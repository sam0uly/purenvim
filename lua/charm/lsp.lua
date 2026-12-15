local util = require("charm.util")

local M = {}

local SERVERS = {
  {
    name = "lua_ls",
    bin = "lua-language-server",
    filetypes = { "lua" },
    root_markers = { ".luarc.json", ".luarc.jsonc", ".git" },
    settings = {
      Lua = {
        runtime = { version = "LuaJIT" },
        workspace = {
          checkThirdParty = false,
          library = { vim.env.VIMRUNTIME },
        },
        telemetry = { enable = false },
        hint = { enable = true },
      },
    },
  },
  { name = "gopls", bin = "gopls", filetypes = { "go", "gomod", "gowork" }, root_markers = { "go.mod", "go.work", ".git" } },
  { name = "ts_ls", bin = "typescript-language-server", filetypes = { "javascript", "javascriptreact", "typescript", "typescriptreact" }, root_markers = { "package.json", "tsconfig.json", ".git" }, cmd = { "typescript-language-server", "--stdio" } },
  { name = "pyright", bin = "pyright-langserver", filetypes = { "python" }, root_markers = { "pyproject.toml", "setup.py", "requirements.txt", ".git" }, cmd = { "pyright-langserver", "--stdio" } },
  { name = "rust_analyzer", bin = "rust-analyzer", filetypes = { "rust" }, root_markers = { "Cargo.toml", ".git" } },
  { name = "clangd", bin = "clangd", filetypes = { "c", "cpp", "objc", "objcpp" }, root_markers = { "compile_commands.json", ".git" } },
  { name = "bashls", bin = "bash-language-server", filetypes = { "sh", "bash", "zsh" }, root_markers = { ".git" }, cmd = { "bash-language-server", "start" } },
  { name = "jsonls", bin = "vscode-json-language-server", filetypes = { "json", "jsonc" }, root_markers = { ".git" }, cmd = { "vscode-json-language-server", "--stdio" } },
  { name = "yamlls", bin = "yaml-language-server", filetypes = { "yaml", "yml" }, root_markers = { ".git" }, cmd = { "yaml-language-server", "--stdio" } },
}

function M.symbols()
  vim.lsp.buf.document_symbol({
    on_list = function(list)
      local items = {}
      for _, item in ipairs(list.items or {}) do
        items[#items + 1] = {
          text = item.text,
          path = item.filename,
          lnum = item.lnum,
          col = item.col,
        }
      end
      require("charm.picker").open({
        title = "symbols",
        items = items,
        on_close = function(res)
          if res and res.item and res.item.path then
            vim.cmd("edit " .. vim.fn.fnameescape(res.item.path))
            vim.api.nvim_win_set_cursor(0, { res.item.lnum or 1, math.max((res.item.col or 1) - 1, 0) })
          end
        end,
      })
    end,
  })
end

function M.references()
  vim.lsp.buf.references(nil, {
    on_list = function(list)
      local items = {}
      for _, item in ipairs(list.items or {}) do
        items[#items + 1] = {
          text = util.relpath(item.filename or "") .. ":" .. (item.lnum or 1) .. "  " .. (item.text or ""),
          path = item.filename,
          lnum = item.lnum,
          col = item.col,
        }
      end
      require("charm.picker").open({
        title = "references",
        items = items,
        on_close = function(res)
          if res and res.item and res.item.path then
            vim.cmd("edit " .. vim.fn.fnameescape(res.item.path))
            vim.api.nvim_win_set_cursor(0, { res.item.lnum or 1, math.max((res.item.col or 1) - 1, 0) })
          end
        end,
      })
    end,
  })
end

function M.setup()
  vim.diagnostic.config({
    virtual_text = { prefix = "◆", spacing = 1, source = "if_many" },
    signs = {
      text = {
        [vim.diagnostic.severity.ERROR] = "◆",
        [vim.diagnostic.severity.WARN] = "◆",
        [vim.diagnostic.severity.INFO] = "◆",
        [vim.diagnostic.severity.HINT] = "·",
      },
    },
    underline = true,
    update_in_insert = false,
    severity_sort = true,
    float = { border = "rounded", header = "", source = true, scope = "line" },
  })

  local enabled = {}
  for _, spec in ipairs(SERVERS) do
    if util.executable(spec.bin) then
      local cfg = {
        cmd = spec.cmd or { spec.bin },
        filetypes = spec.filetypes,
        root_markers = spec.root_markers,
        settings = spec.settings,
      }
      vim.lsp.config(spec.name, cfg)
      enabled[#enabled + 1] = spec.name
    end
  end
  if #enabled > 0 then
    vim.lsp.enable(enabled)
  end

  vim.api.nvim_create_autocmd("LspAttach", {
    group = vim.api.nvim_create_augroup("charm_lsp", { clear = true }),
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if not client then
        return
      end
      if client:supports_method("textDocument/completion") then
        pcall(vim.lsp.completion.enable, true, client.id, args.buf, { autotrigger = true })
      end
      if client:supports_method("textDocument/documentHighlight") then
        local group = vim.api.nvim_create_augroup("charm_hl_" .. args.buf, { clear = true })
        vim.api.nvim_create_autocmd({ "CursorHold", "CursorHoldI" }, {
          group = group,
          buffer = args.buf,
          callback = function()
            pcall(vim.lsp.buf.document_highlight)
          end,
        })
        vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
          group = group,
          buffer = args.buf,
          callback = function()
            pcall(vim.lsp.buf.clear_references)
          end,
        })
      end
      local opts = { buffer = args.buf, silent = true }
      vim.keymap.set("n", "gd", vim.lsp.buf.definition, opts)
      vim.keymap.set("n", "gD", vim.lsp.buf.declaration, opts)
      vim.keymap.set("n", "gi", vim.lsp.buf.implementation, opts)
      vim.keymap.set("n", "gr", function()
        M.references()
      end, opts)
      vim.keymap.set("n", "K", function()
        vim.lsp.buf.hover({ border = "rounded" })
      end, opts)
      vim.keymap.set("i", "<C-s>", function()
        vim.lsp.buf.signature_help({ border = "rounded" })
      end, opts)
      vim.keymap.set({ "n", "i" }, "<C-space>", function()
        pcall(vim.lsp.completion.get)
      end, opts)
    end,
  })
end

return M
