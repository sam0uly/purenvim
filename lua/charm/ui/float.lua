local util = require("charm.core.util")

local M = {}

local chrome_ns = vim.api.nvim_create_namespace("charm_float_chrome")
local hl_group = vim.api.nvim_create_augroup("charm_float_hl", { clear = true })
local linked_frames = {}

function M.ensure_match_hl()
  local ok_file, file_hl = pcall(vim.api.nvim_get_hl, 0, { name = "CharmFile", link = false })
  local ok_sel, sel_hl = pcall(vim.api.nvim_get_hl, 0, { name = "CharmSelect", link = false })
  local file_fg = (ok_file and file_hl and file_hl.fg) or 0xECEBF0
  local sel_fg = (ok_sel and sel_hl and sel_hl.fg) or 0xFFFAF1
  local sel_bg = (ok_sel and sel_hl and sel_hl.bg) or 0x6B50FF

  vim.api.nvim_set_hl(0, "CharmPickerMatch", { fg = file_fg, underline = true })
  vim.api.nvim_set_hl(0, "CharmPickerMatchSel", { fg = sel_fg, bg = sel_bg, underline = true })
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = hl_group,
  callback = function()
    M.ensure_match_hl()
  end,
})

function M.winhl()
  return table.concat({
    "Normal:CharmFloat",
    "NormalFloat:CharmFloat",
    "FloatBorder:FloatBorder",
    "FloatTitle:CharmPrimary",
    "FloatFooter:CharmFooter",
    "CursorLine:CursorLine",
    "EndOfBuffer:CharmFloat",
  }, ",")
end

function M.title(text, width, right_info)
  local w = math.max(10, width or 48)
  local label = tostring(text or "")
  local info = (right_info and right_info ~= "") and tostring(right_info) or ""

  local rw = info ~= "" and (util.display_width(info) + 2) or 1
  if info ~= "" and rw + 6 >= w then
    info = ""
    rw = 1
  end

  local max_label = math.max(1, w - rw - 3)
  if util.display_width(label) > max_label then
    label = util.truncate(label, max_label)
  end

  local tw = util.display_width(label) + 2
  local n = math.max(0, w - tw - rw)

  local chunks = {
    { " ", "CharmFloat" },
    { label, "CharmPrimary" },
    { " ", "CharmFloat" },
  }

  for i = 0, n - 1 do
    local idx = n > 1 and math.floor(i * 11 / (n - 1)) or 0
    chunks[#chunks + 1] = { "╱", "CharmSlash" .. idx }
  end

  if info ~= "" then
    chunks[#chunks + 1] = { " " .. info .. " ", "CharmDim" }
  else
    chunks[#chunks + 1] = { " ", "CharmFloat" }
  end

  return chunks
end

function M.hints(pairs, width)
  local chunks = { { " ", "CharmFloat" } }
  local used = 1
  local limit = width and math.max(8, width - 1) or nil

  for i, pair in ipairs(pairs or {}) do
    local key = tostring(pair[1] or "")
    local desc = tostring(pair[2] or "")
    local sep_w = i > 1 and 3 or 0
    local item_w = sep_w + util.display_width(key) + 1 + util.display_width(desc)
    if limit and i > 1 and used + item_w > limit then
      break
    end
    if i > 1 then
      chunks[#chunks + 1] = { " • ", "CharmSep" }
    end
    chunks[#chunks + 1] = { key, "CharmHintKey" }
    chunks[#chunks + 1] = { " " .. desc, "CharmHintDesc" }
    used = used + item_w
  end

  return chunks
end

function M.scrollbar_thumb(total, visible, offset)
  if not total or not visible or total <= visible or visible <= 0 then
    return nil, nil
  end
  local thumb_h = math.max(1, math.floor(visible * visible / total + 0.5))
  thumb_h = math.min(visible, thumb_h)
  local max_off = math.max(1, total - visible)
  local ratio = math.max(0, math.min(1, ((offset or 1) - 1) / max_off))
  local thumb_start = 1 + math.floor(ratio * (visible - thumb_h) + 0.5)
  local thumb_end = math.min(visible, thumb_start + thumb_h - 1)
  return thumb_start, thumb_end
end

function M.render_line_chunks(buf, ns, row0, chunks, opts)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local line_count = vim.api.nvim_buf_line_count(buf)
  if row0 < 0 or row0 >= line_count then
    return nil
  end
  opts = opts or {}
  local ext = {
    virt_text = chunks or {},
    virt_text_pos = "overlay",
    priority = opts.priority or 100,
  }
  if opts.line_hl_group then
    ext.line_hl_group = opts.line_hl_group
    ext.hl_eol = opts.hl_eol ~= false
  end
  return vim.api.nvim_buf_set_extmark(buf, ns, row0, 0, ext)
end

function M.apply_chrome(buf, opts)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  opts = opts or {}
  vim.api.nvim_buf_clear_namespace(buf, chrome_ns, 0, -1)

  local w = opts.width or 48
  local line_count = math.max(1, vim.api.nvim_buf_line_count(buf))

  if opts.title and opts.title ~= "" then
    M.render_line_chunks(buf, chrome_ns, 0, M.title(opts.title, w, opts.title_info), {
      priority = 100,
    })
  end

  if opts.hints and #opts.hints > 0 then
    M.render_line_chunks(buf, chrome_ns, line_count - 1, M.hints(opts.hints, w), {
      priority = 100,
    })
  end
end

function M.place(width, height)
  width = math.max(20, math.min(width, vim.o.columns - 6))
  height = math.max(1, math.min(height, vim.o.lines - 6))
  local row = math.max(0, math.floor((vim.o.lines - (height + 2)) / 2))
  local col = math.max(0, math.floor((vim.o.columns - (width + 2)) / 2))
  return row, col, width, height
end

local scrim_win = nil
local scrim_count = 0
local scrim_group = vim.api.nvim_create_augroup("charm_float_scrim", { clear = true })

vim.api.nvim_create_autocmd("VimResized", {
  group = scrim_group,
  callback = function()
    if scrim_win and vim.api.nvim_win_is_valid(scrim_win) then
      pcall(vim.api.nvim_win_set_config, scrim_win, {
        relative = "editor",
        row = 0,
        col = 0,
        width = math.max(1, vim.o.columns),
        height = math.max(1, vim.o.lines),
      })
    end
  end,
})

function M.scrim_push()
  if not util.has_ui() then
    return
  end
  scrim_count = scrim_count + 1
  if scrim_win and vim.api.nvim_win_is_valid(scrim_win) then
    return
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  local ok, win = pcall(vim.api.nvim_open_win, buf, false, {
    relative = "editor",
    row = 0,
    col = 0,
    width = math.max(1, vim.o.columns),
    height = math.max(1, vim.o.lines),
    style = "minimal",
    focusable = false,
    zindex = 30,
    border = "none",
    noautocmd = true,
  })
  if not ok then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    scrim_count = math.max(0, scrim_count - 1)
    return
  end
  scrim_win = win
  vim.wo[win].winhighlight = "Normal:CharmScrim"
  vim.wo[win].winblend = 28
end

function M.scrim_pop()
  scrim_count = math.max(0, scrim_count - 1)
  if scrim_count > 0 then
    return
  end
  if scrim_win and vim.api.nvim_win_is_valid(scrim_win) then
    pcall(vim.api.nvim_win_close, scrim_win, true)
  end
  scrim_win = nil
end

function M.open(opts)
  opts = opts or {}
  M.ensure_match_hl()

  local lines = opts.lines or { "" }
  local use_chrome = opts.chrome ~= false
  local has_title = use_chrome and opts.title ~= nil and opts.title ~= ""
  local has_hints = use_chrome and opts.hints ~= nil and #opts.hints > 0
  local top_chrome = has_title and 2 or 0
  local bot_chrome = has_hints and 2 or 0
  local chrome_h = top_chrome + bot_chrome

  local width = opts.width or math.min(72, vim.o.columns - 6)
  local base_h = opts.height or math.max(1, math.min(#lines, 18))
  local height = base_h + chrome_h
  local row, col, w, h = M.place(width, height)
  if opts.row then
    row = opts.row
  end
  if opts.col then
    col = opts.col
  end

  local buf = opts.buf or vim.api.nvim_create_buf(false, true)
  if not opts.keep_buftype then
    vim.bo[buf].buftype = "nofile"
  end
  vim.bo[buf].bufhidden = opts.bufhidden or "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = opts.filetype or "charm_float"
  if opts.lines then
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = opts.modifiable == true
  end

  local enter = opts.enter ~= false
  local border = opts.border or "rounded"
  local zindex = opts.zindex or 50

  if use_chrome and (has_title or has_hints) then
    local frame_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[frame_buf].buftype = "nofile"
    vim.bo[frame_buf].bufhidden = "wipe"
    vim.bo[frame_buf].swapfile = false
    vim.bo[frame_buf].filetype = "charm_float_frame"

    local frame_lines = {}
    for i = 1, h do
      frame_lines[i] = ""
    end
    vim.bo[frame_buf].modifiable = true
    vim.api.nvim_buf_set_lines(frame_buf, 0, -1, false, frame_lines)
    vim.bo[frame_buf].modifiable = false

    local ok_f, frame_win = pcall(vim.api.nvim_open_win, frame_buf, false, {
      relative = opts.relative or "editor",
      row = row,
      col = col,
      width = w,
      height = h,
      style = "minimal",
      border = border,
      zindex = zindex,
      focusable = false,
    })
    if not ok_f then
      pcall(vim.api.nvim_buf_delete, frame_buf, { force = true })
      if not opts.buf then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
      return nil, nil
    end

    vim.wo[frame_win].winhighlight = opts.winhighlight or M.winhl()
    vim.wo[frame_win].wrap = false
    vim.wo[frame_win].cursorline = false
    vim.wo[frame_win].sidescrolloff = 0

    M.apply_chrome(frame_buf, {
      title = has_title and opts.title or nil,
      title_info = opts.title_info,
      hints = has_hints and opts.hints or nil,
      width = w,
    })

    local border_off = border == "none" and 0 or 1
    local inner_h = math.max(1, h - chrome_h)
    local ok, win = pcall(vim.api.nvim_open_win, buf, enter, {
      relative = opts.relative or "editor",
      row = row + border_off + top_chrome,
      col = col + border_off,
      width = w,
      height = inner_h,
      style = "minimal",
      border = "none",
      zindex = zindex + 1,
      focusable = opts.focusable ~= false,
    })
    if not ok then
      pcall(vim.api.nvim_win_close, frame_win, true)
      if not opts.buf then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
      return nil, nil
    end

    vim.wo[win].winhighlight = opts.winhighlight or M.winhl()
    vim.wo[win].wrap = opts.wrap == true
    vim.wo[win].cursorline = opts.cursorline == true
    vim.wo[win].sidescrolloff = 0

    linked_frames[win] = frame_win
    linked_frames[frame_win] = win

    local popped = false
    local function pop_scrim()
      if opts.scrim and not popped then
        popped = true
        M.scrim_pop()
      end
    end
    if opts.scrim then
      M.scrim_push()
    end

    vim.api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(win),
      once = true,
      callback = function()
        linked_frames[win] = nil
        linked_frames[frame_win] = nil
        pop_scrim()
        if vim.api.nvim_win_is_valid(frame_win) then
          pcall(vim.api.nvim_win_close, frame_win, true)
        end
      end,
    })
    vim.api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(frame_win),
      once = true,
      callback = function()
        linked_frames[win] = nil
        linked_frames[frame_win] = nil
        pop_scrim()
        if vim.api.nvim_win_is_valid(win) then
          pcall(vim.api.nvim_win_close, win, true)
        end
      end,
    })

    return buf, win
  end

  local config = {
    relative = opts.relative or "editor",
    row = row,
    col = col,
    width = w,
    height = h,
    style = "minimal",
    border = border,
    zindex = zindex,
    focusable = opts.focusable ~= false,
  }

  local ok, win = pcall(vim.api.nvim_open_win, buf, enter, config)
  if not ok then
    if not opts.buf then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    return nil, nil
  end

  vim.wo[win].winhighlight = opts.winhighlight or M.winhl()
  vim.wo[win].wrap = opts.wrap == true
  vim.wo[win].cursorline = opts.cursorline == true
  vim.wo[win].sidescrolloff = 0

  if opts.scrim then
    M.scrim_push()
    local popped = false
    vim.api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(win),
      once = true,
      callback = function()
        if not popped then
          popped = true
          M.scrim_pop()
        end
      end,
    })
  end

  return buf, win
end

function M.close(win)
  if not win then
    return
  end
  local peer = linked_frames[win]
  linked_frames[win] = nil
  if peer then
    linked_frames[peer] = nil
  end
  if vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_win_close, win, true)
  end
  if peer and vim.api.nvim_win_is_valid(peer) then
    pcall(vim.api.nvim_win_close, peer, true)
  end
end

return M
