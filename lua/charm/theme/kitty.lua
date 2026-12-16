local util = require("charm.core.util")

local M = {}

-- Kitty Graphics Protocol Unicode Placeholder (U=1) for 2 cols x 1 row:
--   cell (0, 0): U+10EEEE + row 0 (U+0305) + col 0 (U+0305)
--   cell (0, 1): U+10EEEE + row 0 (U+0305) + col 1 (U+030D)
local PLACEHOLDER = "\u{10EEEE}\u{0305}\u{0305}\u{10EEEE}\u{0305}\u{030D}"

local B64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function b64(data)
  local out = {}
  local len = #data
  local i = 1
  while i <= len do
    local a = data:byte(i) or 0
    local b = data:byte(i + 1)
    local c = data:byte(i + 2)
    local n = a * 65536 + (b or 0) * 256 + (c or 0)

    local c1 = math.floor(n / 262144) % 64 + 1
    local c2 = math.floor(n / 4096) % 64 + 1
    local c3 = math.floor(n / 64) % 64 + 1
    local c4 = n % 64 + 1

    out[#out + 1] = B64_CHARS:sub(c1, c1)
    out[#out + 1] = B64_CHARS:sub(c2, c2)
    out[#out + 1] = b and B64_CHARS:sub(c3, c3) or "="
    out[#out + 1] = c and B64_CHARS:sub(c4, c4) or "="
    i = i + 3
  end
  return table.concat(out)
end

local cached_repo_dir = nil
local cached_png_dir = nil
local cached_converter = nil

local next_id = 100
local name_to_id = {}
local transmitted = {} -- [svg_name] = { id = n, hl = "CharmKittyIcon<id>" }
local converting = {} -- [svg_name] = { callbacks = { fn, ... } }
local missing_svg = {} -- [svg_name] = true

local function repo_icons_dir()
  if cached_repo_dir ~= nil then
    return cached_repo_dir ~= false and cached_repo_dir or nil
  end
  local candidates = {
    vim.fn.stdpath("data") .. "/charmed-icons/repo/icons",
    (vim.uv.os_homedir() or "") .. "/.local/share/nvim-charm/charmed-icons/repo/icons",
  }
  for _, dir in ipairs(candidates) do
    if dir ~= "" and vim.fn.isdirectory(dir) == 1 then
      cached_repo_dir = dir
      return dir
    end
  end
  cached_repo_dir = false
  return nil
end

local function png_cache_dir()
  if cached_png_dir then
    return cached_png_dir
  end
  local dir = util.data_dir() .. "/charmed-icons-png"
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end
  cached_png_dir = dir
  return dir
end

local function detect_converter()
  if cached_converter ~= nil then
    return cached_converter ~= false and cached_converter or nil
  end
  if util.executable("rsvg-convert") then
    cached_converter = "rsvg-convert"
  elseif util.executable("magick") then
    cached_converter = "magick"
  else
    cached_converter = false
  end
  return cached_converter ~= false and cached_converter or nil
end

local function ensure_hl(id)
  local hl = "CharmKittyIcon" .. tostring(id)
  local fg = string.format("#%06X", id)
  vim.api.nvim_set_hl(0, hl, { fg = fg })
  return hl
end

local function alloc_id(svg_name)
  local id = name_to_id[svg_name]
  if not id then
    id = next_id
    next_id = next_id + 1
    if next_id > 16777215 then
      next_id = 100
    end
    name_to_id[svg_name] = id
  end
  return id
end

local function fallback_for(clean)
  if type(clean) == "string" and (clean:sub(1, 6) == "folder" or clean:sub(1, 7) == "_folder") then
    if clean:sub(-5) == "_open" then
      return "_folder_open"
    end
    return "_folder"
  end
  return "_file"
end

local function png_ready(path)
  if vim.fn.filereadable(path) == 0 then
    return false
  end
  local st = vim.uv.fs_stat(path)
  return st ~= nil and st.size > 0
end

local function resolve_svg_name(svg_name)
  local clean = type(svg_name) == "string" and svg_name:gsub("%.svg$", "") or ""
  if clean == "" then
    return "_file"
  end
  local png_path = png_cache_dir() .. "/" .. clean .. ".png"
  if png_ready(png_path) then
    return clean
  end
  if not missing_svg[clean] then
    local icons_dir = repo_icons_dir()
    if icons_dir and vim.fn.filereadable(icons_dir .. "/" .. clean .. ".svg") == 1 then
      return clean
    end
    missing_svg[clean] = true
  end
  local fb = fallback_for(clean)
  if fb ~= clean then
    local fb_png = png_cache_dir() .. "/" .. fb .. ".png"
    if png_ready(fb_png) then
      return fb
    end
    local icons_dir = repo_icons_dir()
    if icons_dir and vim.fn.filereadable(icons_dir .. "/" .. fb .. ".svg") == 1 then
      return fb
    end
  end
  return nil
end

local function transmit(svg_name, png_path)
  local id = alloc_id(svg_name)
  local hl = ensure_hl(id)
  local payload = b64(png_path)
  local seq = string.format("\27_Ga=T,f=100,t=f,U=1,i=%d,c=2,r=1,q=2;%s\27\\", id, payload)
  pcall(vim.api.nvim_ui_send, seq)
  local entry = { id = id, hl = hl }
  transmitted[svg_name] = entry
  return entry
end

local function convert_async(svg_name, svg_path, png_path, on_ready)
  if converting[svg_name] then
    if on_ready then
      converting[svg_name].callbacks[#converting[svg_name].callbacks + 1] = on_ready
    end
    return
  end

  local conv = detect_converter()
  if not conv then
    return
  end

  local state = { callbacks = {} }
  if on_ready then
    state.callbacks[1] = on_ready
  end
  converting[svg_name] = state

  local tmp_path = png_path .. ".tmp." .. tostring(vim.fn.getpid())
  local cmd
  if conv == "rsvg-convert" then
    cmd = { "rsvg-convert", "-w", "32", "-h", "32", svg_path, "-o", tmp_path }
  else
    cmd = { "magick", "-background", "none", "-density", "192", svg_path, "-resize", "32x32", tmp_path }
  end

  vim.system(cmd, { text = false }, function(res)
    vim.schedule(function()
      local pending = converting[svg_name]
      converting[svg_name] = nil
      if res.code == 0 and png_ready(tmp_path) then
        pcall(vim.uv.fs_rename, tmp_path, png_path)
        if pending then
          for _, cb in ipairs(pending.callbacks) do
            pcall(cb, svg_name)
          end
        end
      else
        pcall(vim.uv.fs_unlink, tmp_path)
      end
    end)
  end)
end

function M.supported()
  if not util.has_ui() or type(vim.api.nvim_ui_send) ~= "function" then
    return false
  end
  local term_program = (vim.env.TERM_PROGRAM or ""):lower()
  local term = (vim.env.TERM or ""):lower()
  if term_program == "ghostty" or term_program == "kitty" then
    return true
  end
  if vim.env.GHOSTTY_RESOURCES_DIR and vim.env.GHOSTTY_RESOURCES_DIR ~= "" then
    return true
  end
  if vim.env.KITTY_WINDOW_ID and vim.env.KITTY_WINDOW_ID ~= "" then
    return true
  end
  if term:find("kitty", 1, true) or term:find("ghostty", 1, true) then
    return true
  end
  return false
end

function M.get(svg_name, on_ready)
  if not M.supported() then
    return nil
  end
  local resolved = resolve_svg_name(svg_name)
  if not resolved then
    return nil
  end

  local existing = transmitted[resolved]
  if existing then
    ensure_hl(existing.id)
    return { text = PLACEHOLDER, hl = existing.hl, width = 2 }
  end

  local png_path = png_cache_dir() .. "/" .. resolved .. ".png"
  if png_ready(png_path) then
    local entry = transmit(resolved, png_path)
    return { text = PLACEHOLDER, hl = entry.hl, width = 2 }
  end

  local icons_dir = repo_icons_dir()
  if not icons_dir then
    return nil
  end
  local svg_path = icons_dir .. "/" .. resolved .. ".svg"
  if vim.fn.filereadable(svg_path) == 0 then
    missing_svg[resolved] = true
    return nil
  end

  convert_async(resolved, svg_path, png_path, on_ready)
  return nil
end

function M.precache(names)
  if type(names) ~= "table" then
    return
  end
  local icons_dir = repo_icons_dir()
  if not icons_dir then
    return
  end
  local dir = png_cache_dir()
  for _, name in ipairs(names) do
    local resolved = resolve_svg_name(tostring(name or ""))
    if resolved then
      local png_path = dir .. "/" .. resolved .. ".png"
      if not png_ready(png_path) then
        local svg_path = icons_dir .. "/" .. resolved .. ".svg"
        if vim.fn.filereadable(svg_path) == 1 then
          convert_async(resolved, svg_path, png_path, nil)
        else
          missing_svg[resolved] = true
        end
      end
    end
  end
end

function M.clear()
  if M.supported() and next(transmitted) ~= nil then
    pcall(vim.api.nvim_ui_send, "\27_Ga=d,d=A,q=2\27\\")
  end
  transmitted = {}
end

local group = vim.api.nvim_create_augroup("charm_kitty_graphics", { clear = true })

vim.api.nvim_create_autocmd("ColorScheme", {
  group = group,
  callback = function()
    for _, id in pairs(name_to_id) do
      ensure_hl(id)
    end
  end,
})

vim.api.nvim_create_autocmd("VimLeavePre", {
  group = group,
  callback = function()
    M.clear()
  end,
})

return M
