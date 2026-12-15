local util = require("charm.util")

local M = {}

local cache = {
  root = nil,
  branch = "",
  added = 0,
  deleted = 0,
  files = {},
  at = 0,
  pending = false,
}
local hunks = {}
local ns = vim.api.nvim_create_namespace("charm_git")

local function git(args, cwd, cb)
  if not util.executable("git") then
    cb(nil)
    return
  end
  vim.system({ "git", unpack(args) }, { cwd = cwd or cache.root or vim.fn.getcwd(), text = true }, function(obj)
    vim.schedule(function()
      if obj.code == 0 then
        cb(obj.stdout or "")
      else
        cb(nil)
      end
    end)
  end)
end

function M.root()
  return cache.root
end

function M.branch()
  return cache.branch or ""
end

function M.delta()
  return cache.added or 0, cache.deleted or 0
end

function M.status_of(path)
  if not path or path == "" then
    return nil
  end
  return cache.files[path] or cache.files[vim.fn.fnamemodify(path, ":.")]
end

function M.files()
  return cache.files
end

local function publish()
  require("charm.state").set("git", {
    branch = cache.branch or "",
    added = cache.added or 0,
    deleted = cache.deleted or 0,
    files = cache.files or {},
  })
end

local function apply_status(text)
  cache.files = {}
  if not text then
    return
  end
  for line in text:gmatch("[^\n]+") do
    local st = line:sub(1, 2)
    local path = line:sub(4)
    path = path:gsub("^%./", "")
    local arrow = path:find(" -> ")
    if arrow then
      path = path:sub(arrow + 4)
    end
    cache.files[path] = st
  end
end

local function apply_numstat(text)
  cache.added, cache.deleted = 0, 0
  if not text then
    return
  end
  for line in text:gmatch("[^\n]+") do
    local a, d = line:match("^(%d+)%s+(%d+)")
    if not a then
      a, d = line:match("^(%-)%s+(%-)")
    end
    cache.added = cache.added + tonumber(a or 0)
    cache.deleted = cache.deleted + tonumber(d or 0)
  end
end

function M.refresh(force)
  local now = vim.uv.hrtime()
  if not force and cache.pending then
    return
  end
  if not force and (now - cache.at) < 1.2e9 then
    return
  end
  cache.pending = true
  cache.at = now
  local cwd = vim.fn.getcwd()
  git({ "rev-parse", "--show-toplevel" }, cwd, function(root)
    cache.pending = false
    if not root then
      cache.root = nil
      cache.branch = ""
      cache.added, cache.deleted = 0, 0
      cache.files = {}
      publish()
      return
    end
    cache.root = vim.trim(root)
    git({ "rev-parse", "--abbrev-ref", "HEAD" }, cache.root, function(branch)
      cache.branch = branch and vim.trim(branch) or ""
      publish()
    end)
    git({ "diff", "--numstat", "HEAD" }, cache.root, function(text)
      if text == nil then
        git({ "diff", "--numstat" }, cache.root, function(fallback)
          apply_numstat(fallback)
          publish()
        end)
        return
      end
      apply_numstat(text)
      publish()
    end)
    git({ "status", "--porcelain", "-uall" }, cache.root, function(text)
      apply_status(text)
      publish()
    end)
  end)
end

local function parse_hunks(text)
  local out = {}
  if not text then
    return out
  end
  local new_line = 0
  for line in text:gmatch("[^\n]+") do
    local ns_start, ns_count = line:match("^@@ %-%d+,?%d* %+(%d+),?(%d*) @@")
    if ns_start then
      new_line = tonumber(ns_start)
      if ns_count == "" then
        ns_count = "1"
      end
    elseif line:sub(1, 3) == "+++" or line:sub(1, 3) == "---" then
    elseif line:sub(1, 1) == "+" then
      out[#out + 1] = { line = new_line, kind = "add" }
      new_line = new_line + 1
    elseif line:sub(1, 1) == "-" then
      out[#out + 1] = { line = math.max(new_line, 1), kind = "del" }
    elseif line:sub(1, 1) == " " then
      new_line = new_line + 1
    end
  end
  return out
end

function M.paint(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" or vim.bo[buf].buftype ~= "" then
    return
  end
  git({ "diff", "-U0", "--", name }, cache.root or vim.fn.getcwd(), function(text)
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    local parsed = parse_hunks(text)
    hunks[buf] = parsed
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    local seen = {}
    for _, h in ipairs(parsed) do
      local key = h.line .. h.kind
      if not seen[key] and h.line >= 1 then
        seen[key] = true
        local hl = h.kind == "add" and "CharmGitAdd" or "CharmGitDel"
        local sign = h.kind == "add" and "▎" or "▎"
        pcall(vim.api.nvim_buf_set_extmark, buf, ns, h.line - 1, 0, {
          sign_text = sign,
          sign_hl_group = hl,
          priority = 10,
        })
      end
    end
  end)
end

function M.hunks(buf)
  return hunks[buf or vim.api.nvim_get_current_buf()] or {}
end

function M.jump(dir)
  local buf = vim.api.nvim_get_current_buf()
  local list = M.hunks(buf)
  if #list == 0 then
    M.paint(buf)
    return
  end
  local cur = vim.fn.line(".")
  local target
  if dir > 0 then
    for _, h in ipairs(list) do
      if h.line > cur then
        target = h.line
        break
      end
    end
    target = target or list[1].line
  else
    for i = #list, 1, -1 do
      if list[i].line < cur then
        target = list[i].line
        break
      end
    end
    target = target or list[#list].line
  end
  if target then
    vim.api.nvim_win_set_cursor(0, { target, 0 })
  end
end

function M.diff_text(path, cb)
  git({ "diff", "--", path }, cache.root, cb)
end

function M.log_items(cb)
  git({ "log", "-n", "80", "--pretty=format:%h%x09%s%x09%an" }, cache.root, function(text)
    local items = {}
    if text then
      for line in text:gmatch("[^\n]+") do
        local hash, subject, author = line:match("^(%S+)\t(.-)\t(.*)$")
        if hash then
          items[#items + 1] = { text = hash .. "  " .. subject, path = hash, author = author, hash = hash }
        end
      end
    end
    cb(items)
  end)
end

function M.status_items()
  local items = {}
  for path, st in pairs(cache.files) do
    items[#items + 1] = { text = st .. "  " .. path, path = path, status = st }
  end
  table.sort(items, function(a, b)
    return a.path < b.path
  end)
  return items
end

function M.setup()
  local group = vim.api.nvim_create_augroup("charm_git", { clear = true })
  vim.api.nvim_create_autocmd({ "VimEnter", "DirChanged", "FocusGained", "BufWritePost" }, {
    group = group,
    callback = function()
      M.refresh(true)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost" }, {
    group = group,
    callback = function(ev)
      if vim.bo[ev.buf].buftype == "" then
        M.paint(ev.buf)
      end
    end,
  })
  vim.defer_fn(function()
    M.refresh(true)
  end, 30)
end

return M
