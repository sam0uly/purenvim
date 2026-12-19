local util = require("charm.core.util")

local M = {}

-- Kitty Graphics Protocol Unicode Placeholder (U=1) for 2 cols x 1 row:
--   cell (0, 0): U+10EEEE + row 0 (U+0305) + col 0 (U+0305)
--   cell (0, 1): U+10EEEE + row 0 (U+0305) + col 1 (U+030D)
local PLACEHOLDER_CHAR = "\u{10EEEE}"
local PLACEHOLDER = PLACEHOLDER_CHAR .. "\u{0305}\u{0305}" .. PLACEHOLDER_CHAR .. "\u{0305}\u{030D}"

-- Official Kitty Graphics Protocol Unicode Placeholder row/column diacritics
-- (indices 1..200 map to 0-based row/column indices 0..199).
local DIACRITICS = {
  "\u{0305}", "\u{030D}", "\u{030E}", "\u{0310}", "\u{0312}", "\u{033D}", "\u{033E}", "\u{033F}",
  "\u{0346}", "\u{034A}", "\u{034B}", "\u{034C}", "\u{0350}", "\u{0351}", "\u{0352}", "\u{0357}",
  "\u{035B}", "\u{0363}", "\u{0364}", "\u{0365}", "\u{0366}", "\u{0367}", "\u{0368}", "\u{0369}",
  "\u{036A}", "\u{036B}", "\u{036C}", "\u{036D}", "\u{036E}", "\u{036F}", "\u{0483}", "\u{0484}",
  "\u{0485}", "\u{0486}", "\u{0487}", "\u{0592}", "\u{0593}", "\u{0594}", "\u{0595}", "\u{0597}",
  "\u{0598}", "\u{0599}", "\u{059C}", "\u{059D}", "\u{059E}", "\u{059F}", "\u{05A0}", "\u{05A1}",
  "\u{05A8}", "\u{05A9}", "\u{05AB}", "\u{05AC}", "\u{05AF}", "\u{05C4}", "\u{0610}", "\u{0611}",
  "\u{0612}", "\u{0613}", "\u{0614}", "\u{0615}", "\u{0616}", "\u{0617}", "\u{0657}", "\u{0658}",
  "\u{0659}", "\u{065A}", "\u{065B}", "\u{065D}", "\u{065E}", "\u{06D6}", "\u{06D7}", "\u{06D8}",
  "\u{06D9}", "\u{06DA}", "\u{06DB}", "\u{06DC}", "\u{06DF}", "\u{06E0}", "\u{06E1}", "\u{06E2}",
  "\u{06E4}", "\u{06E7}", "\u{06E8}", "\u{06EB}", "\u{06EC}", "\u{0730}", "\u{0732}", "\u{0733}",
  "\u{0735}", "\u{0736}", "\u{073A}", "\u{073D}", "\u{073F}", "\u{0740}", "\u{0741}", "\u{0743}",
  "\u{0745}", "\u{0747}", "\u{0749}", "\u{074A}", "\u{07EB}", "\u{07EC}", "\u{07ED}", "\u{07EE}",
  "\u{07EF}", "\u{07F0}", "\u{07F1}", "\u{07F3}", "\u{0816}", "\u{0817}", "\u{0818}", "\u{0819}",
  "\u{081B}", "\u{081C}", "\u{081D}", "\u{081E}", "\u{081F}", "\u{0820}", "\u{0821}", "\u{0822}",
  "\u{0823}", "\u{0825}", "\u{0826}", "\u{0827}", "\u{0829}", "\u{082A}", "\u{082B}", "\u{082C}",
  "\u{082D}", "\u{0951}", "\u{0953}", "\u{0954}", "\u{0F82}", "\u{0F83}", "\u{0F86}", "\u{0F87}",
  "\u{135D}", "\u{135E}", "\u{135F}", "\u{17DD}", "\u{193A}", "\u{1A17}", "\u{1A75}", "\u{1A76}",
  "\u{1A77}", "\u{1A78}", "\u{1A79}", "\u{1A7A}", "\u{1A7B}", "\u{1A7C}", "\u{1B6B}", "\u{1B6D}",
  "\u{1B6E}", "\u{1B6F}", "\u{1B70}", "\u{1B71}", "\u{1B72}", "\u{1B73}", "\u{1CD0}", "\u{1CD1}",
  "\u{1CD2}", "\u{1CDA}", "\u{1CDB}", "\u{1CE0}", "\u{1DC0}", "\u{1DC1}", "\u{1DC3}", "\u{1DC4}",
  "\u{1DC5}", "\u{1DC6}", "\u{1DC7}", "\u{1DC8}", "\u{1DC9}", "\u{1DCB}", "\u{1DCC}", "\u{1DD1}",
  "\u{1DD2}", "\u{1DD3}", "\u{1DD4}", "\u{1DD5}", "\u{1DD6}", "\u{1DD7}", "\u{1DD8}", "\u{1DD9}",
  "\u{1DDA}", "\u{1DDB}", "\u{1DDC}", "\u{1DDD}", "\u{1DDE}", "\u{1DDF}", "\u{1DE0}", "\u{1DE1}",
  "\u{1DE2}", "\u{1DE3}", "\u{1DE4}", "\u{1DE5}", "\u{1DE6}", "\u{1DFE}", "\u{20D0}", "\u{20D1}",
}

M.DIACRITICS = DIACRITICS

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
local cached_png_dirs = nil
local cached_converter = nil

local TOP_ICONS = {
  "_file",
  "_folder",
  "_folder_open",
  "folder_source",
  "folder_source_open",
  "folder_config",
  "folder_config_open",
  "folder_docs",
  "folder_docs_open",
  "folder_git",
  "folder_git_open",
  "go",
  "lua",
  "rust",
  "typescript",
  "javascript",
  "markdown",
  "json",
  "yaml",
  "toml",
}

local next_id = 100
local next_dyn_id = 100000
local name_to_id = {}
local dyn_ids = {} -- [id] = "CharmKittyDyn<id>"
local dyn_meta = {} -- [id] = { png_path = ..., cols = ..., rows = ... }

local function ui_send(seq)
  if type(seq) ~= "string" or seq == "" then
    return
  end
  if vim.env.TMUX and vim.env.TMUX ~= "" then
    seq = "\27Ptmux;" .. seq:gsub("\27", "\27\27") .. "\27\\"
  end
  pcall(vim.api.nvim_ui_send, seq)
end
local transmitted = {} -- [svg_name] = { id = n, hl = "CharmKittyIcon<id>", hl_sel = "CharmKittyIcon<id>Sel" }
local converting = {} -- [svg_name] = { callbacks = { fn, ... } }
local missing_svg = {} -- [svg_name] = true

local function repo_icons_dir()
  if cached_repo_dir then
    return cached_repo_dir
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

local function png_search_dirs()
  if cached_png_dirs then
    return cached_png_dirs
  end
  local dirs = {}
  local seen = {}
  local candidates = {
    util.data_dir() .. "/charmed-icons-png",
    (vim.uv.os_homedir() or "") .. "/.local/share/nvim-charm/charm/charmed-icons-png",
  }
  for _, dir in ipairs(candidates) do
    if dir ~= "" and not seen[dir] then
      seen[dir] = true
      dirs[#dirs + 1] = dir
    end
  end
  cached_png_dirs = dirs
  return dirs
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

local function select_bg()
  local ok, sel_hl = pcall(vim.api.nvim_get_hl, 0, { name = "CharmSelect", link = false })
  return (ok and sel_hl and sel_hl.bg) or 0x6B50FF
end

local function ensure_hl(id)
  local hl = "CharmKittyIcon" .. tostring(id)
  local hl_sel = hl .. "Sel"
  local fg = string.format("#%06X", id)
  vim.api.nvim_set_hl(0, hl, { fg = fg })
  vim.api.nvim_set_hl(0, hl_sel, { fg = fg, bg = select_bg() })
  return hl, hl_sel
end

local function ensure_dyn_hl(id)
  local hl = "CharmKittyDyn" .. tostring(id)
  local fg = string.format("#%06X", id)
  vim.api.nvim_set_hl(0, hl, { fg = fg })
  dyn_ids[id] = hl
  return hl
end

local function alloc_id(svg_name)
  local id = name_to_id[svg_name]
  if not id then
    id = next_id
    next_id = next_id + 1
    if next_id > 99999 then
      next_id = 100
    end
    name_to_id[svg_name] = id
  end
  return id
end

function M.alloc_dynamic_id()
  local id = next_dyn_id
  next_dyn_id = next_dyn_id + 1
  if next_dyn_id > 16777215 then
    next_dyn_id = 100000
  end
  return id
end

function M.transmit_png(id, png_path, cols, rows)
  id = tonumber(id)
  cols = math.max(1, math.floor(tonumber(cols) or 1))
  rows = math.max(1, math.floor(tonumber(rows) or 1))
  local hl = ensure_dyn_hl(id)
  dyn_meta[id] = { png_path = png_path, cols = cols, rows = rows }
  if M.supported() and type(png_path) == "string" and png_path ~= "" then
    local payload = b64(png_path)
    local seq = string.format(
      "\27_Ga=T,f=100,t=f,U=1,i=%d,c=%d,r=%d,q=2;%s\27\\",
      id,
      cols,
      rows,
      payload
    )
    ui_send(seq)
  end
  return hl
end

function M.delete_image(id)
  id = tonumber(id)
  if not id then
    return
  end
  dyn_ids[id] = nil
  dyn_meta[id] = nil
  if M.supported() then
    ui_send(string.format("\27_Ga=d,d=I,i=%d,q=2\27\\", id))
  end
end

function M.grid_lines(cols, rows)
  cols = math.max(1, math.floor(tonumber(cols) or 1))
  rows = math.max(1, math.min(#DIACRITICS, math.floor(tonumber(rows) or 1)))
  local tail = cols > 1 and string.rep(PLACEHOLDER_CHAR, cols - 1) or ""
  local col0 = DIACRITICS[1]
  local lines = {}
  for r = 1, rows do
    -- Kitty Unicode Placeholder spec: cell 0 sets explicit row + col 0,
    -- and subsequent cells on the same row omit diacritics to auto-increment col.
    lines[r] = PLACEHOLDER_CHAR .. DIACRITICS[r] .. col0 .. tail
  end
  return lines
end

function M.render_grid(buf, ns, id, png_path, cols, rows, start_row, pad_left)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  cols = math.max(1, math.floor(tonumber(cols) or 1))
  rows = math.max(1, math.min(#DIACRITICS, math.floor(tonumber(rows) or 1)))
  start_row = math.max(0, math.floor(tonumber(start_row) or 0))
  pad_left = math.max(0, math.floor(tonumber(pad_left) or 0))

  local hl = M.transmit_png(id, png_path, cols, rows)
  local raw_lines = M.grid_lines(cols, rows)
  local prefix = pad_left > 0 and string.rep(" ", pad_left) or ""
  local lines = {}
  for i = 1, #raw_lines do
    lines[i] = prefix .. raw_lines[i]
  end

  local was_mod = vim.bo[buf].modifiable
  if not was_mod then
    vim.bo[buf].modifiable = true
  end

  local cur_count = vim.api.nvim_buf_line_count(buf)
  if cur_count < start_row then
    local blanks = {}
    for i = 1, start_row - cur_count do
      blanks[i] = ""
    end
    vim.api.nvim_buf_set_lines(buf, cur_count, cur_count, false, blanks)
  end

  local end_row = math.min(vim.api.nvim_buf_line_count(buf), start_row + #lines)
  vim.api.nvim_buf_set_lines(buf, start_row, end_row, false, lines)

  if ns then
    vim.api.nvim_buf_clear_namespace(buf, ns, start_row, start_row + #lines)
    for i = 1, #lines do
      local row_idx = start_row + i - 1
      vim.api.nvim_buf_set_extmark(buf, ns, row_idx, pad_left, {
        end_col = #lines[i],
        hl_group = hl,
        priority = 200,
      })
    end
  end

  if not was_mod then
    vim.bo[buf].modifiable = false
  end

  return hl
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
  if not st or st.size < 8 then
    return false
  end
  local f = io.open(path, "rb")
  if not f then
    return false
  end
  local sig = f:read(8)
  f:close()
  return sig == "\137PNG\r\n\26\n"
end

local function find_png(name)
  for _, dir in ipairs(png_search_dirs()) do
    local p = dir .. "/" .. name .. ".png"
    if png_ready(p) then
      return p
    end
  end
  return nil
end

local function resolve_svg_name(svg_name)
  local clean = type(svg_name) == "string" and svg_name:gsub("%.svg$", "") or ""
  if clean == "" then
    return "_file"
  end
  if find_png(clean) then
    return clean
  end
  if not missing_svg[clean] then
    local icons_dir = repo_icons_dir()
    if icons_dir then
      if vim.fn.filereadable(icons_dir .. "/" .. clean .. ".svg") == 1 then
        return clean
      end
      missing_svg[clean] = true
    end
  end
  local fb = fallback_for(clean)
  if fb ~= clean then
    if find_png(fb) then
      return fb
    end
    local icons_dir = repo_icons_dir()
    if icons_dir and vim.fn.filereadable(icons_dir .. "/" .. fb .. ".svg") == 1 then
      return fb
    end
  end
  return nil
end

local redraw_timer = nil

local function schedule_redraw()
  if redraw_timer then
    return
  end
  redraw_timer = vim.uv.new_timer()
  if not redraw_timer then
    vim.schedule(function()
      pcall(vim.cmd.redrawtabline)
      pcall(vim.cmd, "redraw!")
    end)
    return
  end
  redraw_timer:start(20, 0, function()
    if redraw_timer then
      pcall(function()
        redraw_timer:stop()
        redraw_timer:close()
      end)
      redraw_timer = nil
    end
    vim.schedule(function()
      pcall(vim.cmd.redrawtabline)
      pcall(vim.cmd, "redraw!")
    end)
  end)
end

local function transmit(svg_name, png_path)
  if not png_ready(png_path) then
    return nil
  end
  local id = alloc_id(svg_name)
  local hl, hl_sel = ensure_hl(id)
  -- Use compact t=f (~110 bytes) so individual icon transmissions never hit PTY/APC limits
  local payload = b64(png_path)
  local seq = string.format("\27_Ga=T,f=100,t=f,U=1,i=%d,c=2,r=1,q=2;%s\27\\", id, payload)
  ui_send(seq)
  local entry = { id = id, hl = hl, hl_sel = hl_sel, png_path = png_path }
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
    cmd = { "rsvg-convert", "-w", "26", "-h", "26", svg_path, "-o", tmp_path }
  else
    cmd = {
      "magick", "-background", "none", "-density", "256",
      svg_path, "-resize", "26x26",
      "-gravity", "center", "-extent", "38x30",
      "-depth", "8", "PNG32:" .. tmp_path,
    }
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
    local hl, hl_sel = ensure_hl(existing.id)
    existing.hl = hl
    existing.hl_sel = hl_sel
    return { text = PLACEHOLDER, hl = hl, hl_sel = hl_sel, width = 2 }
  end

  local png_path = find_png(resolved)
  if png_path then
    local entry = transmit(resolved, png_path)
    if not entry then
      return nil
    end
    schedule_redraw()
    if on_ready then
      vim.schedule(function()
        pcall(on_ready, resolved)
      end)
    end
    return { text = PLACEHOLDER, hl = entry.hl, hl_sel = entry.hl_sel, width = 2 }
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

  local target_png = png_cache_dir() .. "/" .. resolved .. ".png"
  convert_async(resolved, svg_path, target_png, on_ready)
  return nil
end

function M.get_png(key, png_path, on_ready)
  if not M.supported() or type(key) ~= "string" or key == "" then
    return nil
  end
  local existing = transmitted[key]
  if existing then
    local hl, hl_sel = ensure_hl(existing.id)
    existing.hl = hl
    existing.hl_sel = hl_sel
    return { text = PLACEHOLDER, hl = hl, hl_sel = hl_sel, width = 2 }
  end
  if type(png_path) ~= "string" or not png_ready(png_path) then
    return nil
  end
  local entry = transmit(key, png_path)
  if not entry then
    return nil
  end
  schedule_redraw()
  if on_ready then
    vim.schedule(function()
      pcall(on_ready, key)
    end)
  end
  return { text = PLACEHOLDER, hl = entry.hl, hl_sel = entry.hl_sel, width = 2 }
end

function M.pretransmit_all()
  -- Transmit only the tiny core fallback set up front; all other icons transmit
  -- individually on-demand via inline t=d so we never overflow the terminal APC/PTY buffer.
  M.pretransmit({ "_file", "_folder", "_folder_open", "go", "lua", "markdown" })
end

function M.pretransmit(names)
  if not M.supported() or type(names) ~= "table" then
    return
  end
  local sent = false
  for _, name in ipairs(names) do
    local resolved = resolve_svg_name(tostring(name or ""))
    if resolved and not transmitted[resolved] then
      local png_path = find_png(resolved)
      if png_path then
        if transmit(resolved, png_path) then
          sent = true
        end
      end
    end
  end
  if sent then
    schedule_redraw()
  end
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
    if resolved and not find_png(resolved) then
      local png_path = dir .. "/" .. resolved .. ".png"
      local svg_path = icons_dir .. "/" .. resolved .. ".svg"
      if vim.fn.filereadable(svg_path) == 1 then
        convert_async(resolved, svg_path, png_path, nil)
      else
        missing_svg[resolved] = true
      end
    end
  end
end

function M.clear()
  if M.supported() and (next(transmitted) ~= nil or next(dyn_ids) ~= nil) then
    ui_send("\27_Ga=d,d=A,q=2\27\\")
  end
  transmitted = {}
  dyn_ids = {}
  dyn_meta = {}
end

local retransmit_timer = nil
local last_retransmit_ms = 0
local last_activity_ms = 0

function M.retransmit_active(force_mode_redraw)
  if not M.supported() then
    return
  end
  local sent = false
  for _, entry in pairs(transmitted) do
    if entry.png_path and png_ready(entry.png_path) then
      ensure_hl(entry.id)
      local seq = string.format("\27_Ga=T,f=100,t=f,U=1,i=%d,c=2,r=1,q=2;%s\27\\", entry.id, b64(entry.png_path))
      ui_send(seq)
      sent = true
    end
  end
  for id, meta in pairs(dyn_meta) do
    if meta.png_path and vim.fn.filereadable(meta.png_path) == 1 then
      ensure_dyn_hl(id)
      local seq = string.format(
        "\27_Ga=T,f=100,t=f,U=1,i=%d,c=%d,r=%d,q=2;%s\27\\",
        id,
        meta.cols,
        meta.rows,
        b64(meta.png_path)
      )
      ui_send(seq)
      sent = true
    end
  end
  last_retransmit_ms = vim.uv.now()
  if sent then
    if force_mode_redraw then
      vim.schedule(function()
        pcall(vim.cmd, "mode")
        pcall(vim.cmd.redrawtabline)
        pcall(vim.cmd, "redraw!")
      end)
    else
      schedule_redraw()
    end
  end
end

local function schedule_retransmit(force_mode_redraw)
  if not M.supported() then
    return
  end
  if retransmit_timer then
    pcall(function()
      retransmit_timer:stop()
      retransmit_timer:close()
    end)
    retransmit_timer = nil
  end
  local t = vim.uv.new_timer()
  if not t then
    vim.schedule(function()
      M.retransmit_active(force_mode_redraw)
    end)
    return
  end
  retransmit_timer = t
  t:start(60, 0, function()
    if retransmit_timer == t then
      pcall(function()
        t:stop()
        t:close()
      end)
      retransmit_timer = nil
    end
    vim.schedule(function()
      M.retransmit_active(force_mode_redraw)
    end)
  end)
end

local PROBE_ID = 99999
local probe_uploaded = false
local last_probe_ms = 0

local function upload_probe()
  if not M.supported() then
    return
  end
  -- 1x1 transparent RGBA pixel (never displayed; used solely to detect terminal graphics resets without blinking)
  ui_send(string.format("\27_Ga=t,f=32,s=1,v=1,i=%d,q=2;AAAAAA==\27\\", PROBE_ID))
  probe_uploaded = true
end

local function probe_terminal_graphics()
  if not M.supported() then
    return
  end
  if next(transmitted) == nil and next(dyn_meta) == nil then
    return
  end
  local now = vim.uv.now()
  if now - last_probe_ms < 400 then
    return
  end
  last_probe_ms = now
  if not probe_uploaded then
    upload_probe()
    return
  end
  -- q=1: completely silent on OK (zero blink, zero re-upload!), only replies ENOENT if images were cleared
  ui_send(string.format("\27_Ga=p,U=1,i=%d,p=1,c=1,r=1,q=1\27\\", PROBE_ID))
end

local function on_return_activity()
  if not M.supported() then
    return
  end
  local now = vim.uv.now()
  local idle_gap = now - last_activity_ms
  last_activity_ms = now
  if idle_gap >= 1000 then
    probe_terminal_graphics()
  end
end

local group = vim.api.nvim_create_augroup("charm_kitty_graphics", { clear = true })

vim.api.nvim_create_autocmd("UIEnter", {
  group = group,
  callback = function()
    upload_probe()
    M.pretransmit_all()
  end,
})

if util.has_ui() then
  upload_probe()
  M.pretransmit_all()
end

vim.api.nvim_create_autocmd("TermResponse", {
  group = group,
  callback = function(ev)
    local seq = ev and ev.data and ev.data.sequence or ""
    if type(seq) == "string" and seq:find("i=" .. tostring(PROBE_ID), 1, true) and seq:find("ENOENT", 1, true) then
      upload_probe()
      schedule_retransmit(true)
    end
  end,
})

vim.api.nvim_create_autocmd({ "FocusGained", "VimResume", "VimResized" }, {
  group = group,
  callback = function()
    -- On explicit focus/resume, retransmit directly (also handles multiplexers that swallow TermResponse)
    upload_probe()
    schedule_retransmit(true)
  end,
})

vim.api.nvim_create_autocmd({ "CursorMoved", "WinEnter", "BufEnter", "TabEnter" }, {
  group = group,
  callback = on_return_activity,
})

-- Exact multiplexer visibility-transition watcher (tuios / tmux):
-- Polls async every 600ms; does NOTHING while visible (zero blink!) and fires
-- a single one-shot retransmit the instant the user switches back from another
-- workspace, window, or session.
local mux_watcher_started = false
local function start_mux_probe()
  if mux_watcher_started or not M.supported() then
    return
  end
  local in_tuios = (vim.env.TUIOS_ENV and vim.env.TUIOS_ENV ~= "") and vim.fn.executable("tuios") == 1
  local in_tmux = (vim.env.TMUX and vim.env.TMUX ~= "") and vim.fn.executable("tmux") == 1
  if not in_tuios and not in_tmux then
    return
  end
  mux_watcher_started = true

  local was_visible = true
  local busy = false
  local t = vim.uv.new_timer()
  if not t then
    return
  end

  local function on_visibility(visible)
    if visible and not was_visible then
      was_visible = true
      if next(transmitted) ~= nil or next(dyn_meta) ~= nil then
        upload_probe()
        schedule_retransmit(true)
      end
    elseif not visible then
      was_visible = false
    end
  end

  t:start(400, 400, function()
    if busy then
      return
    end
    vim.schedule(function()
      if busy or not M.supported() then
        return
      end
      busy = true
      if in_tuios then
        vim.system({ "tuios", "whoami", "--json" }, { text = true }, function(res)
          vim.schedule(function()
            busy = false
            if res.code ~= 0 or not res.stdout or res.stdout == "" then
              return
            end
            local ok_j, data = pcall(vim.json.decode, res.stdout)
            if not ok_j or type(data) ~= "table" then
              return
            end
            local same_ws = (data.workspace ~= nil and data.workspace == data.current_workspace)
            local focused = (data.focused_window_id == nil) or (data.focused_window_id == data.window_id)
            local session_active = false
            if type(data.clients) == "table" and data.session then
              for _, c in ipairs(data.clients) do
                if type(c) == "table" and c.session == data.session then
                  session_active = true
                  break
                end
              end
            else
              session_active = true
            end
            on_visibility(same_ws and session_active and focused)
          end)
        end)
      elseif in_tmux then
        local args = { "tmux", "display-message" }
        if vim.env.TMUX_PANE and vim.env.TMUX_PANE ~= "" then
          args[#args + 1] = "-t"
          args[#args + 1] = vim.env.TMUX_PANE
        end
        args[#args + 1] = "-p"
        args[#args + 1] = "#{window_active}:#{session_attached}"
        vim.system(args, { text = true }, function(res)
          vim.schedule(function()
            busy = false
            if res.code ~= 0 or not res.stdout then
              return
            end
            local trimmed = vim.trim(res.stdout)
            on_visibility(trimmed == "1:1")
          end)
        end)
      else
        busy = false
      end
    end)
  end)
end

vim.api.nvim_create_autocmd("UIEnter", {
  group = group,
  callback = start_mux_probe,
})
if util.has_ui() then
  start_mux_probe()
end

vim.keymap.set("n", "<C-l>", function()
  M.retransmit_active(true)
  vim.cmd("nohlsearch")
end, { silent = true, desc = "redraw screen and kitty graphics" })

vim.api.nvim_create_user_command("CharmRedrawIcons", function()
  M.retransmit_active(true)
end, {})

vim.api.nvim_create_autocmd("ColorScheme", {
  group = group,
  callback = function()
    for _, id in pairs(name_to_id) do
      ensure_hl(id)
    end
    for id in pairs(dyn_ids) do
      ensure_dyn_hl(id)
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
