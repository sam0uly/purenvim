local util = require("charm.core.util")

local M = {}

local function sessions_dir()
  local dir = util.data_dir() .. "/sessions"
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end
  return dir
end

local function index_path()
  return sessions_dir() .. "/index.json"
end

local function normalize_cwd(cwd)
  cwd = cwd or vim.fn.getcwd()
  local real = vim.uv.fs_realpath(cwd)
  local norm = (real or cwd):gsub("/+$", "")
  return norm
end

function M.hash(cwd)
  return vim.fn.sha256(normalize_cwd(cwd)):sub(1, 16)
end

function M.session_path(cwd)
  return sessions_dir() .. "/" .. M.hash(cwd) .. ".vim"
end

local function read_index()
  local idx = util.read_json(index_path())
  if type(idx) ~= "table" then
    return {}
  end
  return idx
end

local function write_index(idx)
  util.write_json(index_path(), idx)
end

local function real_file_buffers()
  local count = 0
  for _, info in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
    local buf = info.bufnr
    if info.name ~= "" and vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == "" then
      local ft = vim.bo[buf].filetype
      if not ft:match("^charm_") then
        count = count + 1
      end
    end
  end
  return count
end

function M.has_session(cwd)
  if vim.fn.filereadable(M.session_path(cwd)) == 1 then
    return true
  end
  local ok_g, git = pcall(require, "charm.tools.git")
  local root = ok_g and git.root and git.root()
  if root and root ~= "" and vim.fn.filereadable(M.session_path(root)) == 1 then
    return true
  end
  return false
end

local function close_transient_sidebars()
  pcall(function()
    require("charm.ui.explorer").close()
  end)
  pcall(function()
    require("charm.tools.crush").close()
  end)
  pcall(function()
    require("charm.ui.help").close()
  end)
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win) then
      local buf = vim.api.nvim_win_get_buf(win)
      local ft = vim.bo[buf].filetype
      local bt = vim.bo[buf].buftype
      if ft:match("^charm_") or bt == "terminal" or bt == "nofile" then
        if #vim.api.nvim_list_wins() > 1 then
          pcall(vim.api.nvim_win_close, win, true)
        end
      end
    end
  end
end

function M.save(silent)
  local count = real_file_buffers()
  if count == 0 then
    if not silent then
      require("charm.ui.notify").push("no open files to save", "info")
    end
    return false
  end

  local prev_opts = vim.o.sessionoptions
  vim.o.sessionoptions = "buffers,curdir,folds,tabpages,winsize"

  if not silent then
    close_transient_sidebars()
  end

  local cwd = normalize_cwd()
  local key = M.hash(cwd)
  local path = sessions_dir() .. "/" .. key .. ".vim"
  local ok, err = pcall(function()
    vim.cmd("mksession! " .. vim.fn.fnameescape(path))
  end)
  vim.o.sessionoptions = prev_opts

  if not ok then
    if not silent then
      require("charm.ui.notify").push("session save failed: " .. tostring(err), "fail")
    end
    return false
  end
  local idx = read_index()
  idx[key] = {
    cwd = cwd,
    updated = os.time(),
    files = count,
  }
  write_index(idx)
  if not silent then
    require("charm.ui.notify").push("session saved", "okay")
  end
  return true
end

function M.restore(cwd)
  local target = normalize_cwd(cwd)
  local path = M.session_path(target)
  if vim.fn.filereadable(path) == 0 then
    local ok_g, git = pcall(require, "charm.tools.git")
    local root = ok_g and git.root and git.root()
    if root and root ~= "" and vim.fn.filereadable(M.session_path(root)) == 1 then
      target = normalize_cwd(root)
      path = M.session_path(target)
    end
  end

  if vim.fn.filereadable(path) == 0 then
    local entries = M.list()
    if #entries > 0 and not cwd then
      M.pick()
      return false
    end
    require("charm.ui.notify").push("no saved session for this directory", "warn")
    return false
  end

  close_transient_sidebars()
  if target ~= normalize_cwd() and vim.fn.isdirectory(target) == 1 then
    pcall(vim.cmd.cd, target)
  end

  -- Delete welcome dashboard buffer so it doesn't linger in restored buffers
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "charm_dash" then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end

  local ok, err = pcall(function()
    vim.cmd("silent! source " .. vim.fn.fnameescape(path))
  end)
  if not ok then
    require("charm.ui.notify").push("session restore failed: " .. tostring(err), "fail")
    return false
  end

  local layout = require("charm.core.layout")
  for _, win in ipairs(layout.editor_wins()) do
    layout.restore_editor_win_opts(win)
  end
  if require("charm.core.state").get("ui.zen") ~= true then
    vim.o.showtabline = 2
  end
  require("charm.ui.notify").push("session restored", "okay")
  return true
end

function M.list()
  local idx = read_index()
  local out = {}
  local dirty = false
  for key, entry in pairs(idx) do
    local path = sessions_dir() .. "/" .. key .. ".vim"
    if type(entry) == "table" and entry.cwd and vim.fn.filereadable(path) == 1 then
      out[#out + 1] = {
        key = key,
        cwd = entry.cwd,
        updated = tonumber(entry.updated) or 0,
        files = tonumber(entry.files) or 0,
        path = path,
      }
    else
      idx[key] = nil
      dirty = true
    end
  end
  if dirty then
    write_index(idx)
  end
  table.sort(out, function(a, b)
    return a.updated > b.updated
  end)
  return out
end

function M.pick()
  local entries = M.list()
  if #entries == 0 then
    require("charm.ui.notify").push("no saved sessions yet", "info")
    return
  end
  local cur = normalize_cwd()
  local items = {}
  for _, entry in ipairs(entries) do
    local name = vim.fn.fnamemodify(entry.cwd, ":t")
    local short = vim.fn.fnamemodify(entry.cwd, ":~")
    local ago = util.relative_time(entry.updated)
    local active = entry.cwd == cur and " (current)" or ""
    local sub = short .. (ago ~= "" and ("  ·  " .. ago) or "") .. active
    items[#items + 1] = {
      label = name ~= "" and name or short,
      text = name ~= "" and name or short,
      sub = sub,
      cwd = entry.cwd,
    }
  end
  local ran = false
  local function choose(item)
    if ran or not item or not item.cwd then
      return
    end
    ran = true
    M.restore(item.cwd)
  end
  require("charm.ui.picker").open({
    title = "Sessions",
    items = items,
    hints = {
      { "enter", "restore" },
      { "esc", "close" },
    },
    on_select = choose,
    on_close = function(res)
      if res and res.item then
        choose(res.item)
      end
    end,
  })
end

function M.setup()
  local group = vim.api.nvim_create_augroup("charm_session", { clear = true })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function()
      if real_file_buffers() > 0 then
        pcall(M.save, true)
      end
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      if real_file_buffers() > 0 then
        close_transient_sidebars()
        pcall(M.save, true)
      end
    end,
  })
end

return M
