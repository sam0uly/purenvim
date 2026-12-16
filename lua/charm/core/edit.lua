local state = require("charm.core.state")
local util = require("charm.core.util")

local M = {}

local lint_ns = vim.api.nvim_create_namespace("charm_lint")

local PRETTIER_EXT = {
  javascript = "js",
  typescript = "ts",
  typescriptreact = "tsx",
  javascriptreact = "jsx",
  vue = "vue",
  json = "json",
  jsonc = "jsonc",
  css = "css",
  html = "html",
  markdown = "md",
  yaml = "yaml",
}

local function formatter_cmd(ft, filename)
  if ft == "lua" then
    if util.executable("stylua") then
      if filename ~= "" then
        return { "stylua", "--stdin-filepath", filename, "-" }
      end
      return { "stylua", "-" }
    end
  elseif ft == "go" then
    if util.executable("gofumpt") then
      return { "gofumpt" }
    elseif util.executable("goimports") then
      return { "goimports" }
    end
  elseif PRETTIER_EXT[ft] then
    if util.executable("prettier") then
      local fp = filename ~= "" and filename or ("stdin." .. PRETTIER_EXT[ft])
      return { "prettier", "--stdin-filepath", fp }
    end
  elseif ft == "sh" or ft == "bash" then
    if util.executable("shfmt") then
      return { "shfmt" }
    end
  elseif ft == "nix" then
    if util.executable("nixfmt") then
      return { "nixfmt" }
    end
  elseif ft == "toml" then
    if util.executable("taplo") then
      return { "taplo", "fmt", "-" }
    end
  elseif ft == "rust" then
    if util.executable("rustfmt") then
      return { "rustfmt", "--emit", "stdout" }
    end
  elseif ft == "python" then
    if util.executable("ruff") then
      if filename ~= "" then
        return { "ruff", "format", "--stdin-filename", filename, "-" }
      end
      return { "ruff", "format", "-" }
    end
  elseif ft == "cmake" then
    if util.executable("cmake-format") then
      return { "cmake-format", "-" }
    end
  end
  return nil
end

local function apply_formatted_lines(buf, new_lines)
  local old_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  if #old_lines == #new_lines then
    local same = true
    for i = 1, #old_lines do
      if old_lines[i] ~= new_lines[i] then
        same = false
        break
      end
    end
    if same then
      return true
    end
  end

  local is_cur = buf == vim.api.nvim_get_current_buf()
  local view = is_cur and vim.fn.winsaveview() or nil

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, new_lines)

  if view then
    local max_line = math.max(1, #new_lines)
    view.lnum = math.min(view.lnum, max_line)
    local line_len = #(new_lines[view.lnum] or "")
    view.col = math.min(view.col, math.max(0, line_len - 1))
    pcall(vim.fn.winrestview, view)
  end
  return true
end

function M.format(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) or not vim.bo[buf].modifiable or vim.bo[buf].buftype ~= "" then
    return false
  end

  local ft = vim.bo[buf].filetype
  local filename = vim.api.nvim_buf_get_name(buf)
  local cmd = formatter_cmd(ft, filename)

  if cmd then
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local input = table.concat(lines, "\n") .. "\n"
    local cwd = filename ~= "" and vim.fn.fnamemodify(filename, ":h") or vim.fn.getcwd()
    local ok, obj = pcall(function()
      return vim.system(cmd, { stdin = input, text = true, cwd = cwd }):wait(5000)
    end)
    if ok and obj and obj.code == 0 and obj.stdout and obj.stdout ~= "" then
      local out = obj.stdout:gsub("\r\n", "\n"):gsub("\n$", "")
      local new_lines = vim.split(out, "\n", { plain = true })
      return apply_formatted_lines(buf, new_lines)
    end
    return false
  end

  local clients = vim.lsp.get_clients({ bufnr = buf })
  for _, client in ipairs(clients) do
    if client:supports_method("textDocument/formatting") then
      vim.lsp.buf.format({ bufnr = buf, async = false, timeout_ms = 3000 })
      return true
    end
  end
  return false
end

local function parse_golangci(buf, filename, stdout, cwd)
  local ok, decoded = pcall(vim.json.decode, stdout or "")
  if not ok or type(decoded) ~= "table" then
    return {}
  end
  local issues = decoded.Issues
  if type(issues) ~= "table" then
    return {}
  end
  local target_full = vim.fn.fnamemodify(filename, ":p")
  local diags = {}
  for _, issue in ipairs(issues) do
    local pos = issue.Pos or {}
    local ifile = pos.Filename or ""
    local matched = false
    if ifile ~= "" then
      local direct_full = vim.fn.fnamemodify(ifile, ":p")
      if direct_full == target_full then
        matched = true
      elseif not vim.startswith(ifile, "/") and cwd and cwd ~= "" then
        local rel_full = vim.fn.fnamemodify(cwd .. "/" .. ifile, ":p")
        if rel_full == target_full then
          matched = true
        end
      end
    end
    if matched then
      local sev_str = tostring(issue.Severity or "warning"):lower()
      local severity = vim.diagnostic.severity.WARN
      if sev_str == "error" then
        severity = vim.diagnostic.severity.ERROR
      elseif sev_str == "info" then
        severity = vim.diagnostic.severity.INFO
      end
      diags[#diags + 1] = {
        bufnr = buf,
        lnum = math.max(0, (pos.Line or 1) - 1),
        col = math.max(0, (pos.Column or 1) - 1),
        severity = severity,
        source = "golangci-lint",
        code = issue.FromLinter,
        message = (issue.Text or "") .. (issue.FromLinter and (" (" .. issue.FromLinter .. ")") or ""),
      }
    end
  end
  return diags
end

local function run_golangci(buf, filename)
  local dir = vim.fn.fnamemodify(filename, ":h")
  local cmd_v2 = { "golangci-lint", "run", "--output.json.path=stdout", "--show-stats=false", dir }
  local cmd_v1 = { "golangci-lint", "run", "--out-format", "json", dir }

  vim.system(cmd_v2, { text = true, cwd = dir }, function(res)
    local stdout = res.stdout or ""
    if res.code ~= 0 and stdout == "" and (res.stderr or ""):find("unknown flag", 1, true) then
      vim.system(cmd_v1, { text = true, cwd = dir }, function(res1)
        vim.schedule(function()
          if not vim.api.nvim_buf_is_valid(buf) then
            return
          end
          local diags = parse_golangci(buf, filename, res1.stdout, dir)
          vim.diagnostic.set(lint_ns, buf, diags)
        end)
      end)
      return
    end
    vim.schedule(function()
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      local diags = parse_golangci(buf, filename, stdout, dir)
      vim.diagnostic.set(lint_ns, buf, diags)
    end)
  end)
end

local function run_shellcheck(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local input = table.concat(lines, "\n") .. "\n"
  vim.system({ "shellcheck", "-f", "json", "-" }, { stdin = input, text = true }, function(res)
    vim.schedule(function()
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      local ok, decoded = pcall(vim.json.decode, res.stdout or "")
      if not ok or type(decoded) ~= "table" then
        vim.diagnostic.set(lint_ns, buf, {})
        return
      end
      local diags = {}
      for _, item in ipairs(decoded) do
        local level = tostring(item.level or "warning"):lower()
        local severity = vim.diagnostic.severity.WARN
        if level == "error" then
          severity = vim.diagnostic.severity.ERROR
        elseif level == "info" then
          severity = vim.diagnostic.severity.INFO
        elseif level == "style" then
          severity = vim.diagnostic.severity.HINT
        end
        diags[#diags + 1] = {
          bufnr = buf,
          lnum = math.max(0, (item.line or 1) - 1),
          end_lnum = item.endLine and math.max(0, item.endLine - 1) or nil,
          col = math.max(0, (item.column or 1) - 1),
          end_col = item.endColumn and math.max(0, item.endColumn - 1) or nil,
          severity = severity,
          source = "shellcheck",
          code = item.code and ("SC" .. tostring(item.code)) or nil,
          message = (item.message or "") .. (item.code and (" [SC" .. tostring(item.code) .. "]") or ""),
        }
      end
      vim.diagnostic.set(lint_ns, buf, diags)
    end)
  end)
end

function M.lint(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
    return false
  end
  local ft = vim.bo[buf].filetype
  local filename = vim.api.nvim_buf_get_name(buf)
  if ft == "go" and filename ~= "" and util.executable("golangci-lint") then
    run_golangci(buf, filename)
    return true
  elseif (ft == "sh" or ft == "bash") and util.executable("shellcheck") then
    run_shellcheck(buf)
    return true
  end
  return false
end

local function delete_buf_safe(buf, force)
  if vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = force == true })
  end
end

local function find_replacement_buf(exclude_buf)
  local alt = vim.fn.bufnr("#")
  if alt > 0 and alt ~= exclude_buf and vim.api.nvim_buf_is_valid(alt) and vim.bo[alt].buflisted then
    return alt
  end
  local listed = vim.fn.getbufinfo({ buflisted = 1 })
  for _, info in ipairs(listed) do
    if info.bufnr ~= exclude_buf and vim.api.nvim_buf_is_valid(info.bufnr) then
      return info.bufnr
    end
  end
  return nil
end

local function close_buf_preserve_layout(buf, force)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local replacement = find_replacement_buf(buf)
  local wins = vim.fn.win_findbuf(buf)
  if replacement then
    for _, w in ipairs(wins or {}) do
      if vim.api.nvim_win_is_valid(w) then
        pcall(vim.api.nvim_win_set_buf, w, replacement)
      end
    end
    delete_buf_safe(buf, force)
  else
    local cur_win = vim.api.nvim_get_current_win()
    require("charm.ui.dashboard").open()
    local dash_buf = vim.api.nvim_get_current_buf()
    for _, w in ipairs(wins or {}) do
      if vim.api.nvim_win_is_valid(w) and vim.api.nvim_win_get_buf(w) == buf and dash_buf ~= buf then
        pcall(vim.api.nvim_win_set_buf, w, dash_buf)
      end
    end
    if vim.api.nvim_win_is_valid(cur_win) then
      pcall(vim.api.nvim_set_current_win, cur_win)
    end
    if dash_buf ~= buf then
      delete_buf_safe(buf, force)
    end
  end
end

function M.close_buf(bufnr)
  local buf = bufnr or vim.api.nvim_get_current_buf()
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  if vim.bo[buf].modified then
    local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t")
    local msg = name ~= "" and ("Save changes to " .. name .. " before closing?")
      or "Save changes before closing?"
    require("charm.ui.modal").confirm({
      title = "unsaved",
      message = msg,
      buttons = {
        { key = "y", label = "Save", value = "save" },
        { key = "n", label = "Discard", value = "discard", danger = true },
        { key = "c", label = "Cancel", value = "cancel" },
      },
    }, function(choice)
      if not choice or choice == "cancel" then
        return
      end
      if choice == "save" then
        local ok, err = pcall(function()
          vim.api.nvim_buf_call(buf, function()
            vim.cmd.write()
          end)
        end)
        if not ok then
          require("charm.ui.notify").push("save failed: " .. tostring(err), "fail")
          return
        end
        close_buf_preserve_layout(buf, false)
      elseif choice == "discard" then
        close_buf_preserve_layout(buf, true)
      end
    end)
    return
  end

  close_buf_preserve_layout(buf, false)
end

function M.close()
  local layout = require("charm.core.layout")
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_win_get_buf(win)
  local ft = vim.bo[buf].filetype
  local bt = vim.bo[buf].buftype

  if
    ft == "charm_explorer"
    or ft == "charm_crush"
    or ft == "charm_crush_input"
    or ft == "charm_runner"
    or ft == "charm_dap"
    or bt == "terminal"
  then
    layout.close_win()
    return
  end
  if layout.is_float_win(win) then
    pcall(vim.api.nvim_win_close, win, true)
    return
  end
  if ft == "charm_dash" or ft == "charm_dashboard" then
    vim.cmd("quit")
    return
  end

  M.close_buf(buf)
end

function M.close_others()
  local cur = vim.api.nvim_get_current_buf()
  local listed = vim.fn.getbufinfo({ buflisted = 1 })
  local closed = 0
  local skipped = 0
  for _, info in ipairs(listed) do
    local b = info.bufnr
    if b ~= cur and vim.api.nvim_buf_is_valid(b) then
      if vim.bo[b].modified then
        skipped = skipped + 1
      else
        if pcall(vim.api.nvim_buf_delete, b, { force = false }) then
          closed = closed + 1
        end
      end
    end
  end
  if skipped > 0 then
    require("charm.ui.notify").push("closed " .. closed .. " buffers (" .. skipped .. " modified skipped)", "warn")
  elseif closed > 0 then
    require("charm.ui.notify").push("closed " .. closed .. " buffers", "okay")
  else
    require("charm.ui.notify").push("no other buffers to close", "info")
  end
end

function M.undo()
  local tree = vim.fn.undotree()
  local items = {}
  local function walk(nodes, depth)
    for _, node in ipairs(nodes or {}) do
      local when = node.time and os.date("%H:%M:%S", node.time) or ""
      items[#items + 1] = {
        text = string.rep("  ", depth) .. tostring(node.seq) .. "  " .. when,
        seq = node.seq,
      }
      if node.alt then
        walk(node.alt, depth + 1)
      end
    end
  end
  walk(tree.entries, 0)
  require("charm.ui.picker").open({
    title = "undo",
    items = items,
    hints = { { "enter", "restore" }, { "esc", "close" } },
    on_close = function(res)
      if res and res.item then
        vim.cmd("undo " .. res.item.seq)
      end
    end,
  })
end

function M.yank_path()
  local path = vim.fn.expand("%:.")
  if path == "" then
    return
  end
  vim.fn.setreg("+", path)
  require("charm.ui.notify").push(path, "okay")
end

function M.toggle_format()
  local enabled = state.toggle("edit.format_on_save")
  require("charm.ui.notify").push(enabled and "format on save" or "format off", "info")
  return enabled
end

-- Lightweight pure-Lua auto-pairs in Insert mode
local PAIRS = {
  ["("] = ")",
  ["["] = "]",
  ["{"] = "}",
  ['"'] = '"',
  ["'"] = "'",
  ["`"] = "`",
}

local CLOSERS = {
  [")"] = true,
  ["]"] = true,
  ["}"] = true,
}

local function autopairs_enabled()
  local bt = vim.bo.buftype
  if bt == "prompt" or bt == "terminal" then
    return false
  end
  local ft = vim.bo.filetype
  if ft == "charm_picker" or ft == "charm_input" then
    return false
  end
  return true
end

local function cursor_neighbors()
  local col = vim.fn.col(".")
  local line = vim.api.nvim_get_current_line()
  local prev = col > 1 and line:sub(col - 1, col - 1) or ""
  local next_ch = line:sub(col, col) or ""
  return prev, next_ch
end

local function setup_autopairs()
  for open, close in pairs(PAIRS) do
    local is_quote = open == close
    vim.keymap.set("i", open, function()
      if not autopairs_enabled() then
        return open
      end
      local prev, next_ch = cursor_neighbors()
      if prev == "\\" then
        return open
      end
      if is_quote then
        if next_ch == close then
          return "<Right>"
        end
        if open == "'" and prev:match("[%w_]") then
          return open
        end
        if prev:match("[%w_]") or next_ch:match("[%w_]") then
          return open
        end
        return open .. close .. "<Left>"
      end
      if next_ch == "" or next_ch:match("[%s%)%]%},;:]") then
        return open .. close .. "<Left>"
      end
      return open
    end, { expr = true, silent = true })
  end

  for closer, _ in pairs(CLOSERS) do
    vim.keymap.set("i", closer, function()
      if not autopairs_enabled() then
        return closer
      end
      local _, next_ch = cursor_neighbors()
      if next_ch == closer then
        return "<Right>"
      end
      return closer
    end, { expr = true, silent = true })
  end

  vim.keymap.set("i", "<BS>", function()
    if not autopairs_enabled() then
      return "<BS>"
    end
    local prev, next_ch = cursor_neighbors()
    if prev ~= "" and PAIRS[prev] == next_ch then
      return "<BS><Del>"
    end
    return "<BS>"
  end, { expr = true, silent = true })
end

function M.setup()
  local edit_group = vim.api.nvim_create_augroup("charm_edit", { clear = true })

  vim.api.nvim_create_autocmd("BufWritePre", {
    group = edit_group,
    callback = function(args)
      if state.get("edit.format_on_save") ~= false and vim.bo[args.buf].buftype == "" then
        pcall(M.format, args.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWritePost", {
    group = edit_group,
    callback = function(args)
      if vim.bo[args.buf].buftype == "" then
        pcall(M.lint, args.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd("TextYankPost", {
    group = edit_group,
    callback = function()
      pcall(vim.hl.on_yank, { higroup = "CharmSelect", timeout = 140 })
    end,
  })

  -- Line moving
  vim.keymap.set("n", "<A-j>", ":m .+1<CR>==", { silent = true })
  vim.keymap.set("n", "<A-k>", ":m .-2<CR>==", { silent = true })
  vim.keymap.set("v", "<A-j>", ":m '>+1<CR>gv=gv", { silent = true })
  vim.keymap.set("v", "<A-k>", ":m '<-2<CR>gv=gv", { silent = true })

  -- Visual indent re-select
  vim.keymap.set("v", "<", "<gv", { silent = true })
  vim.keymap.set("v", ">", ">gv", { silent = true })

  -- Centered search & scroll
  vim.keymap.set("n", "n", "nzzzv", { silent = true })
  vim.keymap.set("n", "N", "Nzzzv", { silent = true })
  vim.keymap.set("n", "<C-d>", "<C-d>zz", { silent = true })
  vim.keymap.set("n", "<C-u>", "<C-u>zz", { silent = true })

  setup_autopairs()
end

return M
