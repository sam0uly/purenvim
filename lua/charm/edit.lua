local M = {}

local format_on_save = true

function M.format()
  local clients = vim.lsp.get_clients({ bufnr = 0 })
  local can = false
  for _, client in ipairs(clients) do
    if client:supports_method("textDocument/formatting") then
      can = true
      break
    end
  end
  if can then
    vim.lsp.buf.format({ async = false })
    return true
  end
  return false
end

function M.close()
  local buf = vim.api.nvim_get_current_buf()
  local ft = vim.bo[buf].filetype
  if ft == "charm_explorer" then
    require("charm.explorer").close()
    return
  end
  if ft == "charm_dash" then
    vim.cmd("quit")
    return
  end
  local listed = vim.fn.getbufinfo({ buflisted = 1 })
  if #listed <= 1 then
    if vim.bo[buf].modified then
      vim.ui.input({ prompt = "save before close? (y/n) " }, function(answer)
        if answer == "y" then
          vim.cmd.write()
        end
        require("charm.dashboard").open()
      end)
      return
    end
    require("charm.dashboard").open()
    if vim.api.nvim_buf_is_valid(buf) and buf ~= vim.api.nvim_get_current_buf() then
      pcall(vim.api.nvim_buf_delete, buf, { force = false })
    end
    return
  end
  vim.cmd("bdelete")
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
  require("charm.picker").open({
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
  require("charm.notify").push(path, "okay")
end

function M.toggle_format()
  format_on_save = not format_on_save
  require("charm.notify").push(format_on_save and "format on save" or "format off", "info")
end

function M.setup()
  vim.api.nvim_create_autocmd("BufWritePre", {
    group = vim.api.nvim_create_augroup("charm_format", { clear = true }),
    callback = function()
      if format_on_save and vim.bo.buftype == "" then
        pcall(M.format)
      end
    end,
  })
  vim.keymap.set("n", "<A-j>", ":m .+1<CR>==", { silent = true })
  vim.keymap.set("n", "<A-k>", ":m .-2<CR>==", { silent = true })
  vim.keymap.set("v", "<A-j>", ":m '>+1<CR>gv=gv", { silent = true })
  vim.keymap.set("v", "<A-k>", ":m '<-2<CR>gv=gv", { silent = true })
end

return M
