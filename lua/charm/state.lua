local M = {}

local data = {
  git = { branch = "", added = 0, deleted = 0, files = {} },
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
  ui = { zen = false },
}

local subs = {}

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
  for _, sub in ipairs(subs) do
    if sub.prefix == "*" or key == sub.prefix or key:sub(1, #sub.prefix + 1) == sub.prefix .. "." then
      pcall(sub.fn, key, value, old)
    end
  end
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
