local kitty = require("charm.theme.kitty")
local util = require("charm.core.util")

local M = {}

local IMAGE_EXTS = {
  png = true,
  jpg = true,
  jpeg = true,
  webp = true,
  svg = true,
  bmp = true,
  ico = true,
  avif = true,
  tiff = true,
  tif = true,
}

local GIF_EXTS = {
  gif = true,
}

local VIDEO_EXTS = {
  mp4 = true,
  webm = true,
  mkv = true,
  mov = true,
  avi = true,
  m4v = true,
}

local ALL_PATTERNS = {
  "*.png", "*.jpg", "*.jpeg", "*.webp", "*.svg", "*.bmp", "*.ico", "*.avif", "*.tiff", "*.tif",
  "*.gif",
  "*.mp4", "*.webm", "*.mkv", "*.mov", "*.avi", "*.m4v",
}

local MAX_GIF_FRAMES = 60
local VIDEO_FPS = 8
local VIDEO_CLIP_SEC = 15
local CELL_ASPECT = 0.5 -- terminal cell width / height (~1:2)
local CELL_PX_W = 10
local CELL_PX_H = 20

local ns_ui = vim.api.nvim_create_namespace("charm_media_ui")
local ns_grid = vim.api.nvim_create_namespace("charm_media_grid")
local group = vim.api.nvim_create_augroup("charm_media", { clear = true })

local sessions = {} -- [buf] = state table

local function media_kind(path)
  local ext = (vim.fn.fnamemodify(path, ":e") or ""):lower()
  if IMAGE_EXTS[ext] then
    return "image"
  elseif GIF_EXTS[ext] then
    return "gif"
  elseif VIDEO_EXTS[ext] then
    return "video"
  end
  return nil
end

local function format_bytes(bytes)
  bytes = tonumber(bytes) or 0
  if bytes < 1024 then
    return string.format("%d B", bytes)
  elseif bytes < 1024 * 1024 then
    return string.format("%.1f KB", bytes / 1024)
  elseif bytes < 1024 * 1024 * 1024 then
    return string.format("%.1f MB", bytes / (1024 * 1024))
  end
  return string.format("%.2f GB", bytes / (1024 * 1024 * 1024))
end

local function format_time(sec)
  sec = math.max(0, math.floor(tonumber(sec) or 0))
  local m = math.floor(sec / 60)
  local s = sec % 60
  return string.format("%d:%02d", m, s)
end

local function file_size(path)
  local st = vim.uv.fs_stat(path)
  return st and st.size or 0
end

local function get_win_dims(buf)
  local wins = vim.fn.win_findbuf(buf)
  local win = wins and wins[1]
  if win and vim.api.nvim_win_is_valid(win) then
    return vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win), win
  end
  return math.max(40, vim.o.columns), math.max(16, vim.o.lines - 3), nil
end

local function compute_grid(img_w, img_h, win_w, win_h, zoom)
  img_w = math.max(1, tonumber(img_w) or 640)
  img_h = math.max(1, tonumber(img_h) or 480)
  zoom = math.max(0.2, math.min(3.0, tonumber(zoom) or 1.0))

  -- Leave margins for header (2 lines), footer (2 lines), and horizontal breathing room
  local max_cols = math.max(10, win_w - 4)
  local max_rows = math.max(5, win_h - 6)
  local max_diacritics = #kitty.DIACRITICS
  if max_rows > max_diacritics then
    max_rows = max_diacritics
  end

  local base_cols = math.floor(max_cols * math.min(zoom, 1.0) + 0.5)
  local base_rows = math.floor(max_rows * math.min(zoom, 1.0) + 0.5)
  if zoom > 1.0 then
    base_cols = math.min(max_cols, math.floor(max_cols * zoom + 0.5))
    base_rows = math.min(max_rows, math.floor(max_rows * zoom + 0.5))
  end

  -- Visual aspect ratio in terminal cells: (cols * CELL_ASPECT) / rows == img_w / img_h
  -- => cols / rows == (img_w / img_h) / CELL_ASPECT
  local cell_ratio = (img_w / img_h) / CELL_ASPECT

  local cols = base_cols
  local rows = math.floor(cols / cell_ratio + 0.5)
  if rows > base_rows then
    rows = base_rows
    cols = math.floor(rows * cell_ratio + 0.5)
  end

  cols = math.max(2, math.min(max_cols, cols))
  rows = math.max(1, math.min(max_rows, rows))

  local px_w = math.max(64, math.min(2400, cols * CELL_PX_W))
  local px_h = math.max(64, math.min(2400, rows * CELL_PX_H))
  local pad_left = math.max(0, math.floor((win_w - cols) / 2))

  return cols, rows, px_w, px_h, pad_left
end

local function make_tmp_dir(prefix)
  local base = vim.fn.tempname()
  local dir = base .. "_" .. (prefix or "charm_media")
  vim.fn.mkdir(dir, "p")
  return dir
end

local function stop_timer(st)
  if st and st.timer then
    pcall(function()
      st.timer:stop()
      if not st.timer:is_closing() then
        st.timer:close()
      end
    end)
    st.timer = nil
  end
end

local function clear_images(st)
  if not st or not st.img_ids then
    return
  end
  for _, id in ipairs(st.img_ids) do
    kitty.delete_image(id)
  end
  st.img_ids = {}
  st.frames = {}
end

local function clean_tmp(st)
  if not st then
    return
  end
  if st.tmp_dirs then
    for _, dir in ipairs(st.tmp_dirs) do
      if type(dir) == "string" and dir ~= "" then
        pcall(vim.fn.delete, dir, "rf")
      end
    end
    st.tmp_dirs = {}
  end
end

local function cleanup_session(buf)
  local st = sessions[buf]
  if not st then
    return
  end
  st.closed = true
  st.gen = (st.gen or 0) + 1
  stop_timer(st)
  clear_images(st)
  clean_tmp(st)
  sessions[buf] = nil
end

local function set_buf_lines(buf, lines)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local was_mod = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = was_mod
end

local function set_buf_line(buf, row, text)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local was_mod = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, row, row + 1, false, { text })
  vim.bo[buf].modifiable = was_mod
end

local function style_header_and_footer(buf, header_line, footer_row, footer_line)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns_ui, 0, -1)

  -- Highlight Crush header: ` <filename> ╱╱╱ <meta>`
  local sep_s, sep_e = header_line:find("╱╱╱", 1, true)
  if sep_s then
    vim.api.nvim_buf_set_extmark(buf, ns_ui, 0, 0, {
      end_col = sep_s - 1,
      hl_group = "CharmPrimary",
      priority = 120,
    })
    vim.api.nvim_buf_set_extmark(buf, ns_ui, 0, sep_s - 1, {
      end_col = sep_e,
      hl_group = "CharmSecondary",
      priority = 120,
    })
    vim.api.nvim_buf_set_extmark(buf, ns_ui, 0, sep_e, {
      end_col = #header_line,
      hl_group = "CharmMuted",
      priority = 120,
    })
  else
    vim.api.nvim_buf_set_extmark(buf, ns_ui, 0, 0, {
      end_col = #header_line,
      hl_group = "CharmPrimary",
      priority = 120,
    })
  end

  if footer_row and footer_line then
    vim.api.nvim_buf_set_extmark(buf, ns_ui, footer_row, 0, {
      end_col = #footer_line,
      hl_group = "CharmFooter",
      priority = 120,
    })
  end
end

local function render_status_message(buf, st, message, footer)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns_grid, 0, -1)
  local header = string.format(" %s ╱╱╱ %s", st.name, format_bytes(st.size))
  local foot = " " .. (footer or "o open external • q close")
  set_buf_lines(buf, { header, "", " " .. message, "", foot })
  style_header_and_footer(buf, header, 4, foot)
end

local function configure_buffer(buf, win)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "charm_media"

  local target_win = win
  if not target_win or not vim.api.nvim_win_is_valid(target_win) then
    local wins = vim.fn.win_findbuf(buf)
    target_win = wins and wins[1]
  end
  if target_win and vim.api.nvim_win_is_valid(target_win) then
    vim.wo[target_win].number = false
    vim.wo[target_win].relativenumber = false
    vim.wo[target_win].signcolumn = "no"
    vim.wo[target_win].cursorline = false
    vim.wo[target_win].wrap = false
    vim.wo[target_win].list = false
  end
end

local function build_header(st)
  local dim_str = (st.width and st.height) and string.format("%d×%d", st.width, st.height) or "…"
  local zoom_pct = math.floor((st.zoom or 1.0) * 100 + 0.5)

  if st.kind == "image" then
    return string.format(" %s ╱╱╱ %s · %s · %d%%", st.name, dim_str, format_bytes(st.size), zoom_pct)
  elseif st.kind == "gif" then
    local icon = st.playing and "▶" or "⏸"
    local total = #(st.frames or {})
    local idx = math.max(1, math.min(total, st.frame_idx or 1))
    return string.format(
      " %s ╱╱╱ %s · %s · %s %d/%d · %d%%",
      st.name,
      dim_str,
      format_bytes(st.size),
      icon,
      idx,
      total,
      zoom_pct
    )
  elseif st.kind == "video" then
    local icon = st.playing and "▶" or "⏸"
    local cur_sec = (st.seek or 0) + ((st.frame_idx or 1) - 1) / VIDEO_FPS
    local dur_str = st.duration and format_time(st.duration) or "?:??"
    local codec = st.codec and (" · " .. st.codec) or ""
    return string.format(
      " %s ╱╱╱ %s%s · %s %s / %s · %s",
      st.name,
      dim_str,
      codec,
      icon,
      format_time(cur_sec),
      dur_str,
      format_bytes(st.size)
    )
  end
  return string.format(" %s ╱╱╱ %s", st.name, format_bytes(st.size))
end

local function footer_for(kind)
  if kind == "image" then
    return " +/- zoom • 0 reset • o open external • q close"
  elseif kind == "gif" then
    return " <Space> play/pause • h/l step • r restart • +/- zoom • o open external • q close"
  elseif kind == "video" then
    return " <Space> play/pause • h/l seek -/+5s • 0 restart • o open external • q close"
  end
  return " o open external • q close"
end

local function apply_frame_extmarks(buf, st, frame)
  if not vim.api.nvim_buf_is_valid(buf) or not frame then
    return
  end
  local start_row = st.grid_start_row or 2
  local rows = st.grid_rows or 0
  local pad_left = st.grid_pad_left or 0
  local lines = vim.api.nvim_buf_get_lines(buf, start_row, start_row + rows, false)

  vim.api.nvim_buf_clear_namespace(buf, ns_grid, start_row, start_row + rows)
  for i = 1, #lines do
    local line = lines[i]
    if #line > pad_left then
      vim.api.nvim_buf_set_extmark(buf, ns_grid, start_row + i - 1, pad_left, {
        end_col = #line,
        hl_group = frame.hl,
        priority = 200,
      })
    end
  end

  local header = build_header(st)
  set_buf_line(buf, 0, header)
  style_header_and_footer(buf, header, st.footer_row, st.footer_line)
end

-- Forward declarations
local render_image
local render_gif
local render_video

render_image = function(buf, st)
  if st.closed or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if not kitty.supported() then
    render_status_message(buf, st, "Kitty Graphics Protocol not detected in this terminal.", footer_for("image"))
    return
  end
  if not util.executable("magick") then
    render_status_message(buf, st, "ImageMagick (`magick`) is required to inspect/render images.", footer_for("image"))
    return
  end

  st.gen = st.gen + 1
  local gen = st.gen
  render_status_message(buf, st, "Loading image…", footer_for("image"))

  local function display_png(png_path, cols, rows, pad_left)
    if st.closed or st.gen ~= gen or not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    clear_images(st)
    local id = kitty.alloc_dynamic_id()
    st.img_ids = { id }
    st.grid_start_row = 2
    st.grid_rows = rows
    st.grid_pad_left = pad_left

    local header = build_header(st)
    local footer = footer_for("image")
    local lines = { header, "" }
    for _ = 1, rows do
      lines[#lines + 1] = ""
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = footer
    st.footer_row = #lines - 1
    st.footer_line = footer

    set_buf_lines(buf, lines)
    kitty.render_grid(buf, ns_grid, id, png_path, cols, rows, 2, pad_left)
    style_header_and_footer(buf, header, st.footer_row, footer)
  end

  local function render_with_dims(w, h)
    if st.closed or st.gen ~= gen or not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    st.width = w
    st.height = h
    local win_w, win_h = get_win_dims(buf)
    local cols, rows, px_w, px_h, pad_left = compute_grid(w, h, win_w, win_h, st.zoom)

    local ext = (vim.fn.fnamemodify(st.path, ":e") or ""):lower()
    if ext == "png" then
      display_png(st.path, cols, rows, pad_left)
      return
    end

    local dir = make_tmp_dir("img")
    st.tmp_dirs[#st.tmp_dirs + 1] = dir
    local tmp_png = dir .. "/render.png"
    local cmd = {
      "magick",
      st.path,
      "-auto-orient",
      "png:" .. tmp_png,
    }
    vim.system(cmd, { text = true }, function(res)
      vim.schedule(function()
        if st.closed or st.gen ~= gen or not vim.api.nvim_buf_is_valid(buf) then
          return
        end
        if res.code == 0 and vim.fn.filereadable(tmp_png) == 1 then
          display_png(tmp_png, cols, rows, pad_left)
        else
          render_status_message(buf, st, "Failed to convert image: " .. (res.stderr or "unknown error"), footer_for("image"))
        end
      end)
    end)
  end

  if st.width and st.height then
    render_with_dims(st.width, st.height)
    return
  end

  vim.system({ "magick", "identify", "-format", "%w %h", st.path .. "[0]" }, { text = true }, function(res)
    vim.schedule(function()
      if st.closed or st.gen ~= gen or not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      local out = (res.stdout or ""):gsub("^%s+", ""):gsub("%s+$", "")
      local w, h = out:match("^(%d+)%s+(%d+)")
      w = tonumber(w)
      h = tonumber(h)
      if not w or not h or w <= 0 or h <= 0 then
        render_status_message(buf, st, "Could not read image dimensions.", footer_for("image"))
        return
      end
      render_with_dims(w, h)
    end)
  end)
end

local function schedule_gif_tick(buf, st)
  stop_timer(st)
  if st.closed or not st.playing or not st.frames or #st.frames <= 1 then
    return
  end
  local cur = st.frames[st.frame_idx or 1]
  local delay_ms = math.max(20, (cur and cur.delay_ms) or 100)
  local timer = vim.uv.new_timer()
  st.timer = timer
  timer:start(delay_ms, 0, vim.schedule_wrap(function()
    if st.closed or not st.playing or not vim.api.nvim_buf_is_valid(buf) then
      stop_timer(st)
      return
    end
    st.frame_idx = (st.frame_idx % #st.frames) + 1
    apply_frame_extmarks(buf, st, st.frames[st.frame_idx])
    schedule_gif_tick(buf, st)
  end))
end

render_gif = function(buf, st)
  if st.closed or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if not kitty.supported() then
    render_status_message(buf, st, "Kitty Graphics Protocol not detected in this terminal.", footer_for("gif"))
    return
  end
  if not util.executable("magick") then
    render_status_message(buf, st, "ImageMagick (`magick`) is required to play animated GIFs.", footer_for("gif"))
    return
  end

  stop_timer(st)
  clear_images(st)
  st.gen = st.gen + 1
  local gen = st.gen
  render_status_message(buf, st, "Extracting GIF frames…", footer_for("gif"))

  vim.system({ "magick", "identify", "-format", "%w %h %T\n", st.path }, { text = true }, function(id_res)
    vim.schedule(function()
      if st.closed or st.gen ~= gen or not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      local delays = {}
      local w, h = nil, nil
      for line in (id_res.stdout or ""):gmatch("[^\r\n]+") do
        local lw, lh, lt = line:match("(%d+)%s+(%d+)%s+(%d+)")
        if lw and lh then
          if not w then
            w = tonumber(lw)
            h = tonumber(lh)
          end
          local cs = tonumber(lt) or 10
          if cs <= 1 then
            cs = 10
          end
          delays[#delays + 1] = cs * 10
        end
      end

      if not w or not h then
        render_status_message(buf, st, "Could not inspect GIF metadata.", footer_for("gif"))
        return
      end

      st.width = w
      st.height = h
      local win_w, win_h = get_win_dims(buf)
      local cols, rows, px_w, px_h, pad_left = compute_grid(w, h, win_w, win_h, st.zoom)

      local dir = make_tmp_dir("gif")
      st.tmp_dirs[#st.tmp_dirs + 1] = dir
      local out_pattern = dir .. "/frame_%04d.png"

      local extract_cmd = {
        "magick",
        st.path,
        "-coalesce",
        "png:" .. out_pattern,
      }

      vim.system(extract_cmd, { text = true }, function(ex_res)
        vim.schedule(function()
          if st.closed or st.gen ~= gen or not vim.api.nvim_buf_is_valid(buf) then
            return
          end
          if ex_res.code ~= 0 then
            render_status_message(buf, st, "Failed to extract GIF frames.", footer_for("gif"))
            return
          end

          local files = vim.fn.glob(dir .. "/frame_*.png", false, true)
          table.sort(files)
          if #files == 0 then
            render_status_message(buf, st, "No frames extracted from GIF.", footer_for("gif"))
            return
          end

          local count = math.min(#files, MAX_GIF_FRAMES)
          local frames = {}
          local ids = {}
          for i = 1, count do
            local id = kitty.alloc_dynamic_id()
            local hl = kitty.transmit_png(id, files[i], cols, rows)
            ids[#ids + 1] = id
            frames[#frames + 1] = {
              id = id,
              hl = hl,
              path = files[i],
              delay_ms = delays[i] or 100,
            }
          end

          st.img_ids = ids
          st.frames = frames
          st.frame_idx = 1
          st.playing = count > 1
          st.grid_start_row = 2
          st.grid_rows = rows
          st.grid_pad_left = pad_left

          local header = build_header(st)
          local footer = footer_for("gif")
          local lines = { header, "" }
          for _ = 1, rows do
            lines[#lines + 1] = ""
          end
          lines[#lines + 1] = ""
          lines[#lines + 1] = footer
          st.footer_row = #lines - 1
          st.footer_line = footer

          set_buf_lines(buf, lines)
          kitty.render_grid(buf, ns_grid, frames[1].id, frames[1].path, cols, rows, 2, pad_left)
          style_header_and_footer(buf, header, st.footer_row, footer)

          if st.playing then
            schedule_gif_tick(buf, st)
          end
        end)
      end)
    end)
  end)
end

local function start_video_timer(buf, st)
  stop_timer(st)
  if st.closed or not st.playing or not st.frames or #st.frames <= 1 then
    return
  end
  local interval = math.floor(1000 / VIDEO_FPS)
  local timer = vim.uv.new_timer()
  st.timer = timer
  timer:start(interval, interval, vim.schedule_wrap(function()
    if st.closed or not st.playing or not vim.api.nvim_buf_is_valid(buf) then
      stop_timer(st)
      return
    end
    st.frame_idx = (st.frame_idx % #st.frames) + 1
    apply_frame_extmarks(buf, st, st.frames[st.frame_idx])
  end))
end

local function extract_and_play_video(buf, st)
  if st.closed or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  stop_timer(st)
  clear_images(st)
  st.gen = st.gen + 1
  local gen = st.gen

  local seek = math.max(0, tonumber(st.seek) or 0)
  if st.duration and st.duration > 1 and seek >= st.duration then
    seek = math.max(0, st.duration - 2)
  end
  st.seek = seek

  render_status_message(
    buf,
    st,
    string.format("Decoding video preview at %s…", format_time(seek)),
    footer_for("video")
  )

  local win_w, win_h = get_win_dims(buf)
  local cols, rows, px_w, _, pad_left = compute_grid(st.width or 1280, st.height or 720, win_w, win_h, st.zoom)

  local dir = make_tmp_dir("vid")
  st.tmp_dirs[#st.tmp_dirs + 1] = dir
  local out_pattern = dir .. "/frame_%04d.png"

  local cmd = {
    "ffmpeg",
    "-v", "error",
    "-ss", tostring(seek),
    "-t", tostring(VIDEO_CLIP_SEC),
    "-i", st.path,
    "-vf", string.format("fps=%d", VIDEO_FPS),
    out_pattern,
  }

  vim.system(cmd, { text = true }, function(res)
    vim.schedule(function()
      if st.closed or st.gen ~= gen or not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      if res.code ~= 0 then
        render_status_message(buf, st, "Failed to decode video frames: " .. (res.stderr or ""), footer_for("video"))
        return
      end

      local files = vim.fn.glob(dir .. "/frame_*.png", false, true)
      table.sort(files)
      if #files == 0 then
        render_status_message(buf, st, "No video frames decoded at " .. format_time(seek) .. ".", footer_for("video"))
        return
      end

      local frames = {}
      local ids = {}
      for i = 1, #files do
        local id = kitty.alloc_dynamic_id()
        local hl = kitty.transmit_png(id, files[i], cols, rows)
        ids[#ids + 1] = id
        frames[#frames + 1] = {
          id = id,
          hl = hl,
          path = files[i],
        }
      end

      st.img_ids = ids
      st.frames = frames
      st.frame_idx = 1
      st.playing = #frames > 1
      st.grid_start_row = 2
      st.grid_rows = rows
      st.grid_pad_left = pad_left

      local header = build_header(st)
      local footer = footer_for("video")
      local lines = { header, "" }
      for _ = 1, rows do
        lines[#lines + 1] = ""
      end
      lines[#lines + 1] = ""
      lines[#lines + 1] = footer
      st.footer_row = #lines - 1
      st.footer_line = footer

      set_buf_lines(buf, lines)
      kitty.render_grid(buf, ns_grid, frames[1].id, frames[1].path, cols, rows, 2, pad_left)
      style_header_and_footer(buf, header, st.footer_row, footer)

      if st.playing then
        start_video_timer(buf, st)
      end
    end)
  end)
end

render_video = function(buf, st)
  if st.closed or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if not kitty.supported() then
    render_status_message(buf, st, "Kitty Graphics Protocol not detected in this terminal.", footer_for("video"))
    return
  end
  if not util.executable("ffprobe") or not util.executable("ffmpeg") then
    render_status_message(buf, st, "`ffmpeg` and `ffprobe` are required for video preview.", footer_for("video"))
    return
  end

  if st.width and st.height then
    extract_and_play_video(buf, st)
    return
  end

  st.gen = st.gen + 1
  local gen = st.gen
  render_status_message(buf, st, "Probing video metadata…", footer_for("video"))

  local probe_cmd = {
    "ffprobe",
    "-v", "error",
    "-select_streams", "v:0",
    "-show_entries", "stream=width,height,r_frame_rate,codec_name",
    "-show_entries", "format=duration",
    "-of", "json",
    st.path,
  }

  vim.system(probe_cmd, { text = true }, function(res)
    vim.schedule(function()
      if st.closed or st.gen ~= gen or not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      local ok, data = pcall(vim.json.decode, res.stdout or "")
      if not ok or type(data) ~= "table" then
        render_status_message(buf, st, "Failed to probe video metadata.", footer_for("video"))
        return
      end
      local stream = data.streams and data.streams[1] or {}
      st.width = tonumber(stream.width) or 1280
      st.height = tonumber(stream.height) or 720
      st.codec = stream.codec_name
      st.fps = stream.r_frame_rate
      st.duration = data.format and tonumber(data.format.duration) or nil
      extract_and_play_video(buf, st)
    end)
  end)
end

local function bind_keys(buf, st)
  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, nowait = true, desc = desc })
  end

  map("q", function()
    cleanup_session(buf)
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end, "Close media viewer")

  map("o", function()
    if vim.ui and type(vim.ui.open) == "function" then
      pcall(vim.ui.open, st.path)
    elseif util.executable("xdg-open") then
      vim.system({ "xdg-open", st.path })
    elseif util.executable("open") then
      vim.system({ "open", st.path })
    end
  end, "Open in external viewer")

  if st.kind == "image" then
    local function set_zoom(z)
      st.zoom = math.max(0.25, math.min(2.5, z))
      render_image(buf, st)
    end
    map("+", function() set_zoom((st.zoom or 1.0) + 0.15) end, "Zoom in")
    map("=", function() set_zoom((st.zoom or 1.0) + 0.15) end, "Zoom in")
    map("-", function() set_zoom((st.zoom or 1.0) - 0.15) end, "Zoom out")
    map("0", function() set_zoom(1.0) end, "Reset zoom")
  elseif st.kind == "gif" then
    map("<Space>", function()
      if not st.frames or #st.frames <= 1 then
        return
      end
      st.playing = not st.playing
      if st.playing then
        schedule_gif_tick(buf, st)
      else
        stop_timer(st)
      end
      apply_frame_extmarks(buf, st, st.frames[st.frame_idx or 1])
    end, "Play/pause GIF")

    map("h", function()
      if not st.frames or #st.frames == 0 then
        return
      end
      st.playing = false
      stop_timer(st)
      st.frame_idx = ((st.frame_idx - 2) % #st.frames) + 1
      apply_frame_extmarks(buf, st, st.frames[st.frame_idx])
    end, "Previous frame")

    map("l", function()
      if not st.frames or #st.frames == 0 then
        return
      end
      st.playing = false
      stop_timer(st)
      st.frame_idx = (st.frame_idx % #st.frames) + 1
      apply_frame_extmarks(buf, st, st.frames[st.frame_idx])
    end, "Next frame")

    map("r", function()
      if not st.frames or #st.frames == 0 then
        return
      end
      st.frame_idx = 1
      st.playing = #st.frames > 1
      apply_frame_extmarks(buf, st, st.frames[1])
      if st.playing then
        schedule_gif_tick(buf, st)
      end
    end, "Restart GIF")

    local function set_zoom(z)
      st.zoom = math.max(0.25, math.min(2.5, z))
      render_gif(buf, st)
    end
    map("+", function() set_zoom((st.zoom or 1.0) + 0.15) end, "Zoom in")
    map("=", function() set_zoom((st.zoom or 1.0) + 0.15) end, "Zoom in")
    map("-", function() set_zoom((st.zoom or 1.0) - 0.15) end, "Zoom out")
    map("0", function() set_zoom(1.0) end, "Reset zoom")
  elseif st.kind == "video" then
    map("<Space>", function()
      if not st.frames or #st.frames <= 1 then
        return
      end
      st.playing = not st.playing
      if st.playing then
        start_video_timer(buf, st)
      else
        stop_timer(st)
      end
      apply_frame_extmarks(buf, st, st.frames[st.frame_idx or 1])
    end, "Play/pause video")

    map("l", function()
      st.seek = math.max(0, (st.seek or 0) + 5)
      extract_and_play_video(buf, st)
    end, "Seek +5s")

    map("h", function()
      st.seek = math.max(0, (st.seek or 0) - 5)
      extract_and_play_video(buf, st)
    end, "Seek -5s")

    map("0", function()
      st.seek = 0
      extract_and_play_video(buf, st)
    end, "Restart video from 0s")
  end
end

local function attach_buffer(buf, path)
  path = vim.fn.fnamemodify(path, ":p")
  local kind = media_kind(path)
  if not kind then
    return false
  end

  cleanup_session(buf)
  configure_buffer(buf)

  local st = {
    buf = buf,
    path = path,
    name = vim.fn.fnamemodify(path, ":t"),
    kind = kind,
    size = file_size(path),
    zoom = 1.0,
    seek = 0,
    gen = 0,
    playing = false,
    frame_idx = 1,
    frames = {},
    img_ids = {},
    tmp_dirs = {},
    closed = false,
  }
  sessions[buf] = st

  bind_keys(buf, st)

  vim.api.nvim_create_autocmd({ "BufWipeout", "BufUnload" }, {
    group = group,
    buffer = buf,
    once = true,
    callback = function()
      cleanup_session(buf)
    end,
  })

  if kind == "image" then
    render_image(buf, st)
  elseif kind == "gif" then
    render_gif(buf, st)
  elseif kind == "video" then
    render_video(buf, st)
  end

  return true
end

function M.open(path)
  if type(path) ~= "string" or path == "" then
    return false
  end
  local abs = vim.fn.fnamemodify(path, ":p")
  if vim.fn.filereadable(abs) == 0 then
    vim.notify("Media file not found: " .. path, vim.log.levels.WARN)
    return false
  end
  if not media_kind(abs) then
    vim.notify("Unsupported media format: " .. path, vim.log.levels.WARN)
    return false
  end

  local buf = vim.api.nvim_create_buf(true, true)
  pcall(vim.api.nvim_buf_set_name, buf, abs)
  vim.api.nvim_win_set_buf(0, buf)
  return attach_buffer(buf, abs)
end

function M.setup()
  vim.api.nvim_create_autocmd("BufReadCmd", {
    group = group,
    pattern = ALL_PATTERNS,
    callback = function(ev)
      local path = ev.match or vim.api.nvim_buf_get_name(ev.buf)
      if path == "" then
        return
      end
      attach_buffer(ev.buf, path)
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      for buf in pairs(sessions) do
        cleanup_session(buf)
      end
    end,
  })
end

return M
