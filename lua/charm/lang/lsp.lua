local float = require("charm.ui.float")
local state = require("charm.core.state")
local util = require("charm.core.util")

local M = {}

local configured_servers = {}

local function ensure_mason_path()
  local mason_bin = vim.fn.expand("~/.local/share/nvim/mason/bin")
  if vim.fn.isdirectory(mason_bin) == 1 then
    local path = vim.env.PATH or ""
    if not path:find(mason_bin, 1, true) then
      vim.env.PATH = path == "" and mason_bin or (path .. ":" .. mason_bin)
    end
  end
end

local TS_INLAY_HINTS = {
  includeInlayParameterNameHints = "all",
  includeInlayParameterNameHintsWhenArgumentMatchesName = false,
  includeInlayFunctionParameterTypeHints = true,
  includeInlayVariableTypeHints = true,
  includeInlayVariableTypeHintsWhenTypeMatchesName = false,
  includeInlayPropertyDeclarationTypeHints = true,
  includeInlayFunctionLikeReturnTypeHints = true,
  includeInlayEnumMemberValueHints = true,
}

local function build_servers()
  local list = {
    {
      name = "lua_ls",
      bin = "lua-language-server",
      filetypes = { "lua" },
      root_markers = { ".luarc.json", ".luarc.jsonc", ".stylua.toml", "stylua.toml", ".git" },
      settings = {
        Lua = {
          runtime = { version = "LuaJIT" },
          diagnostics = { globals = { "vim" } },
          workspace = {
            checkThirdParty = false,
            library = { vim.env.VIMRUNTIME },
          },
          telemetry = { enable = false },
          hint = {
            enable = true,
            setType = true,
            paramName = "Literal",
            paramType = true,
            semicolon = "Disable",
            arrayIndex = "Disable",
          },
          completion = { callSnippet = "Replace" },
        },
      },
    },
    {
      name = "gopls",
      bin = "gopls",
      filetypes = { "go", "gomod", "gowork", "gotmpl" },
      root_markers = { "go.work", "go.mod", ".git" },
      settings = {
        gopls = {
          gofumpt = true,
          staticcheck = true,
          usePlaceholders = true,
          completeUnimported = true,
          analyses = {
            appends = true,
            asmdecl = true,
            assign = true,
            atomic = true,
            atomicalign = true,
            bools = true,
            buildtag = true,
            cgocall = true,
            composites = true,
            copylocks = true,
            deepequalerrors = true,
            defers = true,
            directive = true,
            errorsas = true,
            fieldalignment = true,
            httpresponse = true,
            ifaceassert = true,
            infertypeargs = true,
            loopclosure = true,
            lostcancel = true,
            nilfunc = true,
            nilness = true,
            printf = true,
            shadow = true,
            shift = true,
            sigchanyzer = true,
            sortslice = true,
            stdmethods = true,
            stringintconv = true,
            structtag = true,
            testinggoroutine = true,
            tests = true,
            timeformat = true,
            unmarshal = true,
            unreachable = true,
            unsafeptr = true,
            unusedparams = true,
            unusedresult = true,
            unusedvariable = true,
            unusedwrite = true,
            useany = true,
          },
          hints = {
            assignVariableTypes = true,
            compositeLiteralFields = true,
            compositeLiteralTypes = true,
            constantValues = true,
            functionTypeParameters = true,
            parameterNames = true,
            rangeVariableTypes = true,
          },
        },
      },
    },
    {
      name = "vue_ls",
      bin = "vue-language-server",
      cmd = { "vue-language-server", "--stdio" },
      filetypes = { "vue" },
      root_markers = { "package.json", "vite.config.ts", "nuxt.config.ts", ".git" },
    },
    {
      name = "tailwindcss",
      bin = "tailwindcss-language-server",
      cmd = { "tailwindcss-language-server", "--stdio" },
      filetypes = {
        "html",
        "css",
        "scss",
        "javascript",
        "javascriptreact",
        "typescript",
        "typescriptreact",
        "vue",
        "svelte",
      },
      root_markers = {
        "tailwind.config.js",
        "tailwind.config.cjs",
        "tailwind.config.mjs",
        "tailwind.config.ts",
        "postcss.config.js",
        "package.json",
        ".git",
      },
    },
    {
      name = "rust_analyzer",
      bin = "rust-analyzer",
      cmd = { "rust-analyzer" },
      filetypes = { "rust" },
      root_markers = { "Cargo.toml", "rust-project.json", ".git" },
      settings = {
        ["rust-analyzer"] = {
          cargo = {
            allTargets = false,
            buildScripts = {
              enable = true,
              rebuildOnSave = false,
            },
          },
          checkOnSave = false,
          check = {
            workspace = false,
            allTargets = false,
          },
          cachePriming = {
            enable = false,
          },
          diagnostics = {
            enable = true,
          },
          procMacro = {
            enable = true,
          },
          files = {
            exclude = {
              ".direnv",
              ".git",
              ".jj",
              ".github",
              ".gitlab",
              "bin",
              "node_modules",
              "target",
              "venv",
              ".venv",
            },
            watcher = "client",
          },
        },
      },
    },
    {
      name = "pyright",
      bin = "pyright-langserver",
      cmd = { "pyright-langserver", "--stdio" },
      filetypes = { "python" },
      root_markers = { "pyproject.toml", "pyrightconfig.json", "setup.py", "setup.cfg", "requirements.txt", ".git" },
      settings = {
        python = {
          analysis = {
            autoSearchPaths = true,
            useLibraryCodeForTypes = true,
            diagnosticMode = "openFilesOnly",
          },
        },
      },
    },
    {
      name = "nixd",
      bin = "nixd",
      cmd = { "nixd" },
      filetypes = { "nix" },
      root_markers = { "flake.nix", "shell.nix", "default.nix", ".git" },
      settings = {
        nixd = {
          nixpkgs = {
            expr = "import <nixpkgs> { }",
          },
          formatting = {
            command = { "nixfmt" },
          },
        },
      },
    },
    {
      name = "bashls",
      bin = "bash-language-server",
      cmd = { "bash-language-server", "start" },
      filetypes = { "sh", "bash", "zsh" },
      root_markers = { ".git" },
    },
    {
      name = "jsonls",
      bin = "vscode-json-language-server",
      cmd = { "vscode-json-language-server", "--stdio" },
      filetypes = { "json", "jsonc" },
      root_markers = { ".git" },
    },
    {
      name = "yamlls",
      bin = "yaml-language-server",
      cmd = { "yaml-language-server", "--stdio" },
      filetypes = { "yaml", "yml" },
      root_markers = { ".git" },
    },
    {
      name = "taplo",
      bin = "taplo",
      cmd = { "taplo", "lsp", "stdio" },
      filetypes = { "toml" },
      root_markers = { ".taplo.toml", "taplo.toml", ".git" },
    },
    {
      name = "neocmake",
      bin = "neocmakelsp",
      cmd = { "neocmakelsp", "stdio" },
      filetypes = { "cmake" },
      root_markers = { "CMakeLists.txt", "CMakePresets.json", ".git" },
    },
    {
      name = "marksman",
      bin = "marksman",
      cmd = { "marksman", "server" },
      filetypes = { "markdown", "markdown.mdx" },
      root_markers = { ".marksman.toml", ".git" },
    },
    {
      name = "nushell",
      bin = "nu",
      cmd = { "nu", "--lsp" },
      filetypes = { "nu" },
      root_markers = { ".git" },
    },
  }

  -- Prefer vtsls over ts_ls, fallback to typescript-language-server
  if util.executable("vtsls") then
    list[#list + 1] = {
      name = "vtsls",
      bin = "vtsls",
      cmd = { "vtsls", "--stdio" },
      filetypes = { "javascript", "javascriptreact", "typescript", "typescriptreact" },
      root_markers = { "tsconfig.json", "jsconfig.json", "package.json", ".git" },
      settings = {
        typescript = {
          inlayHints = {
            parameterNames = { enabled = "literals" },
            parameterTypes = { enabled = true },
            variableTypes = { enabled = true },
            propertyDeclarationTypes = { enabled = true },
            functionLikeReturnTypes = { enabled = true },
            enumMemberValues = { enabled = true },
          },
        },
        javascript = {
          inlayHints = {
            parameterNames = { enabled = "literals" },
            parameterTypes = { enabled = true },
            variableTypes = { enabled = true },
            propertyDeclarationTypes = { enabled = true },
            functionLikeReturnTypes = { enabled = true },
            enumMemberValues = { enabled = true },
          },
        },
      },
    }
  elseif util.executable("typescript-language-server") then
    list[#list + 1] = {
      name = "ts_ls",
      bin = "typescript-language-server",
      cmd = { "typescript-language-server", "--stdio" },
      filetypes = { "javascript", "javascriptreact", "typescript", "typescriptreact" },
      root_markers = { "tsconfig.json", "jsconfig.json", "package.json", ".git" },
      settings = {
        typescript = { inlayHints = TS_INLAY_HINTS },
        javascript = { inlayHints = TS_INLAY_HINTS },
      },
    }
  end

  -- Prefer clice over clangd for C/C++
  if util.executable("clice") then
    list[#list + 1] = {
      name = "clice",
      bin = "clice",
      cmd = { "clice" },
      filetypes = { "c", "cpp", "objc", "objcpp", "cuda" },
      root_markers = { "compile_commands.json", "compile_flags.txt", "CMakeLists.txt", ".git" },
    }
  elseif util.executable("clangd") then
    list[#list + 1] = {
      name = "clangd",
      bin = "clangd",
      cmd = { "clangd" },
      filetypes = { "c", "cpp", "objc", "objcpp", "cuda" },
      root_markers = { "compile_commands.json", "compile_flags.txt", ".clangd", "CMakeLists.txt", ".git" },
    }
  end

  return list
end

local function open_location(item, how)
  if not item or not item.path or item.path == "" then
    return
  end
  require("charm.core.layout").open_file(item.path, how, {
    lnum = item.lnum,
    col = item.col,
  })
end

local function symbol_kind_name(kind)
  if type(kind) == "number" and vim.lsp.protocol.SymbolKind[kind] then
    return vim.lsp.protocol.SymbolKind[kind]
  end
  return ""
end

function M.symbols()
  vim.lsp.buf.document_symbol({
    on_list = function(list)
      local items = {}
      for _, item in ipairs(list.items or {}) do
        items[#items + 1] = {
          text = (item.text or "") .. "  :" .. (item.lnum or 1),
          path = item.filename,
          lnum = item.lnum,
          col = item.col,
        }
      end
      if #items == 0 then
        require("charm.ui.notify").push("no document symbols", "info")
        return
      end
      require("charm.ui.picker").open({
        title = "symbols",
        items = items,
        preview = true,
        on_close = function(res)
          if res and res.item then
            open_location(res.item, res.how)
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
          text = util.relpath(item.filename or "") .. ":" .. (item.lnum or 1) .. "  " .. vim.trim(item.text or ""),
          path = item.filename,
          lnum = item.lnum,
          col = item.col,
        }
      end
      if #items == 0 then
        require("charm.ui.notify").push("no references found", "info")
        return
      end
      require("charm.ui.picker").open({
        title = "references",
        items = items,
        preview = true,
        on_close = function(res)
          if res and res.item then
            open_location(res.item, res.how)
          end
        end,
      })
    end,
  })
end

function M.workspace_symbols(initial_query)
  local src_buf = vim.api.nvim_get_current_buf()
  local clients = vim.lsp.get_clients({ bufnr = src_buf, method = "workspace/symbol" })
  if #clients == 0 then
    clients = vim.lsp.get_clients({ method = "workspace/symbol" })
  end
  if #clients == 0 then
    require("charm.ui.notify").push("no LSP client supports workspace symbols", "warn")
    return
  end

  local timer
  local seq = 0

  local function query_symbols(picker, q)
    seq = seq + 1
    local my_seq = seq
    local collected = {}
    local pending = #clients

    local function finish_one()
      pending = pending - 1
      if pending > 0 or my_seq ~= seq or picker.closed then
        return
      end
      picker:set_items(collected)
    end

    for _, client in ipairs(clients) do
      local ok = client:request("workspace/symbol", { query = q or "" }, function(err, result)
        vim.schedule(function()
          if my_seq ~= seq or picker.closed then
            return
          end
          if not err and type(result) == "table" then
            for _, sym in ipairs(result) do
              local loc = sym.location
              local uri = loc and loc.uri
              if uri then
                local path = vim.uri_to_fname(uri)
                local range = loc.range
                local lnum = range and range.start and (range.start.line + 1) or 1
                local col = range and range.start and (range.start.character + 1) or 1
                local kind = symbol_kind_name(sym.kind)
                local tag = kind ~= "" and ("[" .. kind .. "] ") or ""
                local rel = util.relpath(path)
                collected[#collected + 1] = {
                  text = tag .. (sym.name or "") .. "  " .. rel .. ":" .. lnum,
                  path = path,
                  lnum = lnum,
                  col = col,
                }
              end
            end
          end
          finish_one()
        end)
      end, src_buf)
      if not ok then
        finish_one()
      end
    end
  end

  local picker = require("charm.ui.picker").open({
    title = "workspace symbols",
    items = {},
    loading = true,
    preview = true,
    on_query = function(p, q)
      if timer then
        pcall(vim.fn.timer_stop, timer)
        timer = nil
      end
      timer = vim.fn.timer_start(120, function()
        timer = nil
        if not p.closed then
          query_symbols(p, q)
        end
      end)
    end,
    on_close = function(res)
      if timer then
        pcall(vim.fn.timer_stop, timer)
        timer = nil
      end
      if res and res.item then
        open_location(res.item, res.how)
      end
    end,
  })

  if picker then
    query_symbols(picker, initial_query or "")
  end
end

function M.toggle_inlay_hints()
  local enabled = state.toggle("lsp.inlay_hints")
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      local clients = vim.lsp.get_clients({ bufnr = buf, method = "textDocument/inlayHint" })
      if #clients > 0 then
        pcall(vim.lsp.inlay_hint.enable, enabled, { bufnr = buf })
      end
    end
  end
  require("charm.ui.notify").push("inlay hints " .. (enabled and "on" or "off"), "info")
  return enabled
end

function M.toggle_diagnostics()
  local enabled = state.toggle("lsp.diagnostics")
  pcall(vim.diagnostic.enable, enabled)
  require("charm.ui.notify").push("diagnostics " .. (enabled and "on" or "off"), "info")
  return enabled
end

function M.info()
  local cur_buf = vim.api.nvim_get_current_buf()
  local all_clients = vim.lsp.get_clients()
  local buf_clients = vim.lsp.get_clients({ bufnr = cur_buf })
  local buf_set = {}
  for _, c in ipairs(buf_clients) do
    buf_set[c.id] = true
  end

  local lines = {}
  local hl_rows = {}

  local function add(text, group)
    lines[#lines + 1] = text
    if group then
      hl_rows[#lines] = group
    end
  end

  add("  Active LSP Clients (" .. #all_clients .. ")  •  Buffer #" .. cur_buf .. " (" .. #buf_clients .. " attached)", "CharmSecondary")
  add("  " .. string.rep("─", 66), "CharmSep")

  if #all_clients == 0 then
    add("")
    add("  No active LSP clients.", "CharmMuted")
  else
    local cap_checks = {
      { "completion", "textDocument/completion" },
      { "hover", "textDocument/hover" },
      { "definition", "textDocument/definition" },
      { "references", "textDocument/references" },
      { "rename", "textDocument/rename" },
      { "codeAction", "textDocument/codeAction" },
      { "formatting", "textDocument/formatting" },
      { "inlayHint", "textDocument/inlayHint" },
      { "symbols", "workspace/symbol" },
    }
    for _, client in ipairs(all_clients) do
      add("")
      local badge = buf_set[client.id] and "● " or "○ "
      add("  " .. badge .. client.name .. "  (id " .. client.id .. ")", buf_set[client.id] and "CharmSuccess" or "CharmPrimary")
      add("    root:       " .. (client.root_dir or "single-file"), "CharmDim")

      local bufs = {}
      for b, _ in pairs(client.attached_buffers or {}) do
        if vim.api.nvim_buf_is_valid(b) then
          local name = vim.api.nvim_buf_get_name(b)
          bufs[#bufs + 1] = "#" .. b .. (name ~= "" and (" " .. util.relpath(name)) or "")
        end
      end
      add("    buffers:    " .. (#bufs > 0 and table.concat(bufs, ", ") or "none"), "CharmDim")

      local caps = {}
      for _, pair in ipairs(cap_checks) do
        if client:supports_method(pair[2]) then
          caps[#caps + 1] = pair[1]
        end
      end
      add("    supports:   " .. (#caps > 0 and table.concat(caps, ", ") or "basic"), "CharmMuted")
    end
  end

  add("")
  add("  " .. string.rep("─", 66), "CharmSep")
  add(
    "  inlay hints: "
      .. (state.get("lsp.inlay_hints") and "on" or "off")
      .. "   diagnostics: "
      .. (state.get("lsp.diagnostics") ~= false and "on" or "off"),
    "CharmMuted"
  )
  add(
    "  auto-enabled (" .. #configured_servers .. "): " .. table.concat(configured_servers, ", "),
    "CharmFaint"
  )

  local width = math.min(76, math.max(54, vim.o.columns - 10))
  local height = math.min(26, math.max(8, #lines))
  local buf, win = float.open({
    title = "lsp info",
    lines = lines,
    width = width,
    height = height,
    scrim = true,
    wrap = true,
    filetype = "charm_lsp_info",
    hints = {
      { "q / esc", "close" },
    },
  })

  local ns = vim.api.nvim_create_namespace("charm_lsp_info")
  for row, group in pairs(hl_rows) do
    vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
      end_col = #(lines[row] or ""),
      hl_group = group,
    })
  end

  local function close()
    float.close(win)
  end
  vim.keymap.set("n", "q", close, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, nowait = true, silent = true })
end

local hover_win = nil
local hover_buf = nil

local function close_hover()
  if hover_win and vim.api.nvim_win_is_valid(hover_win) then
    pcall(vim.api.nvim_win_close, hover_win, true)
  end
  hover_win = nil
  hover_buf = nil
end

function M.hover()
  if hover_win and vim.api.nvim_win_is_valid(hover_win) then
    if vim.api.nvim_get_current_win() == hover_win then
      close_hover()
    else
      vim.api.nvim_set_current_win(hover_win)
    end
    return
  end

  local bufnr = vim.api.nvim_get_current_buf()
  local clients = vim.lsp.get_clients({ bufnr = bufnr, method = "textDocument/hover" })
  if #clients == 0 then
    require("charm.ui.notify").info("no hover info available")
    return
  end

  local enc = clients[1].offset_encoding or "utf-16"
  local params = vim.lsp.util.make_position_params(0, enc)
  local symbol = vim.fn.expand("<cword>")
  local src_win = vim.api.nvim_get_current_win()

  vim.lsp.buf_request_all(bufnr, "textDocument/hover", params, function(results)
    local md_lines = {}
    local client_name = clients[1].name or "lsp"
    for cid, res in pairs(results or {}) do
      if res and res.result and res.result.contents then
        local c = vim.lsp.get_client_by_id(cid)
        if c and c.name then
          client_name = c.name
        end
        local converted = vim.lsp.util.convert_input_to_markdown_lines(res.result.contents)
        if #md_lines > 0 and #converted > 0 then
          md_lines[#md_lines + 1] = "---"
        end
        for _, l in ipairs(converted) do
          l = l:gsub("&nbsp;", " "):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&"):gsub("\\([_%*`<>])", "%1")
          md_lines[#md_lines + 1] = l
        end
      end
    end

    -- Trim leading and trailing empty lines
    while #md_lines > 0 and vim.trim(md_lines[1]) == "" do
      table.remove(md_lines, 1)
    end
    while #md_lines > 0 and vim.trim(md_lines[#md_lines]) == "" do
      table.remove(md_lines)
    end

    if #md_lines == 0 then
      require("charm.ui.notify").info("no documentation for " .. (symbol ~= "" and symbol or "symbol"))
      return
    end

    -- Compact markdown: remove empty fence rows (preserving code block tracking),
    -- collapse consecutive blank lines, and strip blank padding around `---` rules.
    local compact = {}
    local code_rows = {}
    local code_lang = nil
    local in_code = false
    for _, raw_l in ipairs(md_lines) do
      local trimmed = vim.trim(raw_l)
      if trimmed:match("^```") then
        if not in_code then
          in_code = true
          local lang = trimmed:match("^```([%w_%-%+%.]+)")
          if lang and not code_lang then
            code_lang = lang
          end
        else
          in_code = false
        end
      elseif in_code then
        compact[#compact + 1] = raw_l
        code_rows[#compact] = true
      elseif trimmed == "---" or trimmed == "***" or trimmed == "___" then
        while #compact > 0 and vim.trim(compact[#compact]) == "" do
          table.remove(compact)
        end
        if #compact > 0 and compact[#compact] ~= "---" then
          compact[#compact + 1] = "---"
        end
      elseif trimmed == "" then
        if #compact > 0 and vim.trim(compact[#compact]) ~= "" and compact[#compact] ~= "---" then
          compact[#compact + 1] = ""
        end
      else
        compact[#compact + 1] = raw_l
      end
    end
    while #compact > 0 and (vim.trim(compact[#compact]) == "" or compact[#compact] == "---") do
      table.remove(compact)
    end

    if #compact == 0 then
      require("charm.ui.notify").info("no documentation for " .. (symbol ~= "" and symbol or "symbol"))
      return
    end

    vim.schedule(function()
      if not vim.api.nvim_win_is_valid(src_win) then
        return
      end
      close_hover()

      local max_w = math.min(76, math.max(36, vim.o.columns - 8))
      local longest = 28
      for _, l in ipairs(compact) do
        -- Measure visible width (without hidden markdown link URLs)
        local visible = l:gsub("%[([^%]]+)%]%([^%)]+%)", "%1"):gsub("`", "")
        longest = math.max(longest, util.display_width(visible) + 4)
      end
      local width = math.min(max_w, math.max(34, longest))

      -- Compute exact wrapped visual height so there are zero dead empty rows
      local inner_w = math.max(20, width - 2)
      local visual_content_h = 0
      for _, l in ipairs(compact) do
        local visible = l:gsub("%[([^%]]+)%]%([^%)]+%)", "%1"):gsub("`", "")
        local w = util.display_width(visible)
        visual_content_h = visual_content_h + math.max(1, math.ceil(w / inner_w))
      end

      -- Tight buffer layout: line 0 title + compact content + last line hints
      local lines = { "" }
      for _, l in ipairs(compact) do
        lines[#lines + 1] = " " .. l
      end
      lines[#lines + 1] = ""

      local max_h = math.min(20, math.max(6, vim.o.lines - 8))
      local total_h = math.min(max_h, math.max(3, visual_content_h + 2))
      local buf = vim.api.nvim_create_buf(false, true)
      vim.bo[buf].buftype = "nofile"
      vim.bo[buf].bufhidden = "wipe"
      vim.bo[buf].swapfile = false
      vim.bo[buf].filetype = "markdown"
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].modifiable = false

      local title = (symbol ~= "" and symbol or "Docs")
      local ok, win = pcall(vim.api.nvim_open_win, buf, false, {
        relative = "cursor",
        row = 1,
        col = 0,
        width = width,
        height = total_h,
        style = "minimal",
        border = "rounded",
        zindex = 58,
      })
      if not ok then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
        return
      end

      -- If popup would clip bottom edge, flip above cursor
      local pos = vim.api.nvim_win_get_position(win)
      if pos[1] + total_h + 2 >= vim.o.lines then
        pcall(vim.api.nvim_win_set_config, win, {
          relative = "cursor",
          row = -(total_h + 2),
          col = 0,
        })
      end

      hover_buf = buf
      hover_win = win
      vim.wo[win].winhighlight = float.winhl()
      vim.wo[win].wrap = true
      vim.wo[win].linebreak = true
      vim.wo[win].conceallevel = 2
      vim.wo[win].cursorline = false

      pcall(function()
        require("charm.tools.glow").render_buf(buf, { force = true })
      end)

      local hns = vim.api.nvim_create_namespace("charm_lsp_hover")
      -- Style compacted code signature lines with subtle code surface + Crayon syntax
      local code_entries = {}
      for i = 1, #compact do
        if code_rows[i] then
          pcall(vim.api.nvim_buf_set_extmark, buf, hns, i, 0, {
            line_hl_group = "CharmGlowCode",
            hl_eol = true,
            priority = 40,
          })
          code_entries[#code_entries + 1] = {
            l0 = i,
            col_offset = 1,
            code = compact[i],
            kind = "ctx",
          }
        end
      end
      if #code_entries > 0 then
        local ok_c, crayon = pcall(require, "charm.lang.crayon")
        if ok_c and type(crayon.apply_diff_highlights) == "function" then
          local fake_name = code_lang and ("hover." .. code_lang) or vim.api.nvim_buf_get_name(bufnr)
          crayon.apply_diff_highlights(buf, hns, fake_name, code_entries, { priority = 120 })
        end
      end

      float.render_line_chunks(buf, hns, 0, float.title(title, width, client_name))
      float.render_line_chunks(buf, hns, #lines - 1, float.hints({
        { "K", "focus" },
        { "y", "yank" },
        { "q", "close" },
      }, width))

      local kopts = { buffer = buf, nowait = true, silent = true }
      vim.keymap.set("n", "q", close_hover, kopts)
      vim.keymap.set("n", "<Esc>", close_hover, kopts)
      vim.keymap.set("n", "K", close_hover, kopts)
      vim.keymap.set("n", "y", function()
        vim.fn.setreg("+", table.concat(md_lines, "\n"))
        require("charm.ui.notify").ok("yanked docs")
      end, kopts)

      local group = vim.api.nvim_create_augroup("charm_lsp_hover_close", { clear = true })
      vim.api.nvim_create_autocmd({ "CursorMoved", "InsertEnter", "BufLeave" }, {
        group = group,
        buffer = bufnr,
        callback = function()
          if hover_win and vim.api.nvim_get_current_win() ~= hover_win then
            close_hover()
            pcall(vim.api.nvim_del_augroup_by_name, "charm_lsp_hover_close")
          end
        end,
      })
    end)
  end)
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

  if state.get("lsp.diagnostics") == false then
    pcall(vim.diagnostic.enable, false)
  end

  ensure_mason_path()

  configured_servers = {}
  local servers = build_servers()
  for _, spec in ipairs(servers) do
    if util.executable(spec.bin) then
      local cfg = {
        cmd = spec.cmd or { spec.bin },
        filetypes = spec.filetypes,
        root_markers = spec.root_markers,
        settings = spec.settings,
      }
      vim.lsp.config(spec.name, cfg)
      configured_servers[#configured_servers + 1] = spec.name
    end
  end
  if #configured_servers > 0 then
    vim.lsp.enable(configured_servers)
  end

  local lsp_group = vim.api.nvim_create_augroup("charm_lsp", { clear = true })

  vim.api.nvim_create_autocmd("LspAttach", {
    group = lsp_group,
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if not client then
        return
      end

      -- Crayon is the sole syntax highlighting engine; disable LSP semantic tokens
      -- while keeping all other LSP features (completion, hover, diagnostics, etc.) intact.
      client.server_capabilities.semanticTokensProvider = nil
      if vim.lsp.semantic_tokens and type(vim.lsp.semantic_tokens.stop) == "function" then
        pcall(vim.lsp.semantic_tokens.stop, args.buf, client.id)
      end

      if client:supports_method("textDocument/completion") then
        pcall(vim.lsp.completion.enable, true, client.id, args.buf, { autotrigger = true })
      end

      if client:supports_method("textDocument/inlayHint") then
        pcall(vim.lsp.inlay_hint.enable, state.get("lsp.inlay_hints") == true, { bufnr = args.buf })
      end

      if client:supports_method("textDocument/documentHighlight") then
        local hl_name = "charm_hl_" .. args.buf
        local hl_group = vim.api.nvim_create_augroup(hl_name, { clear = true })
        vim.api.nvim_create_autocmd({ "CursorHold", "CursorHoldI" }, {
          group = hl_group,
          buffer = args.buf,
          callback = function()
            pcall(vim.lsp.buf.document_highlight)
          end,
        })
        vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
          group = hl_group,
          buffer = args.buf,
          callback = function()
            pcall(vim.lsp.buf.clear_references)
          end,
        })
        vim.api.nvim_create_autocmd("BufWipeout", {
          group = hl_group,
          buffer = args.buf,
          once = true,
          callback = function()
            pcall(vim.api.nvim_del_augroup_by_name, hl_name)
          end,
        })
      end

      local opts = { buffer = args.buf, silent = true }
      vim.keymap.set("n", "gd", vim.lsp.buf.definition, opts)
      vim.keymap.set("n", "gD", vim.lsp.buf.declaration, opts)
      vim.keymap.set("n", "gt", vim.lsp.buf.type_definition, opts)
      vim.keymap.set("n", "gi", vim.lsp.buf.implementation, opts)
      vim.keymap.set("n", "gr", function()
        M.references()
      end, opts)
      vim.keymap.set("n", "K", function()
        M.hover()
      end, opts)
      vim.keymap.set("n", "gK", function()
        vim.lsp.buf.signature_help({ border = "rounded" })
      end, opts)
      vim.keymap.set("i", "<C-s>", function()
        vim.lsp.buf.signature_help({ border = "rounded" })
      end, opts)
      vim.keymap.set("i", "<C-space>", function()
        pcall(vim.lsp.completion.get)
      end, opts)
    end,
  })

  vim.api.nvim_create_autocmd("LspDetach", {
    group = lsp_group,
    callback = function(args)
      local remaining = vim.lsp.get_clients({ bufnr = args.buf, method = "textDocument/documentHighlight" })
      local has_other = false
      for _, c in ipairs(remaining) do
        if c.id ~= args.data.client_id then
          has_other = true
          break
        end
      end
      if not has_other then
        pcall(vim.api.nvim_del_augroup_by_name, "charm_hl_" .. args.buf)
      end
    end,
  })
end

return M
