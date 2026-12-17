local float = require("charm.ui.float")
local kitty = require("charm.theme.kitty")
local util = require("charm.core.util")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_browser")
local ns_chrome = vim.api.nvim_create_namespace("charm_browser_chrome")
local augroup = vim.api.nvim_create_augroup("charm_browser", { clear = true })

local CELL_PX_W = 9
local CELL_PX_H = 18
local MAX_VIEWPORT_W = 1440
local MAX_VIEWPORT_H = 900
local HOVER_THROTTLE_MS = 50
local SCROLL_COALESCE_MS = 25
local WHEEL_STEP_PX = 260
local KEY_SCROLL_STEP_PX = 180

-- Kitty Unicode Placeholder diacritics (0-based index -> UTF-8 char) used as
-- fallback when charm.theme.kitty does not expose grid_lines().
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
  "\u{20D4}", "\u{20D5}", "\u{20D6}", "\u{20D7}", "\u{20DB}", "\u{20DC}", "\u{20E1}", "\u{20E7}",
  "\u{20E9}", "\u{20F0}", "\u{2CEF}", "\u{2CF0}", "\u{2CF1}", "\u{2DE0}", "\u{2DE1}", "\u{2DE2}",
  "\u{2DE3}", "\u{2DE4}", "\u{2DE5}", "\u{2DE6}", "\u{2DE7}", "\u{2DE8}", "\u{2DE9}", "\u{2DEA}",
  "\u{2DEB}", "\u{2DEC}", "\u{2DED}", "\u{2DEE}", "\u{2DEF}", "\u{2DF0}", "\u{2DF1}", "\u{2DF2}",
  "\u{2DF3}", "\u{2DF4}", "\u{2DF5}", "\u{2DF6}", "\u{2DF7}", "\u{2DF8}", "\u{2DF9}", "\u{2DFA}",
  "\u{2DFB}", "\u{2DFC}", "\u{2DFD}", "\u{2DFE}", "\u{2DFF}", "\u{A66F}", "\u{A67C}", "\u{A67D}",
  "\u{A6F0}", "\u{A6F1}", "\u{A8E0}", "\u{A8E1}", "\u{A8E2}", "\u{A8E3}", "\u{A8E4}", "\u{A8E5}",
  "\u{A8E6}", "\u{A8E7}", "\u{A8E8}", "\u{A8E9}", "\u{A8EA}", "\u{A8EB}", "\u{A8EC}", "\u{A8ED}",
  "\u{A8EE}", "\u{A8EF}", "\u{A8F0}", "\u{A8F1}", "\u{AAB0}", "\u{AAB2}", "\u{AAB3}", "\u{AAB7}",
  "\u{AAB8}", "\u{AABE}", "\u{AABF}", "\u{AAC1}", "\u{FE20}", "\u{FE21}", "\u{FE22}", "\u{FE23}",
  "\u{FE24}", "\u{FE25}", "\u{FE26}", "\u{10A0F}", "\u{10A38}", "\u{1D185}", "\u{1D186}",
  "\u{1D187}", "\u{1D188}", "\u{1D189}", "\u{1D1AA}", "\u{1D1AB}", "\u{1D1AC}", "\u{1D1AD}",
  "\u{1D242}", "\u{1D243}", "\u{1D244}",
}

local fallback_dyn_id = 60000

local function b64_encode(data)
  if vim.base64 and type(vim.base64.encode) == "function" then
    return vim.base64.encode(data)
  end
  local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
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
    out[#out + 1] = chars:sub(c1, c1)
    out[#out + 1] = chars:sub(c2, c2)
    out[#out + 1] = b and chars:sub(c3, c3) or "="
    out[#out + 1] = c and chars:sub(c4, c4) or "="
    i = i + 3
  end
  return table.concat(out)
end

local function ensure_img_hl(id)
  local hl = "CharmKittyDyn" .. tostring(id)
  vim.api.nvim_set_hl(0, hl, { fg = string.format("#%06X", id) })
  return hl
end

local function alloc_image_id()
  if type(kitty.alloc_dynamic_id) == "function" then
    local res = kitty.alloc_dynamic_id()
    if type(res) == "table" and res.id then
      return res.id
    end
    if type(res) == "number" then
      return res
    end
  end
  fallback_dyn_id = fallback_dyn_id + 1
  if fallback_dyn_id > 16777215 then
    fallback_dyn_id = 60000
  end
  return fallback_dyn_id
end

local function transmit_image(id, png_path, cols, rows)
  if type(kitty.transmit_png) == "function" then
    local res = kitty.transmit_png(id, png_path, cols, rows)
    if type(res) == "table" and res.hl then
      return res.hl
    end
    if type(res) == "string" then
      return res
    end
    return ensure_img_hl(id)
  end
  local hl = ensure_img_hl(id)
  if kitty.supported() then
    local seq = string.format(
      "\27_Ga=T,f=100,t=f,U=1,i=%d,c=%d,r=%d,q=2;%s\27\\",
      id,
      cols,
      rows,
      b64_encode(png_path)
    )
    pcall(vim.api.nvim_ui_send, seq)
  end
  return hl
end

local function delete_image(id)
  if not id then
    return
  end
  if type(kitty.delete_image) == "function" then
    pcall(kitty.delete_image, id)
    return
  end
  if kitty.supported() then
    pcall(vim.api.nvim_ui_send, string.format("\27_Ga=d,d=I,i=%d,q=2\27\\", id))
  end
end

local function build_grid_lines(cols, rows)
  if type(kitty.grid_lines) == "function" then
    -- kitty.grid_lines signature is (cols, rows)
    local lines = kitty.grid_lines(cols, rows)
    if type(lines) == "table" and #lines > 0 then
      return lines
    end
  end
  local max_r = math.min(rows, #DIACRITICS)
  local max_c = math.min(cols, #DIACRITICS)
  local tail = max_c > 1 and string.rep("\u{10EEEE}", max_c - 1) or ""
  local col0 = DIACRITICS[1]
  local lines = {}
  for r = 1, max_r do
    lines[r] = "\u{10EEEE}" .. DIACRITICS[r] .. col0 .. tail
  end
  return lines
end

local function notify(msg, level)
  local ok, n = pcall(require, "charm.ui.notify")
  if ok and type(n.push) == "function" then
    n.push(msg, level or "info")
  else
    vim.notify(msg, level == "fail" and vim.log.levels.ERROR or vim.log.levels.INFO)
  end
end

local function driver_dir_path()
  local cfg = vim.fn.stdpath("config")
  local candidate = cfg .. "/tools/browser-cdp"
  if vim.fn.filereadable(candidate .. "/driver.mjs") == 1 then
    return candidate
  end
  local src = debug.getinfo(1, "S").source:sub(2)
  local root = vim.fn.fnamemodify(src, ":h:h:h:h")
  return root .. "/tools/browser-cdp"
end

local function driver_script_path()
  return driver_dir_path() .. "/driver.mjs"
end

local function home_url()
  return "file://" .. driver_dir_path() .. "/home.html"
end

local function url_encode(str)
  return (tostring(str):gsub("([^%w%-_%.~])", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

local function normalize_url(raw)
  local s = vim.trim(tostring(raw or ""))
  if s == "" then
    return home_url()
  end
  if s:match("^https?://") or s:match("^file://") or s:match("^about:") or s:match("^data:") then
    return s
  end
  if not s:find("%s") then
    if s:match("^localhost[:/]?") or s:match("^%d+%.%d+%.%d+%.%d+[:/]?") then
      return "http://" .. s
    end
    if s:find(".", 1, true) then
      return "https://" .. s
    end
  end
  return "https://duckduckgo.com/?q=" .. url_encode(s)
end

-- Browser session state
local state = {
  buf = nil,
  win = nil,
  job = nil,
  term_buf = nil,
  term_win = nil,
  term_bin = nil,
  ready = false,
  loading = false,
  typing = false,
  dark = true,
  url = nil,
  title = "",
  vw = 1280,
  vh = 800,
  grid_cols = 0,
  grid_rows = 0,
  grid_lines_cache = nil,
  grid_rendered = false,
  -- Double-buffered Kitty image IDs
  id_a = nil,
  id_b = nil,
  hl_a = nil,
  hl_b = nil,
  active_slot = nil, -- "a" or "b"
  active_img_id = nil,
  active_img_hl = nil,
  last_png = nil,
  next_cmd_id = 1,
  pending = {},
  stdout_buf = "",
  resize_timer = nil,
  scroll_timer = nil,
  scroll_acc_x = 0,
  scroll_acc_y = 0,
  scroll_last_px = nil,
  scroll_last_py = nil,
  last_hover_ms = 0,
  prev_mousemove = nil,
}

local start_typing

local function valid_buf()
  return state.buf ~= nil and vim.api.nvim_buf_is_valid(state.buf)
end

local function valid_win()
  return state.win ~= nil and vim.api.nvim_win_is_valid(state.win)
end

local function ensure_double_buffer_ids()
  if not state.id_a then
    state.id_a = alloc_image_id()
    state.hl_a = ensure_img_hl(state.id_a)
  end
  if not state.id_b then
    state.id_b = alloc_image_id()
    state.hl_b = ensure_img_hl(state.id_b)
  end
end

local function compute_viewport()
  local win_w = valid_win() and vim.api.nvim_win_get_width(state.win) or math.max(60, vim.o.columns)
  local win_h = valid_win() and vim.api.nvim_win_get_height(state.win) or math.max(20, vim.o.lines - 3)
  local cols = math.max(20, win_w)
  local rows = math.max(6, win_h - 3)
  local vw = math.max(320, math.min(MAX_VIEWPORT_W, cols * CELL_PX_W))
  local vh = math.max(240, math.min(MAX_VIEWPORT_H, rows * CELL_PX_H))
  return cols, rows, vw, vh
end

local HINTS_NORMAL = {
  { "i", "type" },
  { "o/g//", "url/search" },
  { "h", "home" },
  { "l", "links" },
  { "H/L", "back/fwd" },
  { "j/k", "scroll" },
  { "r", "reload" },
  { "d", "dark" },
  { "q", "close" },
}

local HINTS_TYPING = {
  { "TYPE", "direct to page" },
  { "Enter/Tab/BS/Arrows", "forwarded live" },
  { "Esc", "exit typing" },
}

local function render_chrome(status_msg)
  if not valid_buf() then
    return
  end
  local win_w = valid_win() and vim.api.nvim_win_get_width(state.win) or 80
  local rows = state.grid_rows
  if rows <= 0 then
    local _, r = compute_viewport()
    rows = r
  end

  vim.api.nvim_buf_clear_namespace(state.buf, ns_chrome, 0, -1)

  -- Line 0: Crush address bar ` Browser ╱╱╱ <url>` + loading/typing badge
  local prefix = state.typing and "[TYPING] " or (state.loading and "⋯ " or "● ")
  local right_url = prefix .. tostring(state.url or "")
  local max_url = math.max(16, win_w - 16)
  if util.display_width(right_url) > max_url then
    right_url = util.truncate(right_url, max_url)
  end
  local title_chunks = float.title("Browser", win_w, right_url)
  float.render_line_chunks(state.buf, ns_chrome, 0, title_chunks, { priority = 120 })

  -- Line 1: Home button + Page title + viewport dimensions + dark/light + live indicator
  local page_title = state.title ~= "" and state.title or (state.loading and "Loading…" or "New Tab")
  local mode_badge = state.typing and "TYPING (Esc to exit)" or "LIVE"
  local meta = string.format("%s · %d×%d · %s", mode_badge, state.vw, state.vh, state.dark and "dark" or "light")
  local max_title = math.max(10, win_w - util.display_width(meta) - 16)
  if util.display_width(page_title) > max_title then
    page_title = util.truncate(page_title, max_title)
  end
  local sub_chunks = {
    { " ", "Normal" },
    { "[⌂ Home]", "CharmKey" },
    { " ", "Normal" },
    { page_title, "CharmFile" },
    { " · ", "CharmFaint" },
    { meta, state.typing and "DiagnosticWarn" or "CharmDim" },
  }
  float.render_line_chunks(state.buf, ns_chrome, 1, sub_chunks, { priority = 120 })

  -- Optional status overlay when no Kitty frame has arrived yet
  if not (kitty.supported() and state.active_img_hl ~= nil) then
    local mid = 2 + math.floor(rows / 2)
    local msg = status_msg
      or (state.loading and "⋯ Streaming live Chromium headless viewport…"
        or (not kitty.supported()
            and ("Kitty graphics protocol unavailable in this terminal (PNG: " .. tostring(state.last_png or "none") .. ")")
          or "Press 'o' to open a URL"))
    vim.api.nvim_buf_set_extmark(state.buf, ns_chrome, mid, 0, {
      virt_text = { { "  " .. msg, "CharmDim" } },
      virt_text_pos = "overlay",
      priority = 120,
    })
  end

  -- Last line: Crush hints
  local hint_line = 2 + rows
  local line_count = vim.api.nvim_buf_line_count(state.buf)
  if hint_line < line_count then
    local hints = state.typing and HINTS_TYPING or HINTS_NORMAL
    float.render_line_chunks(state.buf, ns_chrome, hint_line, float.hints(hints, win_w), { priority = 120 })
  end
end

local function ensure_grid_buffer(cols, rows, show_kitty)
  if not valid_buf() then
    return nil
  end
  local need_rewrite = (state.grid_cols ~= cols)
    or (state.grid_rows ~= rows)
    or (state.grid_rendered ~= show_kitty)
    or (vim.api.nvim_buf_line_count(state.buf) ~= rows + 3)

  if not need_rewrite then
    return state.grid_lines_cache
  end

  state.grid_cols = cols
  state.grid_rows = rows
  state.grid_rendered = show_kitty

  local grid = show_kitty and build_grid_lines(cols, rows) or nil
  state.grid_lines_cache = grid

  local lines = {}
  lines[1] = ""
  lines[2] = ""
  for r = 1, rows do
    if grid and grid[r] then
      lines[2 + r] = grid[r]
    else
      lines[2 + r] = ""
    end
  end
  lines[2 + rows + 1] = ""

  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false

  return grid
end

local function swap_frame_extmarks(hl, grid)
  if not valid_buf() or not hl or not grid then
    return
  end
  vim.api.nvim_buf_clear_namespace(state.buf, ns, 2, 2 + #grid)
  for r = 1, #grid do
    vim.api.nvim_buf_set_extmark(state.buf, ns, 1 + r, 0, {
      end_col = #grid[r],
      hl_group = hl,
      priority = 110,
    })
  end
end

local function render_buffer(status_msg)
  if not valid_buf() then
    return
  end
  local cols, rows = compute_viewport()
  local show_kitty = kitty.supported() and state.active_img_hl ~= nil
  local grid = ensure_grid_buffer(cols, rows, show_kitty)
  if show_kitty and grid then
    swap_frame_extmarks(state.active_img_hl, grid)
  else
    vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  end
  render_chrome(status_msg)
end

local function apply_live_frame(msg)
  if type(msg) ~= "table" or not valid_buf() then
    return
  end
  if msg.url and msg.url ~= "" then
    state.url = msg.url
  end
  if msg.title ~= nil and msg.title ~= "" then
    state.title = msg.title
  end
  if msg.width then
    state.vw = msg.width
  end
  if msg.height then
    state.vh = msg.height
  end

  if msg.png and vim.fn.filereadable(msg.png) == 1 then
    state.last_png = msg.png
    if kitty.supported() then
      ensure_double_buffer_ids()
      local cols, rows = compute_viewport()
      local next_slot = (state.active_slot == "a") and "b" or "a"
      local next_id = (next_slot == "a") and state.id_a or state.id_b
      local next_hl = transmit_image(next_id, msg.png, cols, rows)

      if next_slot == "a" then
        state.hl_a = next_hl
      else
        state.hl_b = next_hl
      end
      state.active_slot = next_slot
      state.active_img_id = next_id
      state.active_img_hl = next_hl

      local grid = ensure_grid_buffer(cols, rows, true)
      swap_frame_extmarks(next_hl, grid)
      render_chrome()
      if state.typing then
        pcall(vim.cmd, "redraw")
      end
      return
    end
  end

  render_chrome()
end

-- Fire-and-forget fast path for high-frequency GUI input (mousemove, scroll, char, key, click)
local function send_input(payload)
  if not state.job or state.job <= 0 then
    return
  end
  local encoded = vim.json.encode(payload) .. "\n"
  pcall(vim.fn.chansend, state.job, encoded)
end

local function send_cmd(payload, cb, show_loading)
  if not state.job or state.job <= 0 then
    if cb then
      cb({ ok = false, error = "Browser driver not running" })
    end
    return
  end
  local id = state.next_cmd_id
  state.next_cmd_id = id + 1
  payload.id = id
  state.pending[id] = cb or function() end
  if show_loading then
    state.loading = true
    render_chrome()
  end

  local encoded = vim.json.encode(payload) .. "\n"
  local ok = pcall(vim.fn.chansend, state.job, encoded)
  if not ok then
    state.pending[id] = nil
    state.loading = false
    render_chrome("Failed to write to Chromium driver")
  end
end

local function handle_driver_line(line)
  local trimmed = vim.trim(line)
  if trimmed == "" then
    return
  end
  local ok, msg = pcall(vim.json.decode, trimmed)
  if not ok or type(msg) ~= "table" then
    return
  end

  if msg.event == "frame" then
    apply_live_frame(msg)
    return
  end

  if msg.event == "meta" then
    if msg.url and msg.url ~= "" then
      state.url = msg.url
    end
    if msg.title ~= nil then
      state.title = msg.title
    end
    if msg.loading ~= nil then
      state.loading = msg.loading
    end
    render_chrome()
    return
  end

  if msg.event == "focus_input" then
    if not state.typing and valid_buf() and state.job then
      vim.schedule(function()
        if not state.typing and valid_buf() and state.job then
          start_typing()
        end
      end)
    end
    return
  end

  if msg.event == "ready" then
    state.ready = true
    return
  end

  if msg.event == "error" then
    state.loading = false
    notify("Browser: " .. tostring(msg.error or "driver error"), "fail")
    render_buffer("Error: " .. tostring(msg.error or "driver error"))
    return
  end

  if msg.id ~= nil then
    local cb = state.pending[msg.id]
    state.pending[msg.id] = nil
    if msg.ok then
      if msg.url and msg.url ~= "" then
        state.url = msg.url
      end
      if msg.title ~= nil and msg.title ~= "" then
        state.title = msg.title
      end
      if msg.dark ~= nil then
        state.dark = msg.dark
      end
      if cb then
        cb(msg)
      end
    else
      state.loading = false
      notify("Browser: " .. tostring(msg.error or "command failed"), "warn")
      render_chrome()
    end
  end
end

local function restore_mousemove()
  if state.prev_mousemove ~= nil then
    pcall(function()
      vim.o.mousemoveevent = state.prev_mousemove
    end)
    state.prev_mousemove = nil
  end
end

local function stop_driver()
  state.typing = false
  restore_mousemove()

  if state.resize_timer then
    pcall(state.resize_timer.stop, state.resize_timer)
    pcall(state.resize_timer.close, state.resize_timer)
    state.resize_timer = nil
  end
  if state.scroll_timer then
    pcall(state.scroll_timer.stop, state.scroll_timer)
    pcall(state.scroll_timer.close, state.scroll_timer)
    state.scroll_timer = nil
  end
  state.scroll_acc_x = 0
  state.scroll_acc_y = 0
  state.scroll_last_px = nil
  state.scroll_last_py = nil
  if state.job and state.job > 0 then
    pcall(vim.fn.chansend, state.job, '{"id":0,"cmd":"quit"}\n')
    local jid = state.job
    vim.defer_fn(function()
      pcall(vim.fn.jobstop, jid)
    end, 150)
  end
  state.job = nil
  state.ready = false
  state.loading = false
  state.pending = {}
  state.stdout_buf = ""

  if state.id_a then
    delete_image(state.id_a)
    state.id_a = nil
    state.hl_a = nil
  end
  if state.id_b then
    delete_image(state.id_b)
    state.id_b = nil
    state.hl_b = nil
  end
  state.active_slot = nil
  state.active_img_id = nil
  state.active_img_hl = nil
  state.grid_rendered = false
  state.grid_lines_cache = nil
end

local function start_driver()
  if state.job and state.job > 0 then
    return true
  end
  local runtime = util.executable("bun") and "bun" or (util.executable("node") and "node" or nil)
  if not runtime then
    notify("Browser requires 'bun' or 'node' on PATH", "fail")
    return false
  end
  local script = driver_script_path()
  if vim.fn.filereadable(script) == 0 then
    notify("Browser CDP driver missing: " .. script, "fail")
    return false
  end

  state.stdout_buf = ""
  state.ready = false
  local jid = vim.fn.jobstart({ runtime, script }, {
    stdout_buffered = false,
    stderr_buffered = false,
    on_stdout = function(_, data)
      if type(data) ~= "table" then
        return
      end
      for i, chunk in ipairs(data) do
        if i == 1 then
          state.stdout_buf = state.stdout_buf .. chunk
        else
          local line = state.stdout_buf
          state.stdout_buf = chunk
          vim.schedule(function()
            handle_driver_line(line)
          end)
        end
      end
    end,
    on_exit = function(_, code)
      vim.schedule(function()
        if state.job == jid then
          state.job = nil
          state.ready = false
          state.loading = false
          if code ~= 0 and valid_buf() then
            render_buffer("Chromium driver exited (code " .. tostring(code) .. ")")
          end
        end
      end)
    end,
  })

  if jid <= 0 then
    notify("Failed to start browser CDP driver", "fail")
    return false
  end
  state.job = jid
  return true
end

local function navigate(raw_url)
  local url = normalize_url(raw_url)
  state.url = url
  local _, _, vw, vh = compute_viewport()
  state.vw = vw
  state.vh = vh
  send_cmd({ cmd = "navigate", url = url, width = vw, height = vh }, function()
    render_chrome()
  end, true)
end

local function go_home()
  navigate(home_url())
end

local function prompt_url()
  local cur = state.url or ""
  local default_val = (cur == home_url()) and "" or cur
  require("charm.ui.input").ask({
    title = "URL or Search",
    default = default_val,
    placeholder = "Search DuckDuckGo or enter URL (e.g. github.com)...",
  }, function(val)
    if val and vim.trim(val) ~= "" then
      navigate(val)
    end
  end)
end

local function open_links_picker()
  send_cmd({ cmd = "links" }, function(res)
    local links = res.links or {}
    if #links == 0 then
      notify("No visible links on page", "info")
      return
    end
    local items = {}
    for _, l in ipairs(links) do
      local text = (l.text and l.text ~= "") and l.text or l.href
      items[#items + 1] = {
        text = text,
        label = text,
        sub = l.href,
        href = l.href,
      }
    end
    require("charm.ui.picker").open({
      title = "Page Links",
      items = items,
      hints = {
        { "enter", "open" },
        { "esc", "close" },
      },
      on_select = function(item)
        if item and item.href then
          navigate(item.href)
        end
      end,
    })
  end, false)
end

-- Convert Neovim mouse position (visual wincol/winrow, NOT byte column) to viewport pixel (px, py).
-- Viewport starts at winrow = 3 (after line 0 address bar & line 1 title bar) and ends at winrow = 2 + grid_rows.
local function mouse_to_px(pos)
  pos = pos or vim.fn.getmousepos()
  if not pos or pos.winid ~= state.win then
    return nil, nil, pos
  end
  local winrow = pos.winrow or 0
  local wincol = pos.wincol or 0
  if state.grid_rows <= 0 or state.grid_cols <= 0 then
    return nil, nil, pos
  end
  if winrow < 3 or winrow > 2 + state.grid_rows or wincol < 1 or wincol > state.grid_cols then
    return nil, nil, pos
  end
  local px = math.floor(((wincol - 1) / math.max(1, state.grid_cols)) * state.vw)
  local py = math.floor(((winrow - 3) / math.max(1, state.grid_rows)) * state.vh)
  return px, py, pos
end

local function handle_mouse_move()
  local now = vim.uv.now()
  if now - state.last_hover_ms < HOVER_THROTTLE_MS then
    return
  end
  local px, py = mouse_to_px(vim.fn.getmousepos())
  if not px then
    return
  end
  state.last_hover_ms = now
  send_input({ cmd = "mousemove", x = px, y = py })
end

local function handle_mouse_down(button)
  local pos = vim.fn.getmousepos()
  if pos and pos.winid == state.win and button == "left" then
    if pos.winrow == 1 then
      prompt_url()
      return
    end
    if pos.winrow == 2 and (pos.wincol or 0) >= 2 and (pos.wincol or 0) <= 10 then
      go_home()
      return
    end
  end
  local px, py = mouse_to_px(pos)
  if not px then
    return
  end
  send_input({ cmd = "mousedown", x = px, y = py, button = button })
end

local function handle_mouse_drag()
  local now = vim.uv.now()
  if now - state.last_hover_ms < 25 then
    return
  end
  local px, py = mouse_to_px(vim.fn.getmousepos())
  if not px then
    return
  end
  state.last_hover_ms = now
  send_input({ cmd = "mousemove", x = px, y = py })
end

local function handle_mouse_up(button)
  local px, py = mouse_to_px(vim.fn.getmousepos())
  if not px then
    return
  end
  send_input({ cmd = "mouseup", x = px, y = py, button = button })
end

local function flush_wheel_scroll()
  local dx = state.scroll_acc_x
  local dy = state.scroll_acc_y
  local px = state.scroll_last_px
  local py = state.scroll_last_py
  state.scroll_acc_x = 0
  state.scroll_acc_y = 0
  state.scroll_last_px = nil
  state.scroll_last_py = nil
  if dx == 0 and dy == 0 then
    return
  end
  send_input({
    cmd = "scroll",
    x = px or math.floor(state.vw / 2),
    y = py or math.floor(state.vh / 2),
    deltaX = dx,
    deltaY = dy,
  })
end

local function handle_wheel(delta_x, delta_y)
  local px, py = mouse_to_px(vim.fn.getmousepos())
  state.scroll_acc_x = state.scroll_acc_x + delta_x
  state.scroll_acc_y = state.scroll_acc_y + delta_y
  if px and py then
    state.scroll_last_px = px
    state.scroll_last_py = py
  end
  if state.scroll_timer then
    return
  end
  local timer = vim.uv.new_timer()
  state.scroll_timer = timer
  timer:start(SCROLL_COALESCE_MS, 0, function()
    vim.schedule(function()
      if state.scroll_timer == timer then
        pcall(timer.stop, timer)
        pcall(timer.close, timer)
        state.scroll_timer = nil
      end
      flush_wheel_scroll()
    end)
  end)
end

-- Special key lookup table for direct interactive typing mode
local SPECIAL_KEYS = nil
local function get_special_keys()
  if SPECIAL_KEYS then
    return SPECIAL_KEYS
  end
  local tc = function(s)
    return vim.api.nvim_replace_termcodes(s, true, false, true)
  end
  SPECIAL_KEYS = {
    [tc("<Esc>")] = "EXIT",
    [tc("<CR>")] = "Enter",
    [tc("<NL>")] = "Enter",
    [tc("<BS>")] = "Backspace",
    [tc("<C-h>")] = "Backspace",
    [tc("<Del>")] = "Delete",
    [tc("<Tab>")] = "Tab",
    [tc("<Up>")] = "ArrowUp",
    [tc("<Down>")] = "ArrowDown",
    [tc("<Left>")] = "ArrowLeft",
    [tc("<Right>")] = "ArrowRight",
    [tc("<PageUp>")] = "PageUp",
    [tc("<PageDown>")] = "PageDown",
    [tc("<Home>")] = "Home",
    [tc("<End>")] = "End",
    [" "] = "Space",
  }
  return SPECIAL_KEYS
end

start_typing = function()
  if state.typing or not state.job then
    return
  end
  state.typing = true
  render_chrome()
  pcall(vim.cmd, "redraw")

  local specials = get_special_keys()
  local ok_loop = pcall(function()
    while state.typing and valid_buf() and state.job do
      local ch = vim.fn.getcharstr()
      if not ch or ch == "" then
        break
      end
      local mapped = specials[ch]
      if mapped == "EXIT" then
        break
      elseif mapped then
        send_input({ cmd = "key", key = mapped })
      elseif ch:byte(1) >= 32 and ch:byte(1) ~= 128 then
        send_input({ cmd = "char", text = ch })
      end
    end
  end)

  state.typing = false
  if valid_buf() then
    render_chrome()
    if ok_loop then
      pcall(vim.cmd, "redraw")
    end
  end
end

local function schedule_resize()
  if not valid_buf() or not valid_win() or not state.job then
    return
  end
  if state.resize_timer then
    pcall(state.resize_timer.stop, state.resize_timer)
    pcall(state.resize_timer.close, state.resize_timer)
    state.resize_timer = nil
  end
  local timer = vim.uv.new_timer()
  state.resize_timer = timer
  timer:start(120, 0, function()
    vim.schedule(function()
      if state.resize_timer == timer then
        pcall(timer.stop, timer)
        pcall(timer.close, timer)
        state.resize_timer = nil
      end
      if not valid_buf() or not valid_win() or not state.job then
        return
      end
      local _, _, vw, vh = compute_viewport()
      if vw ~= state.vw or vh ~= state.vh then
        state.vw = vw
        state.vh = vh
        send_cmd({ cmd = "resize", width = vw, height = vh }, function()
          render_buffer()
        end, false)
      else
        render_buffer()
      end
    end)
  end)
end

local function bind_keymaps(buf)
  local opts = { buffer = buf, silent = true, nowait = true }

  -- Direct interactive typing mode
  vim.keymap.set("n", "i", start_typing, opts)

  -- Navigation & prompts
  vim.keymap.set("n", "o", prompt_url, opts)
  vim.keymap.set("n", "g", prompt_url, opts)
  vim.keymap.set("n", "/", prompt_url, opts)
  vim.keymap.set("n", "h", go_home, opts)
  vim.keymap.set("n", "l", open_links_picker, opts)
  vim.keymap.set("n", "H", function()
    send_cmd({ cmd = "back" }, nil, true)
  end, opts)
  vim.keymap.set("n", "L", function()
    send_cmd({ cmd = "forward" }, nil, true)
  end, opts)
  vim.keymap.set("n", "r", function()
    send_cmd({ cmd = "reload" }, nil, true)
  end, opts)
  vim.keymap.set("n", "d", function()
    state.dark = not state.dark
    send_cmd({ cmd = "dark", enabled = state.dark }, function()
      render_chrome()
    end, false)
  end, opts)
  vim.keymap.set("n", "O", function()
    if state.url and state.url ~= "" and type(vim.ui.open) == "function" then
      vim.ui.open(state.url)
      notify("Opened in external browser", "info")
    end
  end, opts)
  vim.keymap.set("n", "q", M.close, opts)

  -- Smooth keyboard scrolling
  vim.keymap.set("n", "j", function()
    send_input({ cmd = "scroll", deltaY = KEY_SCROLL_STEP_PX })
  end, opts)
  vim.keymap.set("n", "k", function()
    send_input({ cmd = "scroll", deltaY = -KEY_SCROLL_STEP_PX })
  end, opts)
  vim.keymap.set("n", "<PageDown>", function()
    send_input({ cmd = "scroll", deltaY = math.floor(state.vh * 0.85) })
  end, opts)
  vim.keymap.set("n", "<PageUp>", function()
    send_input({ cmd = "scroll", deltaY = -math.floor(state.vh * 0.85) })
  end, opts)
  vim.keymap.set("n", "<C-d>", function()
    send_input({ cmd = "scroll", deltaY = math.floor(state.vh * 0.6) })
  end, opts)
  vim.keymap.set("n", "<C-u>", function()
    send_input({ cmd = "scroll", deltaY = -math.floor(state.vh * 0.6) })
  end, opts)

  -- Real-time mouse hover, click, drag, and wheel scroll
  vim.keymap.set("n", "<MouseMove>", handle_mouse_move, opts)
  vim.keymap.set("n", "<LeftMouse>", function()
    handle_mouse_down("left")
  end, opts)
  vim.keymap.set("n", "<LeftDrag>", handle_mouse_drag, opts)
  vim.keymap.set("n", "<LeftRelease>", function()
    handle_mouse_up("left")
  end, opts)
  vim.keymap.set("n", "<RightMouse>", function()
    handle_mouse_down("right")
  end, opts)
  vim.keymap.set("n", "<RightRelease>", function()
    handle_mouse_up("right")
  end, opts)
  vim.keymap.set("n", "<MiddleMouse>", function()
    handle_mouse_down("middle")
  end, opts)
  vim.keymap.set("n", "<MiddleRelease>", function()
    handle_mouse_up("middle")
  end, opts)
  vim.keymap.set("n", "<ScrollWheelDown>", function()
    handle_wheel(0, WHEEL_STEP_PX)
  end, opts)
  vim.keymap.set("n", "<ScrollWheelUp>", function()
    handle_wheel(0, -WHEEL_STEP_PX)
  end, opts)
  vim.keymap.set("n", "<ScrollWheelRight>", function()
    handle_wheel(WHEEL_STEP_PX, 0)
  end, opts)
  vim.keymap.set("n", "<ScrollWheelLeft>", function()
    handle_wheel(-WHEEL_STEP_PX, 0)
  end, opts)

  -- Direct page keys in Normal mode
  vim.keymap.set("n", "<CR>", function()
    send_input({ cmd = "key", key = "Enter" })
  end, opts)
  vim.keymap.set("n", "<BS>", function()
    send_input({ cmd = "key", key = "Backspace" })
  end, opts)
  vim.keymap.set("n", "<Tab>", function()
    send_input({ cmd = "key", key = "Tab" })
  end, opts)
  vim.keymap.set("n", "<Esc>", function()
    send_input({ cmd = "key", key = "Escape" })
  end, opts)
  vim.keymap.set("n", "<Up>", function()
    send_input({ cmd = "key", key = "ArrowUp" })
  end, opts)
  vim.keymap.set("n", "<Down>", function()
    send_input({ cmd = "key", key = "ArrowDown" })
  end, opts)
  vim.keymap.set("n", "<Left>", function()
    send_input({ cmd = "key", key = "ArrowLeft" })
  end, opts)
  vim.keymap.set("n", "<Right>", function()
    send_input({ cmd = "key", key = "ArrowRight" })
  end, opts)
end

local function configure_window(win)
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].cursorline = false
  vim.wo[win].wrap = false
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].list = false
  vim.wo[win].spell = false
end

local function ensure_buffer()
  if valid_buf() then
    if valid_win() then
      vim.api.nvim_set_current_win(state.win)
    else
      vim.api.nvim_set_current_buf(state.buf)
      state.win = vim.api.nvim_get_current_win()
    end
    configure_window(state.win)
    return state.buf
  end

  local buf = vim.api.nvim_create_buf(true, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "charm_browser"
  vim.bo[buf].modifiable = false
  pcall(vim.api.nvim_buf_set_name, buf, "charm://browser")

  vim.api.nvim_set_current_buf(buf)
  local win = vim.api.nvim_get_current_win()
  configure_window(win)

  state.buf = buf
  state.win = win
  bind_keymaps(buf)

  -- Enable real-time <MouseMove> while inside the browser buffer
  vim.api.nvim_create_autocmd("BufEnter", {
    group = augroup,
    buffer = buf,
    callback = function()
      if state.prev_mousemove == nil then
        state.prev_mousemove = vim.o.mousemoveevent
      end
      pcall(function()
        vim.o.mousemoveevent = true
      end)
    end,
  })

  vim.api.nvim_create_autocmd("BufLeave", {
    group = augroup,
    buffer = buf,
    callback = restore_mousemove,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = augroup,
    buffer = buf,
    once = true,
    callback = function()
      stop_driver()
      state.buf = nil
      state.win = nil
    end,
  })

  if state.prev_mousemove == nil then
    state.prev_mousemove = vim.o.mousemoveevent
  end
  pcall(function()
    vim.o.mousemoveevent = true
  end)

  return buf
end

-- Detect optional external terminal GUI browsers (`awrit` / `carbonyl`) on PATH
local function detect_external_term_browser()
  if util.executable("awrit") then
    return "awrit"
  end
  if util.executable("carbonyl") then
    return "carbonyl"
  end
  return nil
end

local function open_external_term_browser(bin, url)
  if state.term_buf and vim.api.nvim_buf_is_valid(state.term_buf) then
    pcall(vim.api.nvim_buf_delete, state.term_buf, { force = true })
  end
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(buf)
  local win = vim.api.nvim_get_current_win()
  configure_window(win)
  state.term_buf = buf
  state.term_win = win
  state.term_bin = bin

  local cmd = { bin, url }
  vim.fn.termopen(cmd, {
    on_exit = function()
      vim.schedule(function()
        if state.term_buf == buf and vim.api.nvim_buf_is_valid(buf) then
          pcall(vim.api.nvim_buf_delete, buf, { force = true })
        end
        state.term_buf = nil
        state.term_win = nil
        state.term_bin = nil
      end)
    end,
  })
  vim.cmd("startinsert")
end

-- M.open(url, opts):
--   opts.backend = "auto" (default: uses awrit/carbonyl if installed, else built-in live CDP Kitty browser)
--                  or "cdp" (force built-in live CDP Kitty browser)
--                  or "awrit" / "carbonyl"
function M.open(url, opts)
  opts = type(opts) == "table" and opts or {}
  local target
  if type(url) == "string" and vim.trim(url) ~= "" then
    target = url
  else
    target = home_url()
  end
  local normalized = normalize_url(target)

  local backend = opts.backend or "auto"
  if backend == "auto" then
    local ext = detect_external_term_browser()
    if ext then
      state.url = normalized
      open_external_term_browser(ext, normalized)
      return
    end
  elseif (backend == "awrit" or backend == "carbonyl") and util.executable(backend) then
    state.url = normalized
    open_external_term_browser(backend, normalized)
    return
  end

  ensure_buffer()
  state.url = normalized
  state.loading = true
  render_buffer("⋯ Starting live Chromium headless stream…")

  if not start_driver() then
    state.loading = false
    render_buffer("Chromium browser unavailable (install bun/node + google-chrome/brave)")
    return
  end

  navigate(state.url)
end

function M.close()
  stop_driver()
  local buf = state.buf
  state.buf = nil
  state.win = nil
  if buf and vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  if state.term_buf and vim.api.nvim_buf_is_valid(state.term_buf) then
    pcall(vim.api.nvim_buf_delete, state.term_buf, { force = true })
    state.term_buf = nil
    state.term_win = nil
    state.term_bin = nil
  end
end

function M.setup()
  vim.api.nvim_clear_autocmds({ group = augroup })

  vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
    group = augroup,
    callback = function()
      if valid_buf() and valid_win() then
        schedule_resize()
      end
    end,
  })

  vim.api.nvim_create_autocmd("ColorScheme", {
    group = augroup,
    callback = function()
      if state.id_a then
        state.hl_a = ensure_img_hl(state.id_a)
      end
      if state.id_b then
        state.hl_b = ensure_img_hl(state.id_b)
      end
      if state.active_slot == "a" then
        state.active_img_hl = state.hl_a
      elseif state.active_slot == "b" then
        state.active_img_hl = state.hl_b
      end
      if valid_buf() then
        render_buffer()
      end
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = augroup,
    callback = function()
      stop_driver()
    end,
  })
end

return M
