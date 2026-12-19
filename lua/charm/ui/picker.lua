local float = require("charm.ui.float")
local kitty = require("charm.theme.kitty")
local layout = require("charm.core.layout")
local modal = require("charm.ui.modal")
local util = require("charm.core.util")

local M = {}

local current
local last_picker
local ns = vim.api.nvim_create_namespace("charm_picker")
local input_ns = vim.api.nvim_create_namespace("charm_picker_input")
local preview_ns = vim.api.nvim_create_namespace("charm_picker_preview")

local Picker = {}
Picker.__index = Picker

local function icon_for(path)
  local ok, icons = pcall(require, "charm.theme.icons")
  if not ok or not icons then
    return nil
  end
  local fn = icons.for_path or icons.for_name
  if not fn then
    return nil
  end
  return fn(path)
end

local function format_size(bytes)
  if not bytes or bytes < 0 then
    return ""
  end
  if bytes < 1024 then
    return string.format("%d B", bytes)
  elseif bytes < 1024 * 1024 then
    return string.format("%.1f KB", bytes / 1024)
  end
  return string.format("%.1f MB", bytes / (1024 * 1024))
end

local function chunks_for(text, positions, selected, width, sub, sub_hl)
  local hl = selected and "CharmSelect" or "CharmFile"
  local match = selected and "CharmPickerMatchSel" or "CharmPickerMatch"
  local fill_hl = selected and "CharmSelect" or "CharmFloat"
  local sub_group = selected and "CharmSelectMuted" or (sub_hl or "CharmFaint")

  local sub_str = (sub and sub ~= "") and tostring(sub) or ""
  local sub_w = 0
  if sub_str ~= "" then
    local sw = util.display_width(sub_str)
    if width > sw + 10 then
      sub_w = sw + 2
    else
      sub_str = ""
    end
  end

  local main_w = math.max(4, width - sub_w)
  local chars = util.chars(text)
  local pos = {}
  for _, p in ipairs(positions or {}) do
    pos[p] = true
  end

  local total_w = util.display_width(text)
  local trunc = total_w > main_w
  local limit_w = trunc and math.max(1, main_w - 1) or main_w

  local parts = {}
  local buf = {}
  local hot = false
  local used_w = 0

  local function flush(group)
    if #buf > 0 then
      parts[#parts + 1] = { table.concat(buf), group }
      buf = {}
    end
  end

  for i, ch in ipairs(chars) do
    local cw = util.display_width(ch)
    if used_w + cw > limit_w then
      break
    end
    local is = pos[i] == true
    if is ~= hot and #buf > 0 then
      flush(hot and match or hl)
    end
    hot = is
    buf[#buf + 1] = ch
    used_w = used_w + cw
  end
  flush(hot and match or hl)

  if trunc then
    parts[#parts + 1] = { "…", hl }
    used_w = used_w + 1
  end

  if #parts == 0 then
    parts[1] = { "", hl }
  end

  local gap = main_w - used_w
  if gap > 0 then
    parts[#parts + 1] = { string.rep(" ", gap), fill_hl }
  end

  if sub_str ~= "" then
    parts[#parts + 1] = { "  ", fill_hl }
    parts[#parts + 1] = { sub_str, sub_group }
  end

  return parts
end

local function read_file_window(path, target_lnum)
  local stat = vim.uv.fs_stat(path)
  local fsize = stat and stat.size or nil
  local f = io.open(path, "rb")
  if not f then
    return nil, 1, nil, fsize, "unreadable"
  end

  local probe = f:read(512)
  if probe and probe:find("\0", 1, true) then
    f:close()
    return nil, 1, nil, fsize, "binary"
  end

  f:seek("set", 0)

  local max_lines = 300
  local start_lnum = (target_lnum and target_lnum > 150) and (target_lnum - 150) or 1
  local end_lnum = start_lnum + max_lines - 1
  local count_all = (fsize or 0) <= 512 * 1024

  local lines = {}
  local idx = 0
  for line in f:lines() do
    idx = idx + 1
    if idx >= start_lnum and idx <= end_lnum then
      lines[#lines + 1] = line:gsub("\r$", "")
    elseif idx > end_lnum and not count_all then
      break
    end
  end
  f:close()

  local total = count_all and idx or nil
  return lines, start_lnum, total, fsize, nil
end

local function default_preview(item)
  if not item then
    return {
      lines = { "" },
      ft = nil,
      hl_line = nil,
      title = "preview",
      start_lnum = 1,
      show_lnums = false,
    }
  end

  if item.buf and vim.api.nvim_buf_is_valid(item.buf) and vim.api.nvim_buf_is_loaded(item.buf) then
    local total = vim.api.nvim_buf_line_count(item.buf)
    local lnum = item.lnum
    local start_lnum = (lnum and lnum > 150) and (lnum - 150) or 1
    local end_lnum = math.min(total, start_lnum + 299)
    local lines = vim.api.nvim_buf_get_lines(item.buf, start_lnum - 1, end_lnum, false)
    local name = vim.api.nvim_buf_get_name(item.buf)
    local rel = name ~= "" and util.relpath(name) or ("[buf " .. item.buf .. "]")
    local fname = name ~= "" and vim.fn.fnamemodify(name, ":t") or rel
    local dir = name ~= "" and vim.fn.fnamemodify(rel, ":h") or ""
    if dir == "." then
      dir = ""
    end
    local stat = (name ~= "" and vim.uv.fs_stat(name)) or nil
    local fsize = stat and stat.size or nil
    local ft = vim.bo[item.buf].filetype
    return {
      lines = lines,
      ft = ft,
      hl_line = lnum and (lnum - start_lnum + 1) or nil,
      title = fname,
      title_info = total .. "L",
      footer = rel .. (fsize and (" • " .. format_size(fsize)) or ""),
      start_lnum = start_lnum,
      show_lnums = true,
    }
  end

  local path = item.fullpath or item.path
  if path and path ~= "" and vim.fn.filereadable(path) == 1 then
    local rel = util.relpath(path)
    local fname = vim.fn.fnamemodify(path, ":t")
    local lines, start_lnum, total, fsize, err = read_file_window(path, item.lnum)
    local footer = rel .. (fsize and (" • " .. format_size(fsize)) or "")
    if err == "binary" then
      return {
        lines = { " (binary file)" },
        ft = nil,
        hl_line = nil,
        title = fname,
        title_info = fsize and format_size(fsize) or nil,
        footer = footer,
        start_lnum = 1,
        show_lnums = false,
      }
    end
    if err or not lines then
      return {
        lines = { " (unreadable file)" },
        ft = nil,
        hl_line = nil,
        title = fname,
        footer = footer,
        start_lnum = 1,
        show_lnums = false,
      }
    end
    local ft = vim.filetype.match({ filename = path })
    local info = total and (total .. "L") or (fsize and format_size(fsize) or nil)
    return {
      lines = lines,
      ft = ft,
      hl_line = item.lnum and (item.lnum - start_lnum + 1) or nil,
      title = fname,
      title_info = info,
      footer = footer,
      start_lnum = start_lnum,
      show_lnums = true,
    }
  end

  return {
    lines = { " (no preview)" },
    ft = nil,
    hl_line = nil,
    title = "preview",
    start_lnum = 1,
    show_lnums = false,
  }
end

function Picker:filter()
  local q = self.query
  if self.live or q == "" then
    self.filtered = self.items
    return
  end
  local scored = {}
  for _, item in ipairs(self.items) do
    local hay = self.format(item, false)
    if item.sub and item.sub ~= "" then
      hay = hay .. " " .. item.sub
    end
    local sc, pos = util.score(q, hay)
    if sc then
      scored[#scored + 1] = { item = item, score = sc, pos = pos }
    end
  end
  table.sort(scored, function(a, b)
    if a.score == b.score then
      return (a.item.text or "") < (b.item.text or "")
    end
    return a.score > b.score
  end)
  local out = {}
  for i = 1, math.min(#scored, 400) do
    local row = scored[i]
    row.item._pos = row.pos
    out[i] = row.item
  end
  self.filtered = out
end

function Picker:render_preview_viewport()
  if self.closed then
    return
  end
  if not self.preview_win or not vim.api.nvim_win_is_valid(self.preview_win) then
    return
  end
  if not self.preview_buf or not vim.api.nvim_buf_is_valid(self.preview_buf) then
    return
  end

  local data = self._preview_data
  if not data then
    return
  end

  local pw = vim.api.nvim_win_get_width(self.preview_win)
  local ph = vim.api.nvim_win_get_height(self.preview_win)
  -- Real lines: row 0 title, row 1 blank, rows 2..ph-3 content, row ph-2 blank, row ph-1 footer
  local content_h = math.max(1, ph - 4)
  local all_lines = data.lines or { "" }
  local total = #all_lines
  local max_top = math.max(1, total - content_h + 1)
  local top = math.max(1, math.min(self._preview_top or 1, max_top))
  self._preview_top = top

  local buf_lines = {}
  buf_lines[1] = ""
  buf_lines[2] = ""
  for i = 1, content_h do
    local src_idx = top + i - 1
    buf_lines[2 + i] = all_lines[src_idx] or ""
  end
  buf_lines[content_h + 3] = ""
  buf_lines[content_h + 4] = ""

  vim.bo[self.preview_buf].modifiable = true
  vim.api.nvim_buf_set_lines(self.preview_buf, 0, -1, false, buf_lines)
  vim.bo[self.preview_buf].modifiable = false

  local ft = data.ft
  pcall(function()
    require("charm.lang.crayon").highlight_preview(self.preview_buf, {
      ft = ft,
      name = data.title,
      row_offset = 2,
      end_row = ph - 2,
    })
  end)

  vim.api.nvim_buf_clear_namespace(self.preview_buf, preview_ns, 0, -1)

  -- Row 0: Crush title row (real line)
  float.render_line_chunks(
    self.preview_buf,
    preview_ns,
    0,
    float.title(data.title or "preview", pw, data.title_info),
    { priority = 100 }
  )

  -- Rows 2..ph-3: line numbers + target line highlight
  local start_lnum = data.start_lnum or 1
  local show_lnums = data.show_lnums ~= false
  local hl_line = data.hl_line
  for i = 1, content_h do
    local src_idx = top + i - 1
    local row0 = 1 + i
    if src_idx <= total then
      local is_target = hl_line ~= nil and src_idx == hl_line
      if show_lnums then
        local actual_lnum = start_lnum + src_idx - 1
        local num_hl = is_target and "CharmSecondary" or "CharmFaint"
        pcall(vim.api.nvim_buf_set_extmark, self.preview_buf, preview_ns, row0, 0, {
          virt_text = {
            { string.format("%4d ", actual_lnum), num_hl },
            { "│ ", "CharmSep" },
          },
          virt_text_pos = "inline",
          priority = 60,
        })
      end
      if is_target then
        pcall(vim.api.nvim_buf_set_extmark, self.preview_buf, preview_ns, row0, 0, {
          line_hl_group = "CursorLine",
          hl_eol = true,
          priority = 50,
        })
      end
    end
  end

  -- Row ph-1: Crush preview footer (real line)
  local footer_text = data.footer or ""
  if footer_text ~= "" then
    footer_text = util.truncate(footer_text, math.max(8, pw - 2))
  end
  float.render_line_chunks(
    self.preview_buf,
    preview_ns,
    #buf_lines - 1,
    { { " " .. footer_text, "CharmFaint" } },
    { priority = 100 }
  )

  pcall(vim.api.nvim_win_set_cursor, self.preview_win, { 1, 0 })
end

function Picker:apply_preview(item, lines, ft, hl_line, title)
  if self.closed then
    return
  end
  if not self.preview_win or not vim.api.nvim_win_is_valid(self.preview_win) then
    return
  end
  if item ~= self:chosen() then
    return
  end

  local data
  if type(lines) == "table" and lines.lines ~= nil then
    data = lines
  else
    if type(lines) == "string" then
      lines = vim.split(lines, "\n", { plain = true })
    end
    if not lines or #lines == 0 then
      lines = { "" }
    end
    local ptitle = title or (item and (item.path and vim.fn.fnamemodify(item.path, ":t") or item.text or item.label)) or "preview"
    local pfooter = item and (item.path and util.relpath(item.path) or item.text or "") or ""
    data = {
      lines = lines,
      ft = ft,
      hl_line = hl_line,
      title = ptitle,
      title_info = #lines > 1 and (#lines .. "L") or nil,
      footer = pfooter,
      start_lnum = 1,
      show_lnums = ft ~= nil and ft ~= "",
    }
  end

  self._preview_data = data
  local ph = vim.api.nvim_win_get_height(self.preview_win)
  local content_h = math.max(1, ph - 4)
  if data.hl_line and data.hl_line >= 1 then
    self._preview_top = math.max(1, data.hl_line - math.floor(content_h / 2))
  else
    self._preview_top = 1
  end
  self:render_preview_viewport()
end

function Picker:update_preview()
  if not self.preview_win or not vim.api.nvim_win_is_valid(self.preview_win) then
    return
  end
  if not self.preview_buf or not vim.api.nvim_buf_is_valid(self.preview_buf) then
    return
  end

  local item = self:chosen()
  if item == self._preview_item then
    return
  end
  self._preview_item = item
  self._preview_seq = (self._preview_seq or 0) + 1
  local seq = self._preview_seq

  local function cb(lines, ft, hl_line, title)
    if self.closed or seq ~= self._preview_seq or item ~= self:chosen() then
      return
    end
    self:apply_preview(item, lines, ft, hl_line, title)
  end

  if not item then
    self:apply_preview(item, default_preview(nil))
    return
  end

  if type(self.preview_fn) == "function" then
    local ok, l, f, h, t = pcall(self.preview_fn, item, cb)
    if not ok then
      self:apply_preview(item, { " (preview error)" }, nil, nil, "preview")
    elseif l == nil then
      return
    else
      self:apply_preview(item, l, f, h, t)
    end
  else
    self:apply_preview(item, default_preview(item))
  end
end

function Picker:scroll_preview(delta)
  if not self.preview_win or not vim.api.nvim_win_is_valid(self.preview_win) then
    return
  end
  if not self._preview_data then
    return
  end
  self._preview_top = (self._preview_top or 1) + delta
  self:render_preview_viewport()
end

function Picker:render_input()
  if self.closed or not self.buf or not vim.api.nvim_buf_is_valid(self.buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(self.buf, input_ns, 0, -1)
  vim.api.nvim_buf_set_extmark(self.buf, input_ns, 0, 0, {
    virt_text = {
      { " ", "CharmFloat" },
      { "> ", "CharmAccent" },
    },
    virt_text_pos = "inline",
    right_gravity = false,
    priority = 90,
  })
  if self.query == "" then
    vim.api.nvim_buf_set_extmark(self.buf, input_ns, 0, 0, {
      virt_text = { { self.placeholder or "Type to filter", "CharmFaint" } },
      virt_text_pos = "eol",
      priority = 80,
    })
  end
end

function Picker:render()
  if self.closed then
    return
  end
  if not self.frame_win or not vim.api.nvim_win_is_valid(self.frame_win) then
    return
  end
  if not self.frame_buf or not vim.api.nvim_buf_is_valid(self.frame_buf) then
    return
  end
  self:filter()
  if self.cursor > #self.filtered then
    self.cursor = math.max(1, #self.filtered)
  end
  if self.cursor < 1 then
    self.cursor = 1
  end

  local height = vim.api.nvim_win_get_height(self.frame_win)
  local width = vim.api.nvim_win_get_width(self.frame_win)
  -- Real lines:
  -- 0: Title ╱╱╱ <count>
  -- 1: blank margin
  -- 2: input float slot
  -- 3: blank margin
  -- 4..height-3: visible list rows
  -- height-2: blank margin
  -- height-1: hints footer
  local visible_rows = math.max(1, height - 6)

  if vim.api.nvim_buf_line_count(self.frame_buf) ~= height then
    local blanks = {}
    for i = 1, height do
      blanks[i] = ""
    end
    vim.bo[self.frame_buf].modifiable = true
    vim.api.nvim_buf_set_lines(self.frame_buf, 0, -1, false, blanks)
    vim.bo[self.frame_buf].modifiable = false
  end

  local total = #self.filtered
  local scroll_offset = self.scroll_offset or 1
  if self.cursor < scroll_offset then
    scroll_offset = self.cursor
  elseif self.cursor > scroll_offset + visible_rows - 1 then
    scroll_offset = self.cursor - visible_rows + 1
  end
  local max_off = math.max(1, total - visible_rows + 1)
  scroll_offset = math.max(1, math.min(scroll_offset, max_off))
  self.scroll_offset = scroll_offset

  local has_scrollbar = total > visible_rows
  local row_w = has_scrollbar and math.max(8, width - 1) or width
  local thumb_start, thumb_end = float.scrollbar_thumb(total, visible_rows, scroll_offset)

  local count = (self.query ~= "" and not self.live)
      and string.format("%d/%d", total, #self.items)
    or string.format("%d", total)
  local title_info = self.marked_count > 0 and ("● " .. self.marked_count .. " " .. count) or count

  vim.api.nvim_buf_clear_namespace(self.frame_buf, ns, 0, -1)

  -- Real line 0: Crush title row
  float.render_line_chunks(
    self.frame_buf,
    ns,
    0,
    float.title(self.title, width, title_info),
    { priority = 100 }
  )

  -- Real lines 4..height-3: visible list rows
  if total == 0 then
    local msg = self.loading and "loading…" or (self.query == "" and "nothing here" or "no matches")
    float.render_line_chunks(self.frame_buf, ns, 4, { { " " .. msg, "CharmFaint" } }, { priority = 90 })
  else
    local show_marks = self.marked_count > 0
    local function schedule_render()
      if self._kitty_repaint or self.closed then
        return
      end
      self._kitty_repaint = true
      vim.schedule(function()
        self._kitty_repaint = false
        if not self.closed and self.frame_win and vim.api.nvim_win_is_valid(self.frame_win) then
          self:render()
        end
      end)
    end
    for v = 1, visible_rows do
      local i = scroll_offset + v - 1
      local item = self.filtered[i]
      if item then
        local row0 = 3 + v
        local selected = i == self.cursor
        local edge_hl = selected and "CharmSelect" or "CharmFloat"
        local text = self.format(item, selected)
        -- 1-space left padding + 1-space right padding
        local pad = math.max(4, row_w - 2)
        local prefixes = {
          { " ", edge_hl },
        }

        if show_marks then
          local is_marked = self.marked[item] == true
          local mark_glyph = is_marked and "● " or "  "
          local mark_hl = selected and "CharmSelect" or (is_marked and "CharmSecondary" or "CharmFaint")
          prefixes[#prefixes + 1] = { mark_glyph, mark_hl }
          pad = pad - 2
        end

        local icon_path = item.fullpath or item.path
        if icon_path and icon_path ~= "" and item.no_icon ~= true then
          local ic = icon_for(icon_path)
          if ic then
            local kic = ic.svg and kitty.get(ic.svg, schedule_render) or nil
            local icon_text = kic and kic.text or ic.glyph
            local icon_hl = kic and (selected and kic.hl_sel or kic.hl)
              or (selected and (ic.group_sel or "CharmSelect") or ic.group)
            local icon_w = kic and kic.width or util.display_width(ic.glyph)
            prefixes[#prefixes + 1] = { icon_text, icon_hl }
            prefixes[#prefixes + 1] = { " ", edge_hl }
            pad = pad - (icon_w + 1)
          end
        end

        local positions = (not self.live and self.query ~= "") and item._pos or nil
        local row = chunks_for(text, positions, selected, math.max(4, pad), item.sub, item.sub_hl)
        for p = #prefixes, 1, -1 do
          table.insert(row, 1, prefixes[p])
        end
        row[#row + 1] = { " ", edge_hl }

        if has_scrollbar then
          if thumb_start and v >= thumb_start and v <= thumb_end then
            row[#row + 1] = { "┃", "CharmScrollThumb" }
          else
            row[#row + 1] = { "│", "CharmScrollTrack" }
          end
        end

        if selected then
          float.render_line_chunks(self.frame_buf, ns, row0, row, {
            line_hl_group = "CharmSelect",
            hl_eol = true,
            priority = 200,
          })
        else
          float.render_line_chunks(self.frame_buf, ns, row0, row, { priority = 200 })
        end
      end
    end
  end

  -- Real line height-1: Crush hints footer
  float.render_line_chunks(
    self.frame_buf,
    ns,
    height - 1,
    float.hints(self.hints, width),
    { priority = 100 }
  )

  pcall(vim.api.nvim_win_set_cursor, self.frame_win, { 1, 0 })
  self:render_input()
  self:update_preview()
  if type(self.on_move) == "function" then
    local item = self:chosen()
    if item ~= self._last_moved_item then
      self._last_moved_item = item
      pcall(self.on_move, item)
    end
  end
end

function Picker:move(delta)
  if #self.filtered == 0 then
    return
  end
  self.cursor = self.cursor + delta
  if self.cursor < 1 then
    self.cursor = #self.filtered
  elseif self.cursor > #self.filtered then
    self.cursor = 1
  end
  self:render()
end

function Picker:toggle_mark(delta)
  local item = self:chosen()
  if item and self.multi then
    if self.marked[item] then
      self.marked[item] = nil
      self.marked_count = math.max(0, self.marked_count - 1)
    else
      self.marked[item] = true
      self.marked_count = self.marked_count + 1
    end
  end
  self:move(delta or 1)
end

function Picker:selected_items()
  if self.marked_count == 0 then
    return self.filtered
  end
  local out = {}
  for _, item in ipairs(self.items) do
    if self.marked[item] then
      out[#out + 1] = item
    end
  end
  return out
end

function Picker:send_to_quickfix()
  local list = self:selected_items()
  if #list == 0 then
    return
  end
  local qf = {}
  for _, item in ipairs(list) do
    local entry = {
      text = item.text or self.format(item, false),
      lnum = item.lnum or 1,
      col = item.col or 1,
    }
    if item.buf and vim.api.nvim_buf_is_valid(item.buf) then
      entry.bufnr = item.buf
    elseif item.fullpath or item.path then
      entry.filename = item.fullpath or item.path
    end
    qf[#qf + 1] = entry
  end
  vim.fn.setqflist({}, " ", { title = self.title, items = qf })
  self:close(nil)
  vim.schedule(function()
    vim.cmd("copen")
  end)
end

function Picker:chosen()
  return self.filtered[self.cursor]
end

function Picker:close(value)
  if self.closed then
    return
  end
  self.closed = true
  if last_picker and self._track_resume then
    last_picker.query = self.query
  end
  if self.job then
    pcall(function()
      self.job:kill(9)
    end)
  end
  if self._resize_au then
    pcall(vim.api.nvim_del_autocmd, self._resize_au)
    self._resize_au = nil
  end
  if vim.fn.mode():match("^[iR]") then
    vim.cmd("stopinsert")
  end
  if self.preview_win then
    float.close(self.preview_win)
    self.preview_win = nil
  end
  if self.win then
    float.close(self.win)
    self.win = nil
  end
  if self.frame_win then
    float.close(self.frame_win)
    self.frame_win = nil
  end
  if current == self then
    current = nil
  end
  local on_select = self.on_select
  local on_close = self.on_close
  self.on_select = nil
  self.on_close = nil
  vim.schedule(function()
    if value and value.item and on_select then
      on_select(value.item, value.how)
    end
    if on_close then
      on_close(value)
    end
  end)
end

function Picker:set_items(items, keep_cursor)
  self.items = items or {}
  self.loading = false
  if not keep_cursor then
    self.cursor = 1
    self.scroll_offset = 1
  end
  self._preview_item = nil
  self:render()
end

local function bind(self)
  local function map(mode, lhs, rhs)
    vim.keymap.set(mode, lhs, rhs, { buffer = self.buf, nowait = true, silent = true })
  end
  local function accept(how)
    return function()
      local item = self:chosen()
      local marked = self.marked_count > 0 and self:selected_items() or nil
      self:close(item and { item = item, how = how, items = marked } or nil)
    end
  end

  map({ "i", "n" }, "<CR>", accept("edit"))
  map({ "i", "n" }, "<C-v>", accept("vsplit"))
  map({ "i", "n" }, "<C-x>", accept("split"))
  map({ "i", "n" }, "<C-t>", accept("tab"))

  local function get_visible_rows()
    if self.frame_win and vim.api.nvim_win_is_valid(self.frame_win) then
      return math.max(1, vim.api.nvim_win_get_height(self.frame_win) - 6)
    end
    return 10
  end

  local function move_clamped(delta)
    if #self.filtered == 0 then
      return
    end
    local target = math.max(1, math.min(#self.filtered, self.cursor + delta))
    if target ~= self.cursor then
      self.cursor = target
      self:render()
    end
  end

  map({ "i", "n" }, "<Down>", function() self:move(1) end)
  map({ "i", "n" }, "<C-n>", function() self:move(1) end)
  map("n", "j", function() self:move(1) end)

  map({ "i", "n" }, "<Up>", function() self:move(-1) end)
  map({ "i", "n" }, "<C-p>", function() self:move(-1) end)
  map("n", "k", function() self:move(-1) end)

  map({ "i", "n" }, "<PageDown>", function()
    move_clamped(math.max(1, get_visible_rows() - 1))
  end)
  map({ "i", "n" }, "<PageUp>", function()
    move_clamped(-math.max(1, get_visible_rows() - 1))
  end)

  map({ "i", "n" }, "<MouseMove>", function()
    local pos = vim.fn.getmousepos()
    if pos.winid == self.frame_win then
      local visible_rows = get_visible_rows()
      if pos.line >= 5 and pos.line <= 4 + visible_rows then
        local idx = (self.scroll_offset or 1) + (pos.line - 5)
        if idx >= 1 and idx <= #self.filtered and idx ~= self.cursor then
          self.cursor = idx
          self:render()
        end
      end
    end
  end)

  map({ "i", "n" }, "<LeftMouse>", function()
    local pos = vim.fn.getmousepos()
    if pos.winid == self.frame_win then
      local visible_rows = get_visible_rows()
      if pos.line >= 5 and pos.line <= 4 + visible_rows then
        local idx = (self.scroll_offset or 1) + (pos.line - 5)
        if idx >= 1 and idx <= #self.filtered then
          self.cursor = idx
          accept("edit")()
        end
      end
    elseif pos.winid == self.win then
      -- keep focus in input
    elseif self.preview_win and pos.winid == self.preview_win and vim.api.nvim_win_is_valid(self.preview_win) then
      vim.cmd("stopinsert")
      vim.api.nvim_set_current_win(self.preview_win)
      local max_l = vim.api.nvim_buf_line_count(self.preview_buf)
      local target_l = math.max(1, math.min(max_l, pos.line or 1))
      local target_c = math.max(0, (pos.column or 1) - 1)
      pcall(vim.api.nvim_win_set_cursor, self.preview_win, { target_l, target_c })
    else
      self:close(nil)
    end
  end)

  if self.preview_buf and vim.api.nvim_buf_is_valid(self.preview_buf) then
    local popts = { buffer = self.preview_buf, nowait = true, silent = true }
    local function focus_input()
      if self.win and vim.api.nvim_win_is_valid(self.win) then
        vim.api.nvim_set_current_win(self.win)
        vim.cmd("startinsert!")
      end
    end
    vim.keymap.set("n", "q", function() self:close(nil) end, popts)
    vim.keymap.set("n", "<Esc>", function() self:close(nil) end, popts)
    vim.keymap.set("n", "<C-c>", function() self:close(nil) end, popts)
    vim.keymap.set("n", "<C-h>", focus_input, popts)
    vim.keymap.set("n", "<Tab>", focus_input, popts)
    vim.keymap.set("n", "i", focus_input, popts)
    vim.keymap.set("n", "<CR>", accept("edit"), popts)
    vim.keymap.set("n", "<PageDown>", function() self:scroll_preview(12) end, popts)
    vim.keymap.set("n", "<PageUp>", function() self:scroll_preview(-12) end, popts)
    vim.keymap.set("n", "<ScrollWheelDown>", function() self:scroll_preview(4) end, popts)
    vim.keymap.set("n", "<ScrollWheelUp>", function() self:scroll_preview(-4) end, popts)
    vim.keymap.set("n", "<LeftMouse>", function()
      local pos = vim.fn.getmousepos()
      if pos.winid == self.preview_win then
        local max_l = vim.api.nvim_buf_line_count(self.preview_buf)
        local target_l = math.max(1, math.min(max_l, pos.line or 1))
        local target_c = math.max(0, (pos.column or 1) - 1)
        pcall(vim.api.nvim_win_set_cursor, self.preview_win, { target_l, target_c })
      elseif pos.winid == self.frame_win then
        local visible_rows = get_visible_rows()
        if pos.line >= 5 and pos.line <= 4 + visible_rows then
          local idx = (self.scroll_offset or 1) + (pos.line - 5)
          if idx >= 1 and idx <= #self.filtered then
            self.cursor = idx
            accept("edit")()
          end
        end
      elseif pos.winid == self.win then
        focus_input()
      else
        self:close(nil)
      end
    end, popts)
  end

  map({ "i", "n" }, "<ScrollWheelDown>", function()
    local pos = vim.fn.getmousepos()
    if self.preview_win and pos.winid == self.preview_win then
      self:scroll_preview(4)
    else
      move_clamped(3)
    end
  end)

  map({ "i", "n" }, "<ScrollWheelUp>", function()
    local pos = vim.fn.getmousepos()
    if self.preview_win and pos.winid == self.preview_win then
      self:scroll_preview(-4)
    else
      move_clamped(-3)
    end
  end)

  map({ "i", "n" }, "<Tab>", function()
    if self.multi then
      self:toggle_mark(1)
    else
      self:move(1)
    end
  end)
  map({ "i", "n" }, "<S-Tab>", function()
    if self.multi then
      self:toggle_mark(-1)
    else
      self:move(-1)
    end
  end)

  map({ "i", "n" }, "<C-q>", function()
    self:send_to_quickfix()
  end)

  map({ "i", "n" }, "<C-d>", function()
    local h = self.preview_win and vim.api.nvim_win_is_valid(self.preview_win)
      and vim.api.nvim_win_get_height(self.preview_win) or 12
    self:scroll_preview(math.max(1, math.floor((h - 4) / 2)))
  end)
  map({ "i", "n" }, "<C-u>", function()
    local h = self.preview_win and vim.api.nvim_win_is_valid(self.preview_win)
      and vim.api.nvim_win_get_height(self.preview_win) or 12
    self:scroll_preview(-math.max(1, math.floor((h - 4) / 2)))
  end)

  map({ "i", "n" }, "<Esc>", function() self:close(nil) end)
  map({ "i", "n" }, "<C-c>", function() self:close(nil) end)
  map("n", "q", function() self:close(nil) end)
  for _, lhs in ipairs({ "<C-h>", "<C-j>", "<C-k>", "<C-l>" }) do
    map({ "i", "n" }, lhs, "<Nop>")
  end

  local function on_text_change()
    if self.closed then
      return
    end
    local line_count = vim.api.nvim_buf_line_count(self.buf)
    if line_count > 1 then
      local all = vim.api.nvim_buf_get_lines(self.buf, 0, -1, false)
      local merged = table.concat(all, " ")
      vim.api.nvim_buf_set_lines(self.buf, 0, -1, false, { merged })
      pcall(vim.api.nvim_win_set_cursor, self.win, { 1, #merged })
    end
    local line = vim.api.nvim_buf_get_lines(self.buf, 0, 1, false)[1] or ""
    if line == self.query then
      return
    end
    self.query = line
    if last_picker and self._track_resume then
      last_picker.query = line
    end
    self.cursor = 1
    self.scroll_offset = 1
    self:render()
    if self.on_query then
      self.on_query(self, line)
    end
  end

  vim.api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    buffer = self.buf,
    callback = on_text_change,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = self.buf,
    once = true,
    callback = function()
      self:close(nil)
    end,
  })
end

local function should_preview(opts)
  if vim.o.columns < 88 then
    return false
  end
  return opts.preview == true or type(opts.preview) == "function"
end

local function compute_geometry(opts, use_preview)
  if use_preview then
    local gap = 1
    local total_outer = math.max(60, math.min(130, vim.o.columns - 6))
    local left_outer = math.floor((total_outer - gap) * 0.45)
    local right_outer = total_outer - gap - left_outer
    local left_w = math.max(24, left_outer - 2)
    local right_w = math.max(28, right_outer - 2)
    local actual_total_outer = (left_w + 2) + gap + (right_w + 2)

    local outer_h = opts.height and (opts.height + 2) or math.min(28, vim.o.lines - 6)
    local h = math.max(10, math.min(outer_h - 2, vim.o.lines - 6))

    local row = math.max(0, math.floor((vim.o.lines - (h + 2)) / 2))
    local left_col = math.max(0, math.floor((vim.o.columns - actual_total_outer) / 2))
    local right_col = left_col + left_w + 2 + gap
    return {
      width = left_w,
      height = h,
      row = row,
      col = left_col,
      preview_width = right_w,
      preview_col = right_col,
    }
  end

  local width = opts.width or math.min(72, vim.o.columns - 6)
  local height = opts.height or math.min(22, vim.o.lines - 6)
  local row, col, w, h = float.place(width, height)
  return {
    width = w,
    height = h,
    row = row,
    col = col,
  }
end

function Picker:reposition()
  if self.closed or not self.frame_win or not vim.api.nvim_win_is_valid(self.frame_win) then
    return
  end
  local has_preview = self.preview_win ~= nil and vim.api.nvim_win_is_valid(self.preview_win)
  local geom = compute_geometry(self._layout_opts or {}, has_preview)
  pcall(vim.api.nvim_win_set_config, self.frame_win, {
    relative = "editor",
    row = geom.row,
    col = geom.col,
    width = geom.width,
    height = geom.height,
  })
  if self.win and vim.api.nvim_win_is_valid(self.win) then
    pcall(vim.api.nvim_win_set_config, self.win, {
      relative = "editor",
      row = geom.row + 1 + 2,
      col = geom.col + 1,
      width = geom.width,
      height = 1,
    })
  end
  if has_preview then
    pcall(vim.api.nvim_win_set_config, self.preview_win, {
      relative = "editor",
      row = geom.row,
      col = geom.preview_col,
      width = geom.preview_width,
      height = geom.height,
    })
  end
  self:render()
  if has_preview and self._preview_data then
    self:render_preview_viewport()
  end
end

function M.open(opts)
  opts = opts or {}
  if current then
    current.on_close = nil
    current.on_select = nil
    current:close(nil)
  end
  if not util.has_ui() then
    return nil
  end

  float.ensure_match_hl()

  local use_preview = should_preview(opts)
  local geom = compute_geometry(opts, use_preview)
  local width, height, row, col = geom.width, geom.height, geom.row, geom.col
  local preview_col, preview_width = geom.preview_col, geom.preview_width

  local default_hints = {
    { "enter", "open" },
    { "c-v", "vsplit" },
    { "c-x", "split" },
  }
  if opts.multi then
    default_hints[#default_hints + 1] = { "tab", "mark" }
    default_hints[#default_hints + 1] = { "c-q", "qf" }
  end
  default_hints[#default_hints + 1] = { "esc", "close" }
  local hints = opts.hints or default_hints

  local frame_lines = {}
  for i = 1, height do
    frame_lines[i] = ""
  end

  local frame_buf, frame_win = float.open({
    lines = frame_lines,
    width = width,
    height = height,
    row = row,
    col = col,
    chrome = false,
    scrim = true,
    border = "rounded",
    enter = false,
    focusable = false,
    modifiable = false,
    filetype = "charm_picker_frame",
    zindex = 60,
  })
  if not frame_buf or not frame_win then
    return nil
  end

  local init_q = opts.initial_query or opts.query or ""
  local buf, win = float.open({
    lines = { init_q },
    width = width,
    height = 1,
    row = row + 1 + 2,
    col = col + 1,
    chrome = false,
    border = "none",
    enter = true,
    focusable = true,
    modifiable = true,
    filetype = "charm_picker",
    zindex = 62,
  })
  if not buf or not win then
    float.close(frame_win)
    return nil
  end
  vim.bo[buf].modifiable = true

  local preview_buf, preview_win
  if use_preview then
    local prev_lines = {}
    for i = 1, height do
      prev_lines[i] = ""
    end
    preview_buf, preview_win = float.open({
      lines = prev_lines,
      width = preview_width,
      height = height,
      row = row,
      col = preview_col,
      chrome = false,
      border = "rounded",
      enter = false,
      focusable = true,
      modifiable = false,
      filetype = "charm_preview",
      zindex = 60,
      winhighlight = float.winhl(),
    })
  end

  local self = setmetatable({
    title = opts.title or "pick",
    placeholder = opts.placeholder or "Type to filter",
    hints = hints,
    frame_buf = frame_buf,
    frame_win = frame_win,
    buf = buf,
    win = win,
    preview_buf = preview_buf,
    preview_win = preview_win,
    preview_fn = type(opts.preview) == "function" and opts.preview or nil,
    _preview_item = nil,
    _preview_data = nil,
    _preview_top = 1,
    items = opts.items or {},
    filtered = {},
    query = init_q,
    cursor = 1,
    scroll_offset = 1,
    loading = opts.loading or false,
    live = opts.live == true,
    multi = opts.multi == true,
    marked = {},
    marked_count = 0,
    format = opts.format or function(item)
      return item.text or item.label or item.path or tostring(item)
    end,
    on_close = opts.on_close,
    on_select = opts.on_select,
    on_move = opts.on_move,
    on_query = opts.on_query,
    _last_moved_item = nil,
    _track_resume = opts._track_resume == true,
    _layout_opts = { width = opts.width, height = opts.height },
    _preview_seq = 0,
    _resize_au = nil,
    job = nil,
    closed = false,
  }, Picker)

  current = self
  bind(self)

  for _, w in ipairs({ win, frame_win, preview_win }) do
    if w and vim.api.nvim_win_is_valid(w) then
      vim.api.nvim_create_autocmd("WinClosed", {
        pattern = tostring(w),
        once = true,
        callback = function()
          self:close(nil)
        end,
      })
    end
  end

  self._resize_au = vim.api.nvim_create_autocmd("VimResized", {
    callback = function()
      self:reposition()
    end,
  })
  self:render()
  vim.cmd("startinsert!")
  return self
end

local function remember(fn, args)
  last_picker = {
    fn = fn,
    args = args or {},
    query = "",
  }
end

function M.resume()
  if not last_picker or not last_picker.fn then
    pcall(function()
      require("charm.ui.notify").push("nothing to resume", "info")
    end)
    return
  end
  local saved = {
    fn = last_picker.fn,
    args = last_picker.args,
    query = last_picker.query or "",
  }
  saved.fn(unpack(saved.args))
  if saved.query ~= "" then
    vim.schedule(function()
      if current and not current.closed and vim.api.nvim_buf_is_valid(current.buf) then
        vim.api.nvim_buf_set_lines(current.buf, 0, 1, false, { saved.query })
        current.query = saved.query
        if last_picker then
          last_picker.query = saved.query
        end
        pcall(vim.api.nvim_win_set_cursor, current.win, { 1, #saved.query })
        current:render()
        if current.on_query then
          current.on_query(current, saved.query)
        end
      end
    end)
  end
end

local function edit(path, how, pos)
  layout.open_file(path, how, pos)
end

local function consume(stdout_fn)
  local rest = ""
  return function(_, data)
    if not data or data == "" then
      return
    end
    rest = rest .. data
    local lines = {}
    local last = 1
    while true do
      local nl = rest:find("\n", last, true)
      if not nl then
        break
      end
      lines[#lines + 1] = rest:sub(last, nl - 1)
      last = nl + 1
    end
    rest = rest:sub(last)
    if #lines > 0 then
      vim.schedule(function()
        stdout_fn(lines)
      end)
    end
  end, function()
    if rest ~= "" then
      local leftover = rest
      rest = ""
      vim.schedule(function()
        stdout_fn({ leftover })
      end)
    end
  end
end

function M.files(opts)
  opts = opts or {}
  remember(M.files, { opts })
  local root = opts.cwd or require("charm.tools.git").root() or vim.fn.getcwd()
  root = vim.fn.fnamemodify(root, ":p"):gsub("/$", "")
  local cmd
  if util.executable("rg") then
    cmd = { "rg", "--files", "--hidden", "--glob", "!.git", "--glob", "!**/.git/**", "--color", "never", "--glob", "!**/node_modules/**" }
  elseif util.executable("fd") then
    cmd = { "fd", "--type", "f", "--hidden", "--exclude", ".git", "--exclude", "node_modules" }
  else
    cmd = { "find", ".", "-type", "f", "-not", "-path", "*/.git/*", "-not", "-path", "*/node_modules/*" }
  end
  local picker = M.open({
    title = "files",
    loading = true,
    preview = true,
    multi = true,
    _track_resume = true,
    format = function(item)
      local name = vim.fn.fnamemodify(item.path, ":t")
      local dir = vim.fn.fnamemodify(item.path, ":h")
      if dir == "." or dir == "" then
        return name
      end
      return name .. "  " .. dir
    end,
    on_close = function(res)
      if res and res.item then
        edit(res.item.fullpath or res.item.path, res.how)
      end
    end,
  })
  if not picker then
    return
  end
  local items = {}
  local last_rendered = 0
  local on_lines, flush = consume(function(lines)
    if picker.closed then
      return
    end
    for _, line in ipairs(lines) do
      line = line:gsub("^%./", "")
      if line ~= "" then
        items[#items + 1] = {
          text = line,
          path = line,
          fullpath = root .. "/" .. line,
        }
      end
    end
    if #items - last_rendered >= 80 then
      last_rendered = #items
      picker:set_items(items, true)
      picker.loading = true
    end
  end)
  picker.job = vim.system(cmd, {
    cwd = root,
    text = true,
    stdout = on_lines,
  }, function()
    vim.schedule(function()
      flush()
      if not picker.closed then
        picker:set_items(items, true)
      end
    end)
  end)
end

function M.grep(seed, opts)
  opts = opts or {}
  remember(M.grep, { seed, opts })
  local root = opts.cwd or require("charm.tools.git").root() or vim.fn.getcwd()
  root = vim.fn.fnamemodify(root, ":p"):gsub("/$", "")
  local picker
  local timer
  local function run(query)
    if picker.job then
      pcall(function()
        picker.job:kill(9)
      end)
    end
    if query == "" or not util.executable("rg") then
      picker:set_items({})
      return
    end
    picker.loading = true
    local items = {}
    local on_lines, flush = consume(function(lines)
      if picker.closed then
        return
      end
      for _, line in ipairs(lines) do
        local path, lnum, col, text = line:match("^(.-):(%d+):(%d+):(.*)$")
        if path then
          path = path:gsub("^%./", "")
          items[#items + 1] = {
            text = path .. ":" .. lnum .. "  " .. vim.trim(text),
            path = path,
            fullpath = root .. "/" .. path,
            lnum = tonumber(lnum),
            col = tonumber(col),
          }
          if #items >= 300 then
            break
          end
        end
      end
      picker:set_items(items, true)
      picker.loading = true
    end)
    picker.job = vim.system({
      "rg",
      "--vimgrep",
      "--smart-case",
      "--hidden",
      "--glob",
      "!.git",
      "--color",
      "never",
      "--max-columns",
      "240",
      "--",
      query,
    }, { cwd = root, text = true, stdout = on_lines }, function()
      vim.schedule(function()
        flush()
        if not picker.closed then
          picker.loading = false
          picker:set_items(items, true)
        end
      end)
    end)
  end
  picker = M.open({
    title = "grep",
    placeholder = "Type to search",
    loading = false,
    live = true,
    preview = true,
    multi = true,
    _track_resume = true,
    on_query = function(_, query)
      if timer then
        pcall(vim.fn.timer_stop, timer)
      end
      timer = vim.fn.timer_start(90, function()
        if picker.closed then
          return
        end
        run(query)
      end)
    end,
    on_close = function(res)
      if timer then
        pcall(vim.fn.timer_stop, timer)
      end
      if res and res.item and (res.item.fullpath or res.item.path) then
        edit(res.item.fullpath or res.item.path, res.how, {
          lnum = res.item.lnum,
          col = res.item.col,
        })
      end
    end,
  })
  if picker and seed and seed ~= "" then
    vim.api.nvim_buf_set_lines(picker.buf, 0, -1, false, { seed })
    picker.query = seed
    if last_picker then
      last_picker.query = seed
    end
    run(seed)
  end
end

function M.grep_word()
  local word = vim.fn.expand("<cword>")
  M.grep(word)
end

function M.buffers()
  remember(M.buffers, {})
  local function build_items()
    local items = {}
    local cur = vim.api.nvim_get_current_buf()
    for _, info in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
      local name = info.name ~= "" and util.relpath(info.name) or "[unnamed]"
      local mod = vim.bo[info.bufnr].modified
      items[#items + 1] = {
        text = name,
        buf = info.bufnr,
        path = info.name,
        fullpath = info.name,
        current = info.bufnr == cur,
        sub = mod and "[+]" or ("#" .. info.bufnr),
        sub_hl = mod and "CharmWarn" or "CharmFaint",
      }
    end
    return items
  end

  local picker
  picker = M.open({
    title = "buffers",
    items = build_items(),
    preview = true,
    _track_resume = true,
    hints = {
      { "enter", "open" },
      { "c-v", "vsplit" },
      { "m-d", "del" },
      { "esc", "close" },
    },
    format = function(item)
      return (item.current and "● " or "  ") .. item.text
    end,
    on_close = function(res)
      if res and res.item and vim.api.nvim_buf_is_valid(res.item.buf) then
        layout.open_buf(res.item.buf, res.how)
      end
    end,
  })
  if not picker then
    return
  end

  local function delete_selected()
    local item = picker:chosen()
    if not item or not item.buf or not vim.api.nvim_buf_is_valid(item.buf) then
      return
    end
    if vim.bo[item.buf].modified then
      pcall(function()
        require("charm.ui.notify").push("buffer has unsaved changes", "warn")
      end)
      return
    end
    pcall(vim.api.nvim_buf_delete, item.buf, { force = false })
    picker:set_items(build_items(), true)
  end

  vim.keymap.set({ "i", "n" }, "<M-d>", delete_selected, { buffer = picker.buf, nowait = true, silent = true })
  vim.keymap.set("n", "dd", delete_selected, { buffer = picker.buf, nowait = true, silent = true })
end

function M.recent_list()
  local raw = util.read_json(util.data_dir() .. "/recent.json") or {}
  local out = {}
  local seen = {}
  for _, entry in ipairs(raw) do
    local path, ts
    if type(entry) == "table" then
      path = entry.path
      ts = entry.time
    elseif type(entry) == "string" then
      path = entry
      ts = nil
    end
    if path and path ~= "" and not seen[path] and vim.fn.filereadable(path) == 1 then
      seen[path] = true
      out[#out + 1] = { path = path, time = ts }
    end
  end
  return out
end

function M.recent()
  remember(M.recent, {})
  local entries = M.recent_list()
  local items = {}
  for _, entry in ipairs(entries) do
    items[#items + 1] = {
      text = util.relpath(entry.path),
      path = entry.path,
      fullpath = entry.path,
      sub = util.relative_time(entry.time),
    }
  end
  M.open({
    title = "recent",
    items = items,
    preview = true,
    multi = true,
    _track_resume = true,
    on_close = function(res)
      if res and res.item then
        edit(res.item.fullpath or res.item.path, res.how)
      end
    end,
  })
end

function M.project_list()
  local raw = util.read_json(util.data_dir() .. "/projects.json") or {}
  local out = {}
  local seen = {}
  for _, entry in ipairs(raw) do
    local path, ts
    if type(entry) == "table" then
      path = entry.path
      ts = entry.time
    elseif type(entry) == "string" then
      path = entry
      ts = nil
    end
    if path and path ~= "" then
      path = vim.fn.fnamemodify(path, ":p"):gsub("/$", "")
      if not seen[path] and vim.fn.isdirectory(path) == 1 then
        seen[path] = true
        out[#out + 1] = { path = path, time = ts }
      end
    end
  end
  return out
end

function M.projects()
  remember(M.projects, {})
  local entries = M.project_list()
  local items = {}
  for _, entry in ipairs(entries) do
    local name = vim.fn.fnamemodify(entry.path, ":t")
    local parent = vim.fn.fnamemodify(entry.path, ":h:~")
    items[#items + 1] = {
      text = name .. "  " .. parent,
      path = entry.path,
      fullpath = entry.path,
      no_icon = true,
      sub = util.relative_time(entry.time),
    }
  end
  M.open({
    title = "projects",
    items = items,
    preview = false,
    _track_resume = true,
    hints = {
      { "enter", "switch" },
      { "esc", "close" },
    },
    on_close = function(res)
      if res and res.item and res.item.fullpath then
        vim.cmd.cd(res.item.fullpath)
        M.track_project(res.item.fullpath)
        M.files({ cwd = res.item.fullpath })
      end
    end,
  })
end

function M.diagnostics(buf_only)
  remember(M.diagnostics, { buf_only })
  local items = {}
  local target = buf_only and 0 or nil
  local sev_labels = { "E", "W", "I", "H" }
  local sev_hl = { "CharmError", "CharmWarn", "CharmInfo", "CharmFaint" }
  for _, d in ipairs(vim.diagnostic.get(target)) do
    local bname = vim.api.nvim_buf_is_valid(d.bufnr) and vim.api.nvim_buf_get_name(d.bufnr) or ""
    local name = bname ~= "" and util.relpath(bname) or "?"
    local sev = sev_labels[d.severity] or "I"
    local msg = (d.message or ""):gsub("\n", " ")
    items[#items + 1] = {
      text = sev .. "  " .. name .. ":" .. (d.lnum + 1) .. "  " .. msg,
      buf = d.bufnr,
      path = bname,
      fullpath = bname,
      lnum = d.lnum + 1,
      col = d.col or 0,
      sub = d.source or sev,
      sub_hl = sev_hl[d.severity] or "CharmFaint",
    }
  end
  M.open({
    title = buf_only and "buffer diagnostics" or "diagnostics",
    items = items,
    preview = true,
    multi = true,
    _track_resume = true,
    on_close = function(res)
      if res and res.item and vim.api.nvim_buf_is_valid(res.item.buf) then
        layout.open_buf(res.item.buf, res.how)
        local total = vim.api.nvim_buf_line_count(0)
        local lnum = math.max(1, math.min(res.item.lnum or 1, total))
        pcall(vim.api.nvim_win_set_cursor, 0, { lnum, math.max(0, res.item.col or 0) })
        pcall(vim.cmd, "normal! zz")
      end
    end,
  })
end

function M.git_status()
  remember(M.git_status, {})
  local git = require("charm.tools.git")
  local opened = false
  local function show()
    if opened then
      return
    end
    opened = true
    local root = git.root() or vim.fn.getcwd()
    root = vim.fn.fnamemodify(root, ":p"):gsub("/$", "")
    local raw = git.status_items()
    local items = {}
    for _, it in ipairs(raw) do
      local st = vim.trim(it.status or "")
      local st_hl = "CharmGitMod"
      if st:find("?", 1, true) or st:find("A", 1, true) then
        st_hl = "CharmGitAdd"
      elseif st:find("D", 1, true) then
        st_hl = "CharmGitDel"
      end
      items[#items + 1] = {
        text = it.path,
        path = it.path,
        fullpath = root .. "/" .. it.path,
        status = it.status,
        sub = st,
        sub_hl = st_hl,
      }
    end
    local diff_cache = {}
    M.open({
      title = "git",
      items = items,
      multi = true,
      _track_resume = true,
      preview = function(item, cb)
        if item.status and item.status:find("?", 1, true) then
          return default_preview(item)
        end
        if diff_cache[item.path] then
          local lines = diff_cache[item.path]
          if #lines == 0 then
            return default_preview(item)
          end
          return lines, "diff", nil, vim.fn.fnamemodify(item.path, ":t")
        end
        cb({ " loading diff…" }, nil, nil, vim.fn.fnamemodify(item.path, ":t"))
        vim.system({ "git", "-C", root, "diff", "--", item.path }, { text = true }, function(obj)
          local out = (obj.stdout and obj.stdout ~= "") and vim.split(obj.stdout, "\n", { plain = true }) or {}
          if #out > 0 then
            diff_cache[item.path] = out
            vim.schedule(function()
              cb(out, "diff", nil, vim.fn.fnamemodify(item.path, ":t"))
            end)
            return
          end
          vim.system({ "git", "-C", root, "diff", "--cached", "--", item.path }, { text = true }, function(obj2)
            local out2 = (obj2.stdout and obj2.stdout ~= "") and vim.split(obj2.stdout, "\n", { plain = true }) or {}
            diff_cache[item.path] = out2
            vim.schedule(function()
              if #out2 == 0 then
                cb(default_preview(item))
              else
                cb(out2, "diff", nil, vim.fn.fnamemodify(item.path, ":t"))
              end
            end)
          end)
        end)
        return nil
      end,
      on_close = function(res)
        if res and res.item then
          edit(res.item.fullpath or (root .. "/" .. res.item.path), res.how)
        end
      end,
    })
  end

  local info = debug.getinfo(git.refresh, "u")
  if info and (info.isvararg or (info.nparams or 0) >= 2) then
    git.refresh(true, show)
  else
    git.refresh(true)
    vim.defer_fn(show, 80)
  end
end

function M.git_log()
  remember(M.git_log, {})
  local git = require("charm.tools.git")
  local root = git.root() or vim.fn.getcwd()
  git.log_items(function(raw)
    local items = {}
    for _, it in ipairs(raw) do
      items[#items + 1] = {
        text = it.text,
        hash = it.hash,
        author = it.author,
        no_icon = true,
        sub = it.author or "",
      }
    end
    local show_cache = {}
    M.open({
      title = "log",
      items = items,
      _track_resume = true,
      hints = {
        { "enter", "show" },
        { "esc", "close" },
      },
      preview = function(item, cb)
        if show_cache[item.hash] then
          return show_cache[item.hash], "git", nil, item.hash
        end
        cb({ " loading commit…" }, nil, nil, item.hash)
        vim.system({ "git", "-C", root, "show", "--stat", item.hash }, { text = true }, function(obj)
          local lines = vim.split(obj.stdout or obj.stderr or "", "\n", { plain = true })
          show_cache[item.hash] = lines
          vim.schedule(function()
            cb(lines, "git", nil, item.hash)
          end)
        end)
        return nil
      end,
      on_close = function(res)
        if not res or not res.item then
          return
        end
        vim.system({ "git", "-C", root, "show", "--stat", res.item.hash }, { text = true }, function(obj)
          vim.schedule(function()
            local lines = vim.split(obj.stdout or obj.stderr or "", "\n", { trimempty = false })
            modal.viewer({
              title = res.item.hash,
              lines = lines,
              filetype = "git",
            })
          end)
        end)
      end,
    })
  end)
end

function M.marks()
  remember(M.marks, {})
  local items = {}
  local cur_buf = vim.api.nvim_get_current_buf()
  local cur_name = vim.api.nvim_buf_get_name(cur_buf)
  local function add(list, global)
    for _, mark in ipairs(list) do
      local m = mark.mark
      if m and m:match("^'[a-zA-Z]$") then
        local file = mark.file and mark.file ~= "" and vim.fn.fnamemodify(mark.file, ":p") or cur_name
        local lnum = mark.pos and mark.pos[2] or 1
        local col = mark.pos and mark.pos[3] or 1
        local rel = file ~= "" and util.relpath(file) or "[buffer]"
        items[#items + 1] = {
          text = m:sub(2) .. "  " .. rel .. ":" .. lnum,
          mark = m,
          global = global,
          path = rel,
          fullpath = file,
          buf = not global and cur_buf or nil,
          lnum = lnum,
          col = col,
          sub = global and "global" or "local",
        }
      end
    end
  end
  add(vim.fn.getmarklist(cur_buf), false)
  add(vim.fn.getmarklist(), true)
  M.open({
    title = "marks",
    items = items,
    preview = true,
    _track_resume = true,
    on_close = function(res)
      if res and res.item then
        if res.item.buf and vim.api.nvim_buf_is_valid(res.item.buf) then
          layout.open_buf(res.item.buf, res.how)
          local total = vim.api.nvim_buf_line_count(0)
          local lnum = math.max(1, math.min(res.item.lnum or 1, total))
          local col = math.max(0, (res.item.col or 1) - 1)
          pcall(vim.api.nvim_win_set_cursor, 0, { lnum, col })
          pcall(vim.cmd, "normal! zz")
        elseif res.item.fullpath and res.item.fullpath ~= "" then
          layout.open_file(res.item.fullpath, res.how, {
            lnum = res.item.lnum,
            col = res.item.col,
          })
        else
          layout.ensure_editor_win()
          pcall(vim.cmd, "normal! `" .. res.item.mark:sub(2))
        end
      end
    end,
  })
end

function M.jumps()
  remember(M.jumps, {})
  local list = vim.fn.getjumplist()
  local items = {}
  local jumps = list[1] or {}
  for i = #jumps, 1, -1 do
    local j = jumps[i]
    local buf = j.bufnr
    if vim.api.nvim_buf_is_valid(buf) then
      local bname = vim.api.nvim_buf_get_name(buf)
      local name = bname ~= "" and util.relpath(bname) or ("[buf " .. buf .. "]")
      items[#items + 1] = {
        text = name .. ":" .. (j.lnum or 1),
        buf = buf,
        path = bname,
        fullpath = bname,
        lnum = j.lnum or 1,
        col = j.col or 0,
      }
    end
  end
  M.open({
    title = "jumps",
    items = items,
    preview = true,
    _track_resume = true,
    on_close = function(res)
      if res and res.item and vim.api.nvim_buf_is_valid(res.item.buf) then
        layout.open_buf(res.item.buf, res.how)
        local total = vim.api.nvim_buf_line_count(0)
        local lnum = math.max(1, math.min(res.item.lnum or 1, total))
        pcall(vim.api.nvim_win_set_cursor, 0, { lnum, math.max(0, res.item.col or 0) })
        pcall(vim.cmd, "normal! zz")
      end
    end,
  })
end

function M.commands()
  remember(M.commands, {})
  local items = {}
  for name, cmd in pairs(vim.api.nvim_get_commands({})) do
    if cmd.nargs ~= nil then
      local nargs = tostring(cmd.nargs)
      items[#items + 1] = {
        text = name .. (cmd.definition and cmd.definition ~= "" and ("  " .. cmd.definition) or ""),
        command = name,
        nargs = nargs,
        no_icon = true,
        sub = nargs ~= "0" and ("args:" .. nargs) or "",
      }
    end
  end
  table.sort(items, function(a, b)
    return a.command < b.command
  end)
  M.open({
    title = "commands",
    items = items,
    preview = false,
    _track_resume = true,
    hints = {
      { "enter", "run" },
      { "esc", "close" },
    },
    on_close = function(res)
      if res and res.item then
        local nargs = res.item.nargs
        if nargs == "1" or nargs == "+" then
          local keys = vim.api.nvim_replace_termcodes(":" .. res.item.command .. " ", true, false, true)
          vim.api.nvim_feedkeys(keys, "n", false)
        else
          local ok, err = pcall(vim.cmd, res.item.command)
          if not ok then
            pcall(function()
              require("charm.ui.notify").push(tostring(err), "fail")
            end)
          end
        end
      end
    end,
  })
end

function M.keymaps()
  remember(M.keymaps, {})
  local items = {}
  local modes = { "n", "i", "v", "x", "t", "o" }
  local cur_buf = vim.api.nvim_get_current_buf()
  local seen = {}

  local function collect(list, is_buf)
    for _, km in ipairs(list) do
      local key = km.mode .. "\0" .. km.lhs .. "\0" .. (is_buf and "b" or "g")
      if not seen[key] then
        seen[key] = true
        local desc = km.desc or km.rhs or "<lua>"
        items[#items + 1] = {
          text = km.lhs .. "  " .. desc,
          lhs = km.lhs,
          rhs = km.rhs or "<lua callback>",
          desc = km.desc or "",
          mode = km.mode,
          is_buf = is_buf,
          no_icon = true,
          sub = "[" .. km.mode .. "]" .. (is_buf and " buf" or ""),
        }
      end
    end
  end

  for _, m in ipairs(modes) do
    collect(vim.api.nvim_buf_get_keymap(cur_buf, m), true)
    collect(vim.api.nvim_get_keymap(m), false)
  end

  M.open({
    title = "keymaps",
    items = items,
    preview = false,
    _track_resume = true,
    hints = {
      { "enter", "run" },
      { "esc", "close" },
    },
    on_close = function(res)
      if res and res.item and res.item.mode == "n" then
        local keys = vim.api.nvim_replace_termcodes(res.item.lhs, true, false, true)
        vim.api.nvim_feedkeys(keys, "m", false)
      end
    end,
  })
end

function M.highlights()
  remember(M.highlights, {})
  local names = vim.fn.getcompletion("", "highlight")
  table.sort(names)
  local items = {}
  for _, name in ipairs(names) do
    local ok, def = pcall(vim.api.nvim_get_hl, 0, { name = name, link = true })
    local sub = ""
    if ok and def then
      if def.link then
        sub = "→ " .. def.link
      elseif def.fg then
        sub = string.format("#%06X", def.fg)
      end
    end
    items[#items + 1] = {
      text = name,
      hl_name = name,
      no_icon = true,
      sub = sub,
    }
  end
  M.open({
    title = "highlights",
    items = items,
    preview = false,
    _track_resume = true,
    hints = {
      { "enter", "yank" },
      { "esc", "close" },
    },
    on_close = function(res)
      if res and res.item then
        pcall(vim.fn.setreg, '"', res.item.hl_name)
        pcall(vim.fn.setreg, "+", res.item.hl_name)
        pcall(function()
          require("charm.ui.notify").push("yanked " .. res.item.hl_name, "okay")
        end)
      end
    end,
  })
end

function M.help_tags()
  remember(M.help_tags, {})
  local tag_files = vim.api.nvim_get_runtime_file("doc/tags", true)
  local items = {}
  local seen = {}
  for _, tf in ipairs(tag_files) do
    local dir = vim.fn.fnamemodify(tf, ":h")
    local ok, lines = pcall(vim.fn.readfile, tf)
    if ok and lines then
      for _, line in ipairs(lines) do
        local tag, file, pat = line:match("^([^\t]+)\t([^\t]+)\t(.+)$")
        if tag and not seen[tag] then
          seen[tag] = true
          items[#items + 1] = {
            text = tag,
            tag = tag,
            doc_file = dir .. "/" .. file,
            doc_pat = pat,
            no_icon = true,
            sub = file,
          }
        end
      end
    end
  end
  table.sort(items, function(a, b)
    return a.tag < b.tag
  end)
  M.open({
    title = "help",
    items = items,
    _track_resume = true,
    hints = {
      { "enter", "help" },
      { "c-v", "vsplit" },
      { "esc", "close" },
    },
    preview = function(item)
      if not item.doc_file or vim.fn.filereadable(item.doc_file) == 0 then
        return { " (help file not found)" }, nil, nil, item.tag
      end
      local ok, lines = pcall(vim.fn.readfile, item.doc_file)
      if not ok or not lines then
        return { " (unreadable help file)" }, nil, nil, item.tag
      end
      local needle = "*" .. item.tag .. "*"
      local hl_line = 1
      for idx, l in ipairs(lines) do
        if l:find(needle, 1, true) then
          hl_line = idx
          break
        end
      end
      local start_i = math.max(1, hl_line - 10)
      local end_i = math.min(#lines, start_i + 120)
      local slice = {}
      for i = start_i, end_i do
        slice[#slice + 1] = lines[i]
      end
      return slice, "help", hl_line - start_i + 1, item.sub or item.tag
    end,
    on_close = function(res)
      if res and res.item then
        local cmd = res.how == "vsplit" and "vert help " or (res.how == "tab" and "tab help " or "help ")
        pcall(vim.cmd, cmd .. res.item.tag)
      end
    end,
  })
end

function M.select(items, opts, on_choice)
  opts = opts or {}
  local format = opts.format_item or tostring
  local rows = {}
  for i, item in ipairs(items) do
    rows[i] = { text = format(item), item = item, index = i }
  end
  if not util.has_ui() then
    on_choice(items[1], 1)
    return
  end
  M.open({
    title = (opts.prompt or "select"):gsub("[:%s]+$", ""),
    items = rows,
    preview = false,
    hints = {
      { "enter", "choose" },
      { "esc", "cancel" },
    },
    on_close = function(res)
      if res and res.item then
        on_choice(res.item.item, res.item.index)
      else
        on_choice(nil, nil)
      end
    end,
  })
end

function M.track(path)
  if not path or path == "" or vim.fn.filereadable(path) == 0 then
    return
  end
  path = vim.fn.fnamemodify(path, ":p")
  local file = util.data_dir() .. "/recent.json"
  local raw = util.read_json(file) or {}
  local next_list = { { path = path, time = os.time() } }
  for _, old in ipairs(raw) do
    local p = type(old) == "table" and old.path or old
    local t = type(old) == "table" and old.time or nil
    if type(p) == "string" and p ~= path and #next_list < 50 then
      next_list[#next_list + 1] = { path = p, time = t }
    end
  end
  util.write_json(file, next_list)
end

function M.track_project(dir)
  dir = dir or vim.fn.getcwd()
  if not dir or dir == "" or vim.fn.isdirectory(dir) == 0 then
    return
  end
  dir = vim.fn.fnamemodify(dir, ":p"):gsub("/$", "")
  local file = util.data_dir() .. "/projects.json"
  local raw = util.read_json(file) or {}
  local next_list = { { path = dir, time = os.time() } }
  for _, old in ipairs(raw) do
    local p = type(old) == "table" and old.path or old
    local t = type(old) == "table" and old.time or nil
    if type(p) == "string" then
      p = vim.fn.fnamemodify(p, ":p"):gsub("/$", "")
      if p ~= dir and #next_list < 30 then
        next_list[#next_list + 1] = { path = p, time = t }
      end
    end
  end
  util.write_json(file, next_list)
end

function M.setup()
  vim.ui.select = M.select
  vim.ui.input = function(opts, on_confirm)
    require("charm.ui.input").ask(opts, on_confirm)
  end
  local group = vim.api.nvim_create_augroup("charm_recent", { clear = true })
  vim.api.nvim_create_autocmd("BufEnter", {
    group = group,
    callback = function(ev)
      if vim.bo[ev.buf].buftype == "" then
        M.track(vim.api.nvim_buf_get_name(ev.buf))
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "VimEnter", "DirChanged" }, {
    group = group,
    callback = function()
      local ok, git = pcall(require, "charm.tools.git")
      local root = ok and git.root() or vim.fn.getcwd()
      M.track_project(root)
    end,
  })
end

return M
