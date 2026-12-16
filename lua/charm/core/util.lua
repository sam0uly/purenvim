local M = {}

function M.has_ui()
  return #vim.api.nvim_list_uis() > 0
end

function M.data_dir()
  local dir = vim.fn.stdpath("data") .. "/charm"
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end
  return dir
end

function M.chars(s)
  local out = {}
  s = tostring(s)
  local i, len = 1, #s
  while i <= len do
    local b = s:byte(i)
    local n = 1
    if b >= 240 then
      n = 4
    elseif b >= 224 then
      n = 3
    elseif b >= 192 then
      n = 2
    end
    if i + n - 1 > len then
      n = 1
    end
    out[#out + 1] = s:sub(i, i + n - 1)
    i = i + n
  end
  return out
end

function M.stl(s)
  return (tostring(s):gsub("%%", "%%%%"))
end

function M.display_width(s)
  return vim.fn.strdisplaywidth(tostring(s))
end

function M.truncate(s, width)
  s = tostring(s)
  if M.display_width(s) <= width then
    return s
  end
  if width <= 1 then
    return "…"
  end
  local acc, w = {}, 0
  for _, ch in ipairs(M.chars(s)) do
    local cw = vim.fn.strdisplaywidth(ch)
    if w + cw > width - 1 then
      break
    end
    acc[#acc + 1] = ch
    w = w + cw
  end
  return table.concat(acc) .. "…"
end

function M.pad(s, width)
  local gap = width - M.display_width(s)
  if gap <= 0 then
    return M.truncate(s, width)
  end
  return s .. string.rep(" ", gap)
end

function M.mix(a, b, t)
  local function byte(h, i)
    return tonumber(h:sub(i, i + 1), 16)
  end
  local function ch(x, y)
    return math.floor(x + (y - x) * t + 0.5)
  end
  return string.format(
    "#%02X%02X%02X",
    ch(byte(a, 2), byte(b, 2)),
    ch(byte(a, 4), byte(b, 4)),
    ch(byte(a, 6), byte(b, 6))
  )
end

function M.score(needle, hay)
  if needle == nil or needle == "" then
    return 1, {}
  end
  local nchars = M.chars(tostring(needle):lower())
  local hchars = M.chars(tostring(hay):lower())
  local nlen, hlen = #nchars, #hchars
  if nlen == 0 then
    return 1, {}
  end
  if nlen > hlen then
    return nil
  end
  local positions = {}
  local ni, hi = 1, 1
  local sc, consec = 0, 0
  while ni <= nlen and hi <= hlen do
    if nchars[ni] == hchars[hi] then
      positions[#positions + 1] = hi
      consec = consec + 1
      sc = sc + 8 + consec * 4
      local prev = hi > 1 and hchars[hi - 1] or ""
      if hi == 1 or prev:match("[^%w]") then
        sc = sc + 6
      end
      ni = ni + 1
    else
      consec = 0
    end
    hi = hi + 1
  end
  if ni <= nlen then
    return nil
  end
  return sc - (hlen - nlen) * 0.15, positions
end

function M.relpath(path, base)
  path = path or ""
  if path == "" then
    return ""
  end
  local cwd = base or vim.fn.getcwd()
  if cwd:sub(-1) ~= "/" then
    cwd = cwd .. "/"
  end
  if path:sub(1, #cwd) == cwd then
    return path:sub(#cwd + 1)
  end
  return vim.fn.fnamemodify(path, ":~:.")
end

function M.relative_time(ts)
  ts = tonumber(ts)
  if not ts or ts <= 0 then
    return ""
  end
  local diff = math.max(0, os.time() - ts)
  if diff < 60 then
    return "just now"
  elseif diff < 3600 then
    local m = math.floor(diff / 60)
    return m .. "m ago"
  elseif diff < 86400 then
    local h = math.floor(diff / 3600)
    return h .. "h ago"
  elseif diff < 86400 * 30 then
    local d = math.floor(diff / 86400)
    return d .. "d ago"
  elseif diff < 86400 * 365 then
    local mo = math.floor(diff / (86400 * 30))
    return mo .. "mo ago"
  else
    local y = math.floor(diff / (86400 * 365))
    return y .. "y ago"
  end
end

function M.read_json(path)
  if vim.fn.filereadable(path) == 0 then
    return nil
  end
  local ok, decoded = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), "\n"))
  if ok then
    return decoded
  end
  return nil
end

function M.write_json(path, value)
  local ok, encoded = pcall(vim.json.encode, value)
  if not ok then
    return
  end
  vim.fn.writefile({ encoded }, path)
end

function M.executable(bin)
  return vim.fn.executable(bin) == 1
end

return M
