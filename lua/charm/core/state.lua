local util = require("charm.core.util")

local M = {}

local data = {
  git = { branch = "", added = 0, deleted = 0, files = {}, diff_backend = "crayon" },
  crush = {
    status = "off",
    busy = false,
    title = "",
    model = "",
    session_id = nil,
    pending = nil,
    question = nil,
    messages = {},
  },
  lang = {
    syntax_engine = "auto",
    treesitter_ast = true,
  },
  terminal = {
    default_layout = "float",
  },
  lsp = {
    inlay_hints = false,
    diagnostics = true,
  },
  edit = {
    format_on_save = true,
  },
  explorer = {
    show_hidden = false,
    width = 34,
  },
  ui = {
    zen = false,
    blame = false,
    glamour = true,
    wrap = false,
    relativenumber = true,
    cmdline_style = "flat",
  },
  presence = {
    enabled = true,
    privacy = false,
    show_repo = true,
    show_line = false,
    idle_timeout = 300,
    client_id = nil,
  },
}

local PERSISTED_KEYS = {
  "lang.syntax_engine",
  "lang.treesitter_ast",
  "terminal.default_layout",
  "git.diff_backend",
  "lsp.inlay_hints",
  "lsp.diagnostics",
  "edit.format_on_save",
  "explorer.show_hidden",
  "explorer.width",
  "ui.blame",
  "ui.glamour",
  "ui.wrap",
  "ui.relativenumber",
  "ui.cmdline_style",
  "presence.enabled",
  "presence.privacy",
  "presence.show_repo",
  "presence.show_line",
  "presence.idle_timeout",
}

local DEFAULTS = {
  ["lang.syntax_engine"] = "auto",
  ["lang.treesitter_ast"] = true,
  ["terminal.default_layout"] = "float",
  ["git.diff_backend"] = "crayon",
  ["lsp.inlay_hints"] = false,
  ["lsp.diagnostics"] = true,
  ["edit.format_on_save"] = true,
  ["explorer.show_hidden"] = false,
  ["explorer.width"] = 34,
  ["ui.blame"] = false,
  ["ui.glamour"] = true,
  ["ui.wrap"] = false,
  ["ui.relativenumber"] = true,
  ["ui.cmdline_style"] = "flat",
  ["presence.enabled"] = true,
  ["presence.privacy"] = false,
  ["presence.show_repo"] = true,
  ["presence.show_line"] = false,
  ["presence.idle_timeout"] = 300,
}

local subs = {}
local loading = false

local function prefs_path()
  return util.data_dir() .. "/prefs.json"
end

local function walk(key, create)
  local cur = data
  local parts = {}
  for part in tostring(key):gmatch("[^.]+") do
    parts[#parts + 1] = part
  end
  if #parts == 0 then
    return nil, nil
  end
  for i = 1, #parts - 1 do
    local part = parts[i]
    if type(cur[part]) ~= "table" then
      if not create then
        return nil, nil
      end
      cur[part] = {}
    end
    cur = cur[part]
  end
  return cur, parts[#parts]
end

local function is_persisted(key)
  for _, k in ipairs(PERSISTED_KEYS) do
    if k == key then
      return true
    end
  end
  return false
end

function M.save_prefs()
  if loading then
    return
  end
  local out = {}
  for _, key in ipairs(PERSISTED_KEYS) do
    out[key] = M.get(key)
  end
  util.write_json(prefs_path(), out)
end

function M.load_prefs()
  local saved = util.read_json(prefs_path())
  if type(saved) ~= "table" then
    return
  end
  loading = true
  for _, key in ipairs(PERSISTED_KEYS) do
    if saved[key] ~= nil then
      M.set(key, saved[key])
    end
  end
  loading = false
end

function M.reset_prefs()
  loading = true
  for _, key in ipairs(PERSISTED_KEYS) do
    if DEFAULTS[key] ~= nil then
      M.set(key, DEFAULTS[key])
    end
  end
  loading = false
  M.save_prefs()
end

function M.get(key)
  if not key or key == "" then
    return data
  end
  local cur = data
  for part in tostring(key):gmatch("[^.]+") do
    if type(cur) ~= "table" then
      return nil
    end
    cur = cur[part]
  end
  return cur
end

function M.set(key, value)
  local parent, last = walk(key, true)
  if not parent then
    return
  end
  local old = parent[last]
  if vim.deep_equal(old, value) then
    return
  end
  parent[last] = value
  if not loading and is_persisted(key) then
    M.save_prefs()
  end
  for _, sub in ipairs(subs) do
    if sub.prefix == "*" or key == sub.prefix or key:sub(1, #sub.prefix + 1) == sub.prefix .. "." then
      pcall(sub.fn, key, value, old)
    end
  end
end

function M.toggle(key)
  local next_val = not (M.get(key) == true)
  M.set(key, next_val)
  return next_val
end

function M.patch(key, value)
  local cur = M.get(key)
  if type(cur) ~= "table" or type(value) ~= "table" then
    M.set(key, value)
    return
  end
  local next_value = vim.deepcopy(cur)
  for k, v in pairs(value) do
    next_value[k] = v
  end
  M.set(key, next_value)
end

function M.on(prefix, fn)
  local sub = { prefix = prefix or "*", fn = fn }
  subs[#subs + 1] = sub
  return function()
    for i, item in ipairs(subs) do
      if item == sub then
        table.remove(subs, i)
        return
      end
    end
  end
end

return M
