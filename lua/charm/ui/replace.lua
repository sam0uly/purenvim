local float = require("charm.ui.float")
local kitty = require("charm.theme.kitty")
local layout = require("charm.core.layout")
local modal = require("charm.ui.modal")
local notify = require("charm.ui.notify")
local util = require("charm.core.util")

local M = {}

local current = nil

local left_ns = vim.api.nvim_create_namespace("charm_replace_left")
local input_ns = vim.api.nvim_create_namespace("charm_replace_input")
local preview_ns = vim.api.nvim_create_namespace("charm_replace_preview")
local right_crayon_ns = vim.api.nvim_create_namespace("charm_replace_preview_crayon")

local MAX_MATCHES = 2000
local DEBOUNCE_MS = 80
local FIELD_PREFIX_W = 12 -- " Find:    > " (12 display cols)

local ReplaceUI = {}
ReplaceUI.__index = ReplaceUI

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

local function resolve_target_buf()
  local cur_win = vim.api.nvim_get_current_win()
  if layout.is_editor_win(cur_win) then
    return vim.api.nvim_win_get_buf(cur_win), cur_win
  end
  local wins = layout.editor_wins()
  if #wins > 0 then
    return vim.api.nvim_win_get_buf(wins[1]), wins[1]
  end
  return vim.api.nvim_get_current_buf(), cur_win
end

local function is_case_sensitive(query, case_mode)
  if case_mode == "exact" then
    return true
  end
  return query ~= query:lower()
end

local function find_line_submatches(line, query, case_mode, is_regex)
  if not query or query == "" or not line or line == "" then
    return {}
  end

  local sensitive = is_case_sensitive(query, case_mode)
  local out = {}

  if is_regex then
    local prefix = sensitive and "\\C\\v" or "\\c\\v"
    local ok, re = pcall(vim.regex, prefix .. query)
    if not ok or not re then
      return nil, "invalid regex"
    end
    local offset = 0
    local len = #line
    while offset <= len do
      local sub = line:sub(offset + 1)
      local s, e = re:match_str(sub)
      if not s then
        break
      end
      local abs_s = offset + s
      local abs_e = offset + e
      if abs_e > abs_s then
        out[#out + 1] = {
          start = abs_s,
          finish = abs_e,
          text = line:sub(abs_s + 1, abs_e),
        }
        offset = abs_e
      else
        offset = abs_s + 1
      end
    end
    return out, nil
  end

  -- Plain / fixed-strings search
  if sensitive then
    local pos = 1
    local qlen = #query
    while pos <= #line do
      local s, e = line:find(query, pos, true)
      if not s then
        break
      end
      out[#out + 1] = {
        start = s - 1,
        finish = e,
        text = line:sub(s, e),
      }
      pos = e + 1
      if qlen == 0 then
        break
      end
    end
    return out, nil
  end

  local lower_line = line:lower()
  local lower_q = query:lower()
  if #lower_line == #line then
    local pos = 1
    local qlen = #lower_q
    while pos <= #lower_line do
      local s, e = lower_line:find(lower_q, pos, true)
      if not s then
        break
      end
      out[#out + 1] = {
        start = s - 1,
        finish = e,
        text = line:sub(s, e),
      }
      pos = e + 1
      if qlen == 0 then
        break
      end
    end
    return out, nil
  end

  -- Unicode byte-length-changing fallback via vim.regex very-nomagic
  local escaped = vim.fn.escape(query, "\\")
  local ok, re = pcall(vim.regex, "\\c\\V" .. escaped)
  if not ok or not re then
    return out, nil
  end
  local offset = 0
  local len = #line
  while offset <= len do
    local sub = line:sub(offset + 1)
    local s, e = re:match_str(sub)
    if not s then
      break
    end
    local abs_s = offset + s
    local abs_e = offset + e
    if abs_e > abs_s then
      out[#out + 1] = {
        start = abs_s,
        finish = abs_e,
        text = line:sub(abs_s + 1, abs_e),
      }
      offset = abs_e
    else
      offset = abs_s + 1
    end
  end
  return out, nil
end

local function expand_replacement(replacement, matched_text, is_regex)
  if not is_regex or replacement == "" then
    return replacement
  end
  local out = replacement:gsub("%$([%$0&])", function(tok)
    if tok == "$" then
      return "$"
    end
    return matched_text
  end)
  return out
end

local function apply_line_replacement(line, submatches, replacement, is_regex)
  if not submatches or #submatches == 0 then
    return line
  end
  local sorted = {}
  for i = 1, #submatches do
    sorted[i] = submatches[i]
  end
  table.sort(sorted, function(a, b)
    return a.start > b.start
  end)

  local result = line
  for _, sm in ipairs(sorted) do
    local s = math.max(0, math.min(sm.start, #result))
    local e = math.max(s, math.min(sm.finish, #result))
    local matched = result:sub(s + 1, e)
    local rep = expand_replacement(replacement, matched, is_regex)
    result = result:sub(1, s) .. rep .. result:sub(e + 1)
  end
  return result
end

local function read_file_lines_raw(path)
  local f = io.open(path, "rb")
  if not f then
    return nil, "\n", false
  end
  local data = f:read("*a")
  f:close()
  if not data then
    return {}, "\n", false
  end
  local crlf = data:find("\r\n", 1, true) ~= nil
  local eol = crlf and "\r\n" or "\n"
  local trailing_nl = data:sub(-1) == "\n"
  local normalized = data:gsub("\r\n", "\n")
  if trailing_nl then
    normalized = normalized:sub(1, -2)
  end
  if normalized == "" and not trailing_nl then
    return {}, eol, false
  end
  local lines = vim.split(normalized, "\n", { plain = true })
  return lines, eol, trailing_nl
end

local function write_file_atomic(path, lines, eol, trailing_nl)
  local content = table.concat(lines, eol) .. (trailing_nl and eol or "")
  local tmp = string.format("%s.charm_replace.%d.%d", path, vim.fn.getpid(), math.random(1000, 9999))
  local f = io.open(tmp, "wb")
  if f then
    local ok_w = f:write(content)
    f:close()
    if ok_w then
      local ok_r = vim.uv.fs_rename(tmp, path)
      if ok_r then
        return true
      end
    end
    pcall(vim.uv.fs_unlink, tmp)
  end
  -- Fallback direct write
  local df = io.open(path, "wb")
  if not df then
    return false
  end
  local ok_dw = df:write(content)
  df:close()
  return ok_dw ~= nil
end

local function read_preview_context(match_item, ctx_before, ctx_after)
  if not match_item then
    return nil
  end
  local lnum = match_item.lnum or 1
  local start_lnum = math.max(1, lnum - ctx_before)
  local end_lnum = lnum + ctx_after

  if match_item.buf and vim.api.nvim_buf_is_valid(match_item.buf) and vim.api.nvim_buf_is_loaded(match_item.buf) then
    local total = vim.api.nvim_buf_line_count(match_item.buf)
    local clamped_end = math.min(total, end_lnum)
    local lines = vim.api.nvim_buf_get_lines(match_item.buf, start_lnum - 1, clamped_end, false)
    return {
      lines = lines,
      start_lnum = start_lnum,
      target_lnum = lnum,
      ft = vim.bo[match_item.buf].filetype,
    }
  end

  local path = match_item.fullpath or match_item.path
  if not path or path == "" then
    return nil
  end

  -- Check if file is already loaded in a buffer
  local bufnr = vim.fn.bufnr(path)
  if bufnr ~= -1 and vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) then
    local total = vim.api.nvim_buf_line_count(bufnr)
    local clamped_end = math.min(total, end_lnum)
    local lines = vim.api.nvim_buf_get_lines(bufnr, start_lnum - 1, clamped_end, false)
    return {
      lines = lines,
      start_lnum = start_lnum,
      target_lnum = lnum,
      ft = vim.bo[bufnr].filetype,
    }
  end

  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local lines = {}
  local idx = 0
  for line in f:lines() do
    idx = idx + 1
    if idx >= start_lnum and idx <= end_lnum then
      lines[#lines + 1] = line:gsub("\r$", "")
    elseif idx > end_lnum then
      break
    end
  end
  f:close()
  local ft = vim.filetype.match({ filename = path })
  return {
    lines = lines,
    start_lnum = start_lnum,
    target_lnum = lnum,
    ft = ft,
  }
end

local function compute_geometry()
  local use_preview = vim.o.columns >= 88
  local h = math.max(14, math.min(30, vim.o.lines - 6))
  if use_preview then
    local gap = 1
    local total_outer = math.max(70, math.min(138, vim.o.columns - 6))
    local left_outer = math.floor((total_outer - gap) * 0.43)
    local right_outer = total_outer - gap - left_outer
    local left_w = math.max(30, left_outer - 2)
    local right_w = math.max(34, right_outer - 2)
    local actual_total = (left_w + 2) + gap + (right_w + 2)
    local row = math.max(0, math.floor((vim.o.lines - (h + 2)) / 2))
    local left_col = math.max(0, math.floor((vim.o.columns - actual_total) / 2))
    local right_col = left_col + left_w + 2 + gap
    return {
      use_preview = true,
      row = row,
      left_col = left_col,
      left_w = left_w,
      right_col = right_col,
      right_w = right_w,
      height = h,
    }
  end

  local w = math.max(32, math.min(76, vim.o.columns - 6))
  local row, col, pw, ph = float.place(w, h)
  return {
    use_preview = false,
    row = row,
    left_col = col,
    left_w = pw,
    height = ph,
  }
end

function ReplaceUI:fields()
  if self.scope == "project" then
    return { "find", "replace", "glob" }
  end
  return { "find", "replace" }
end

function ReplaceUI:field_row0(name)
  if name == "find" then
    return 1
  elseif name == "replace" then
    return 2
  elseif name == "glob" and self.scope == "project" then
    return 3
  end
  return 1
end

function ReplaceUI:pills_row0()
  return self.scope == "project" and 4 or 3
end

function ReplaceUI:list_start_row0()
  return self:pills_row0() + 2 -- 1 divider row below pills
end

function ReplaceUI:field_value(name)
  if name == "find" then
    return self.query
  elseif name == "replace" then
    return self.replacement
  elseif name == "glob" then
    return self.glob
  end
  return ""
end

function ReplaceUI:set_field_value(name, val)
  if name == "find" then
    self.query = val
  elseif name == "replace" then
    self.replacement = val
  elseif name == "glob" then
    self.glob = val
  end
end

function ReplaceUI:selected_match()
  if #self.match_indices == 0 then
    return nil
  end
  local row_idx = self.match_indices[self.cursor]
  local entry = row_idx and self.rows[row_idx] or nil
  return entry and entry.match or nil
end

function ReplaceUI:count_selected()
  local matches = 0
  local occs = 0
  local files = {}
  local file_count = 0
  for _, m in ipairs(self.matches) do
    if m.checked then
      matches = matches + 1
      occs = occs + math.max(1, #(m.submatches or {}))
      local key = m.fullpath or tostring(m.buf or "")
      if not files[key] then
        files[key] = true
        file_count = file_count + 1
      end
    end
  end
  return matches, occs, file_count
end

function ReplaceUI:rebuild_rows()
  local groups = {}
  local order = {}
  for _, m in ipairs(self.matches) do
    local key = m.fullpath or ("buf:" .. tostring(m.buf or 0))
    if not groups[key] then
      groups[key] = {
        key = key,
        label = m.relpath or m.filename or "[Buffer]",
        fullpath = m.fullpath,
        buf = m.buf,
        items = {},
      }
      order[#order + 1] = key
    end
    groups[key].items[#groups[key].items + 1] = m
  end

  local rows = {}
  local match_indices = {}
  for _, key in ipairs(order) do
    local g = groups[key]
    local header_idx = #rows + 1
    rows[header_idx] = {
      kind = "header",
      group = g,
      label = g.label,
      fullpath = g.fullpath,
      count = #g.items,
    }
    for i, m in ipairs(g.items) do
      local idx = #rows + 1
      rows[idx] = {
        kind = "match",
        match = m,
        header_idx = header_idx,
        is_first_in_group = i == 1,
      }
      match_indices[#match_indices + 1] = idx
    end
  end

  self.rows = rows
  self.match_indices = match_indices
  if #match_indices == 0 then
    self.cursor = 1
    self.scroll_offset = 1
  else
    self.cursor = math.max(1, math.min(self.cursor, #match_indices))
  end
end

function ReplaceUI:stop_search()
  if self._debounce then
    pcall(self._debounce.stop, self._debounce)
    if not self._debounce:is_closing() then
      pcall(self._debounce.close, self._debounce)
    end
    self._debounce = nil
  end
  if self._job then
    pcall(function()
      self._job:kill(9)
    end)
    self._job = nil
  end
end

function ReplaceUI:search_buffer()
  self._search_seq = (self._search_seq or 0) + 1
  self.loading = false
  self.search_err = nil
  self.capped = false
  self.matches = {}

  if self.query == "" then
    self:rebuild_rows()
    self:render()
    return
  end

  local buf = self.target_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    self:rebuild_rows()
    self:render()
    return
  end

  local name = vim.api.nvim_buf_get_name(buf)
  local rel = name ~= "" and util.relpath(name, self.cwd) or ("[Buffer " .. buf .. "]")
  local fname = name ~= "" and vim.fn.fnamemodify(name, ":t") or rel
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)

  local out = {}
  for lnum, line in ipairs(lines) do
    local subs, err = find_line_submatches(line, self.query, self.case_mode, self.regex)
    if err then
      self.search_err = err
      break
    end
    if subs and #subs > 0 then
      out[#out + 1] = {
        buf = buf,
        fullpath = name ~= "" and name or nil,
        relpath = rel,
        filename = fname,
        lnum = lnum,
        col = (subs[1].start or 0) + 1,
        line = line,
        submatches = subs,
        checked = true,
      }
      if #out >= MAX_MATCHES then
        self.capped = true
        break
      end
    end
  end

  self.matches = out
  self.cursor = 1
  self.scroll_offset = 1
  self:rebuild_rows()
  self:render()
end

function ReplaceUI:search_project()
  self:stop_search()
  self._search_seq = (self._search_seq or 0) + 1
  local seq = self._search_seq

  self.search_err = nil
  self.capped = false

  if self.query == "" then
    self.loading = false
    self.matches = {}
    self:rebuild_rows()
    self:render()
    return
  end

  if not util.executable("rg") then
    self.loading = false
    self.search_err = "rg not found in PATH"
    self.matches = {}
    self:rebuild_rows()
    self:render()
    return
  end

  self.loading = true
  self:render_left()

  local timer = vim.uv.new_timer()
  self._debounce = timer
  timer:start(
    DEBOUNCE_MS,
    0,
    vim.schedule_wrap(function()
      if self.closed or seq ~= self._search_seq then
        return
      end
      if self._debounce == timer then
        pcall(timer.stop, timer)
        if not timer:is_closing() then
          pcall(timer.close, timer)
        end
        self._debounce = nil
      end

      local cmd = { "rg", "--json", "--no-heading", "--color=never" }
      if self.case_mode == "exact" then
        cmd[#cmd + 1] = "--case-sensitive"
      else
        cmd[#cmd + 1] = "--smart-case"
      end
      if not self.regex then
        cmd[#cmd + 1] = "--fixed-strings"
      end
      if self.glob ~= "" then
        for g in self.glob:gmatch("[^,]+") do
          g = vim.trim(g)
          if g ~= "" then
            cmd[#cmd + 1] = "--glob"
            cmd[#cmd + 1] = g
          end
        end
      end
      cmd[#cmd + 1] = "--"
      cmd[#cmd + 1] = self.query
      cmd[#cmd + 1] = self.cwd

      local results = {}
      local capped = false

      local ok, job = pcall(vim.system, cmd, {
        text = true,
        cwd = self.cwd,
      }, function(res)
        vim.schedule(function()
          if self.closed or seq ~= self._search_seq then
            return
          end
          self._job = nil
          self.loading = false

          if res.code == 2 and res.stderr and res.stderr ~= "" then
            local first_err = vim.trim((res.stderr:match("^[^\n]+") or res.stderr))
            self.search_err = first_err
            self.matches = {}
            self:rebuild_rows()
            self:render()
            return
          end

          local stdout = res.stdout or ""
          for raw in stdout:gmatch("[^\n]+") do
            local ok_j, obj = pcall(vim.json.decode, raw)
            if ok_j and obj and obj.type == "match" and obj.data then
              local d = obj.data
              local ptext = d.path and d.path.text or nil
              local ltext = d.lines and d.lines.text or ""
              ltext = ltext:gsub("\r?\n$", "")
              local subs = {}
              for _, sm in ipairs(d.submatches or {}) do
                subs[#subs + 1] = {
                  start = sm.start or 0,
                  finish = sm["end"] or sm.start or 0,
                  text = sm.match and sm.match.text or "",
                }
              end
              if ptext and #subs > 0 then
                local full = vim.fn.fnamemodify(ptext, ":p")
                local rel = util.relpath(full, self.cwd)
                results[#results + 1] = {
                  fullpath = full,
                  relpath = rel,
                  filename = vim.fn.fnamemodify(full, ":t"),
                  lnum = tonumber(d.line_number) or 1,
                  col = (subs[1].start or 0) + 1,
                  line = ltext,
                  submatches = subs,
                  checked = true,
                }
                if #results >= MAX_MATCHES then
                  capped = true
                  break
                end
              end
            end
          end

          table.sort(results, function(a, b)
            if a.relpath == b.relpath then
              return a.lnum < b.lnum
            end
            return a.relpath < b.relpath
          end)

          self.matches = results
          self.capped = capped
          self.cursor = 1
          self.scroll_offset = 1
          self:rebuild_rows()
          self:render()
        end)
      end)

      if ok and job then
        self._job = job
      else
        self.loading = false
        self.search_err = "failed to start rg"
        self:render()
      end
    end)
  )
end

function ReplaceUI:trigger_search()
  if self.scope == "buffer" then
    self:stop_search()
    self:search_buffer()
  else
    self:search_project()
  end
end

function ReplaceUI:position_input_win()
  if self.closed then
    return
  end
  if not self.input_win or not vim.api.nvim_win_is_valid(self.input_win) then
    return
  end
  local g = self.geom
  local frow = self:field_row0(self.active_field)
  local input_w = math.max(8, g.left_w - FIELD_PREFIX_W - 1)
  pcall(vim.api.nvim_win_set_config, self.input_win, {
    relative = "editor",
    row = g.row + 1 + frow,
    col = g.left_col + 1 + FIELD_PREFIX_W,
    width = input_w,
    height = 1,
  })
end

function ReplaceUI:render_input_placeholder()
  if self.closed or not self.input_buf or not vim.api.nvim_buf_is_valid(self.input_buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(self.input_buf, input_ns, 0, -1)
  local val = self:field_value(self.active_field)
  if val == "" then
    local ph = "Type to search…"
    if self.active_field == "replace" then
      ph = "Replacement text…"
    elseif self.active_field == "glob" then
      ph = "optional *.go,*.lua"
    end
    pcall(vim.api.nvim_buf_set_extmark, self.input_buf, input_ns, 0, 0, {
      virt_text = { { ph, "CharmFaint" } },
      virt_text_pos = "eol",
      priority = 80,
    })
  end
end

function ReplaceUI:focus_field(name, enter_insert)
  if self.closed then
    return
  end
  if name == "glob" and self.scope ~= "project" then
    name = "find"
  end
  self.active_field = name
  self._syncing_input = true
  local val = self:field_value(name)
  if self.input_buf and vim.api.nvim_buf_is_valid(self.input_buf) then
    vim.api.nvim_buf_set_lines(self.input_buf, 0, -1, false, { val })
  end
  self._syncing_input = false

  self:position_input_win()
  if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
    pcall(vim.api.nvim_set_current_win, self.input_win)
    pcall(vim.api.nvim_win_set_cursor, self.input_win, { 1, #val })
  end

  self:render_left()
  self:render_input_placeholder()

  if enter_insert then
    vim.cmd("startinsert!")
  end
end

function ReplaceUI:cycle_field(dir)
  local list = self:fields()
  local idx = 1
  for i, f in ipairs(list) do
    if f == self.active_field then
      idx = i
      break
    end
  end
  local next_idx = ((idx - 1 + dir) % #list) + 1
  local was_insert = vim.fn.mode():match("^[iR]") ~= nil
  self:focus_field(list[next_idx], was_insert)
end

local function build_snippet_chunks(line, submatches, max_w, selected)
  local base_hl = selected and "CharmSelect" or "CharmFile"
  local match_hl = selected and "CharmPickerMatchSel" or "CharmPickerMatch"

  -- Trim leading whitespace while tracking byte offset
  local lead = line:match("^(%s*)") or ""
  local lead_len = #lead
  local trimmed = line:sub(lead_len + 1)

  -- Build byte-level match mask on trimmed string
  local matched_bytes = {}
  for _, sm in ipairs(submatches or {}) do
    local s = math.max(1, (sm.start - lead_len) + 1)
    local e = math.min(#trimmed, sm.finish - lead_len)
    for b = s, e do
      matched_bytes[b] = true
    end
  end

  local chars = util.chars(trimmed)
  local total_w = util.display_width(trimmed)
  local trunc = total_w > max_w
  local limit_w = trunc and math.max(1, max_w - 1) or max_w

  local parts = {}
  local acc = {}
  local cur_hot = false
  local used_w = 0
  local byte_pos = 1

  local function flush(hot)
    if #acc > 0 then
      parts[#parts + 1] = { table.concat(acc), hot and match_hl or base_hl }
      acc = {}
    end
  end

  for _, ch in ipairs(chars) do
    local cw = util.display_width(ch)
    if used_w + cw > limit_w then
      break
    end
    local is_hot = matched_bytes[byte_pos] == true
    if is_hot ~= cur_hot and #acc > 0 then
      flush(cur_hot)
    end
    cur_hot = is_hot
    acc[#acc + 1] = ch
    used_w = used_w + cw
    byte_pos = byte_pos + #ch
  end
  flush(cur_hot)

  if trunc then
    parts[#parts + 1] = { "…", base_hl }
    used_w = used_w + 1
  end

  return parts, used_w
end

function ReplaceUI:render_left()
  if self.closed then
    return
  end
  if not self.left_win or not vim.api.nvim_win_is_valid(self.left_win) then
    return
  end
  if not self.left_buf or not vim.api.nvim_buf_is_valid(self.left_buf) then
    return
  end

  local w = vim.api.nvim_win_get_width(self.left_win)
  local h = vim.api.nvim_win_get_height(self.left_win)

  if vim.api.nvim_buf_line_count(self.left_buf) ~= h then
    local blanks = {}
    for i = 1, h do
      blanks[i] = ""
    end
    vim.bo[self.left_buf].modifiable = true
    vim.api.nvim_buf_set_lines(self.left_buf, 0, -1, false, blanks)
    vim.bo[self.left_buf].modifiable = false
  end

  vim.api.nvim_buf_clear_namespace(self.left_buf, left_ns, 0, -1)

  -- Line 0: Crush Title with scope badge + match count
  local scope_label = self.scope == "project" and "Project" or "Buffer"
  local badge
  if self.loading then
    badge = scope_label .. " • searching…"
  else
    local count_str = self.capped and (tostring(#self.matches) .. "+") or tostring(#self.matches)
    badge = scope_label .. " • " .. count_str
  end
  float.render_line_chunks(
    self.left_buf,
    left_ns,
    0,
    float.title("Find & Replace", w, badge),
    { priority = 100 }
  )

  -- Interactive field rows
  local field_specs = {
    {
      name = "find",
      row0 = 1,
      label = " Find:    ",
      prompt = "> ",
      prompt_hl = "CharmPrompt",
      placeholder = "Type to search…",
    },
    {
      name = "replace",
      row0 = 2,
      label = " Replace: ",
      prompt = "> ",
      prompt_hl = "CharmSuccess",
      placeholder = "Replacement text…",
    },
  }
  if self.scope == "project" then
    field_specs[#field_specs + 1] = {
      name = "glob",
      row0 = 3,
      label = " Glob:    ",
      prompt = "> ",
      prompt_hl = "CharmAccent",
      placeholder = "optional *.go,*.lua",
    }
  end

  local val_budget = math.max(6, w - FIELD_PREFIX_W - 1)
  for _, fs in ipairs(field_specs) do
    local is_active = self.active_field == fs.name
    local label_hl = is_active and fs.prompt_hl or "CharmDim"
    local chunks = {
      { fs.label, label_hl },
      { fs.prompt, is_active and fs.prompt_hl or "CharmFaint" },
    }
    if not is_active then
      local v = self:field_value(fs.name)
      if v == "" then
        chunks[#chunks + 1] = { util.truncate(fs.placeholder, val_budget), "CharmFaint" }
      else
        chunks[#chunks + 1] = { util.truncate(v, val_budget), "CharmFloat" }
      end
    end
    float.render_line_chunks(self.left_buf, left_ns, fs.row0, chunks, { priority = 95 })
  end

  -- Option toggle pills on one compact row
  local pills_row = self:pills_row0()
  local case_hl = self.case_mode == "exact" and "CharmSecondary" or "CharmDim"
  local regex_hl = self.regex and "CharmSecondary" or "CharmDim"
  local scope_hl = self.scope == "project" and "CharmPrimary" or "CharmAccent"
  local case_txt = "[i] Case:" .. self.case_mode
  local regex_txt = "[x] Regex:" .. (self.regex and "on" or "off")
  local scope_txt = "[s] Scope:" .. self.scope
  local case_s = 2
  local case_e = case_s + util.display_width(case_txt) - 1
  local regex_s = case_e + 4
  local regex_e = regex_s + util.display_width(regex_txt) - 1
  local scope_s = regex_e + 4
  local scope_e = scope_s + util.display_width(scope_txt) - 1
  self._pill_hits = {
    { action = "case", start_col = case_s, end_col = case_e },
    { action = "regex", start_col = regex_s, end_col = regex_e },
    { action = "scope", start_col = scope_s, end_col = scope_e },
  }
  local pill_chunks = {
    { " ", "CharmFloat" },
    { "[i]", "CharmHintKey" },
    { " Case:", "CharmFaint" },
    { self.case_mode, case_hl },
    { " · ", "CharmSep" },
    { "[x]", "CharmHintKey" },
    { " Regex:", "CharmFaint" },
    { self.regex and "on" or "off", regex_hl },
    { " · ", "CharmSep" },
    { "[s]", "CharmHintKey" },
    { " Scope:", "CharmFaint" },
    { self.scope, scope_hl },
  }
  float.render_line_chunks(self.left_buf, left_ns, pills_row, pill_chunks, { priority = 95 })

  -- Subtle divider line
  local div_row = pills_row + 1
  local sel_matches, sel_occs, sel_files = self:count_selected()
  local div_right = sel_matches > 0 and string.format(" %d/%d checked ", sel_matches, #self.matches) or ""
  local div_w = math.max(4, w - 2 - util.display_width(div_right))
  local div_chunks = {
    { " ", "CharmFloat" },
    { string.rep("─", div_w), "CharmSep" },
  }
  if div_right ~= "" then
    div_chunks[#div_chunks + 1] = { div_right, "CharmDim" }
  end
  float.render_line_chunks(self.left_buf, left_ns, div_row, div_chunks, { priority = 90 })

  -- Match list region: list_start .. h - 2 (leaving h - 1 for hints footer)
  local list_start = self:list_start_row0()
  local list_end = h - 2
  local visible_rows = math.max(1, list_end - list_start + 1)
  local total_rows = #self.rows

  -- Ensure selected match row (and its header if first in group) is visible
  local selected_row_idx = self.match_indices[self.cursor]
  local scroll = self.scroll_offset or 1
  if selected_row_idx then
    local entry = self.rows[selected_row_idx]
    local target_top = (entry and entry.is_first_in_group and entry.header_idx) and entry.header_idx or selected_row_idx
    if target_top < scroll then
      scroll = target_top
    elseif selected_row_idx > scroll + visible_rows - 1 then
      scroll = selected_row_idx - visible_rows + 1
    end
  end
  local max_scroll = math.max(1, total_rows - visible_rows + 1)
  scroll = math.max(1, math.min(scroll, max_scroll))
  self.scroll_offset = scroll

  if self.search_err then
    float.render_line_chunks(
      self.left_buf,
      left_ns,
      list_start,
      { { " " .. util.truncate(self.search_err, math.max(8, w - 2)), "CharmError" } },
      { priority = 90 }
    )
  elseif self.query == "" then
    float.render_line_chunks(
      self.left_buf,
      left_ns,
      list_start,
      { { " Type in Find to search…", "CharmFaint" } },
      { priority = 90 }
    )
  elseif self.loading and total_rows == 0 then
    float.render_line_chunks(
      self.left_buf,
      left_ns,
      list_start,
      { { " Searching…", "CharmDim" } },
      { priority = 90 }
    )
  elseif total_rows == 0 then
    float.render_line_chunks(
      self.left_buf,
      left_ns,
      list_start,
      { { " No matches", "CharmFaint" } },
      { priority = 90 }
    )
  else
    local has_sb = total_rows > visible_rows
    local content_w = has_sb and math.max(10, w - 1) or w
    local thumb_start, thumb_end = float.scrollbar_thumb(total_rows, visible_rows, scroll)
    local function schedule_render()
      if self._kitty_repaint or self.closed then
        return
      end
      self._kitty_repaint = true
      vim.schedule(function()
        self._kitty_repaint = false
        if not self.closed and self.left_win and vim.api.nvim_win_is_valid(self.left_win) then
          self:render_left()
        end
      end)
    end

    for v = 1, visible_rows do
      local r_idx = scroll + v - 1
      local entry = self.rows[r_idx]
      local row0 = list_start + v - 1
      if entry then
        local chunks = {}
        local used_w = 0
        local is_sel = (entry.kind == "match" and r_idx == selected_row_idx)
        local fill_hl = is_sel and "CharmSelect" or "CharmFloat"

        if entry.kind == "header" then
          chunks[#chunks + 1] = { " ", fill_hl }
          used_w = used_w + 1
          local ic = entry.fullpath and icon_for(entry.fullpath) or nil
          if ic then
            local kic = ic.svg and kitty.get(ic.svg, schedule_render) or nil
            local icon_text = kic and kic.text or ic.glyph
            local icon_hl = kic and (is_sel and kic.hl_sel or kic.hl)
              or (is_sel and (ic.group_sel or "CharmSelect") or ic.group)
            local icon_w = kic and kic.width or util.display_width(ic.glyph)
            chunks[#chunks + 1] = { icon_text, icon_hl }
            chunks[#chunks + 1] = { " ", fill_hl }
            used_w = used_w + icon_w + 1
          end
          local count_tag = string.format(" (%d)", entry.count)
          local name_budget = math.max(6, content_w - used_w - util.display_width(count_tag) - 1)
          local disp_name = util.truncate(entry.label, name_budget)
          chunks[#chunks + 1] = { disp_name, "CharmPrimary" }
          used_w = used_w + util.display_width(disp_name)
          chunks[#chunks + 1] = { count_tag, "CharmDim" }
          used_w = used_w + util.display_width(count_tag)
        else
          local m = entry.match
          local box = m.checked and "[✓]" or "[ ]"
          local box_hl = is_sel and "CharmSelect" or (m.checked and "CharmSuccess" or "CharmFaint")
          local lnum_str = string.format("%4d ", m.lnum)
          local lnum_hl = is_sel and "CharmSelectMuted" or "CharmFaint"

          chunks[#chunks + 1] = { "  ", fill_hl }
          chunks[#chunks + 1] = { box, box_hl }
          chunks[#chunks + 1] = { " ", fill_hl }
          chunks[#chunks + 1] = { lnum_str, lnum_hl }
          used_w = 2 + util.display_width(box) + 1 + util.display_width(lnum_str)

          local snip_budget = math.max(4, content_w - used_w - 1)
          local snip_chunks, snip_w = build_snippet_chunks(m.line, m.submatches, snip_budget, is_sel)
          for _, c in ipairs(snip_chunks) do
            chunks[#chunks + 1] = c
          end
          used_w = used_w + snip_w
        end

        local pad = content_w - used_w
        if pad > 0 then
          chunks[#chunks + 1] = { string.rep(" ", pad), fill_hl }
        end

        if has_sb then
          if thumb_start and v >= thumb_start and v <= thumb_end then
            chunks[#chunks + 1] = { "┃", "CharmScrollThumb" }
          else
            chunks[#chunks + 1] = { "│", "CharmScrollTrack" }
          end
        end

        local row_prio = entry.kind == "header" and 200 or 90
        if is_sel then
          float.render_line_chunks(self.left_buf, left_ns, row0, chunks, {
            line_hl_group = "CharmSelect",
            hl_eol = true,
            priority = row_prio,
          })
        else
          float.render_line_chunks(self.left_buf, left_ns, row0, chunks, { priority = row_prio })
        end
      end
    end
  end

  -- Bottom line: Crush hints
  local hints = {
    { "enter", "jump" },
    { "space", "toggle" },
    { "c-r", "replace" },
    { "c-s", "scope" },
    { "c-x", "regex" },
    { "esc", "close" },
  }
  float.render_line_chunks(
    self.left_buf,
    left_ns,
    h - 1,
    float.hints(hints, w),
    { priority = 100 }
  )

  pcall(vim.api.nvim_win_set_cursor, self.left_win, { 1, 0 })
  -- Suppress unused variable warnings for sel_occs/sel_files
  self._sel_summary = { matches = sel_matches, occs = sel_occs, files = sel_files }
end

function ReplaceUI:render_preview()
  if self.closed then
    return
  end
  if not self.right_win or not vim.api.nvim_win_is_valid(self.right_win) then
    return
  end
  if not self.right_buf or not vim.api.nvim_buf_is_valid(self.right_buf) then
    return
  end

  local w = vim.api.nvim_win_get_width(self.right_win)
  local h = vim.api.nvim_win_get_height(self.right_win)

  local m = self:selected_match()
  local filename = m and (m.relpath or m.filename) or ""

  -- Build preview display entries:
  -- row 0: title
  -- row 1: blank
  -- rows 2..h-3: diff preview content
  -- row h-2: blank
  -- row h-1: summary footer
  local content_h = math.max(1, h - 4)
  local buf_lines = {}
  for i = 1, h do
    buf_lines[i] = ""
  end

  local display_rows = {}
  if m then
    local ctx_before = math.max(2, math.floor((content_h - 2) / 2))
    local ctx_after = math.max(2, content_h - ctx_before - 1)
    local ctx = read_preview_context(m, ctx_before, ctx_after)

    if ctx and #ctx.lines > 0 then
      local after_line = apply_line_replacement(m.line, m.submatches, self.replacement, self.regex)
      for i, text in ipairs(ctx.lines) do
        local actual_lnum = ctx.start_lnum + i - 1
        if actual_lnum == ctx.target_lnum then
          if m.checked then
            display_rows[#display_rows + 1] = {
              kind = "del",
              lnum = actual_lnum,
              text = m.line,
            }
            display_rows[#display_rows + 1] = {
              kind = "add",
              lnum = actual_lnum,
              text = after_line,
            }
          else
            display_rows[#display_rows + 1] = {
              kind = "skipped",
              lnum = actual_lnum,
              text = m.line,
            }
          end
        else
          display_rows[#display_rows + 1] = {
            kind = "ctx",
            lnum = actual_lnum,
            text = text,
          }
        end
      end
    else
      local after_line = apply_line_replacement(m.line, m.submatches, self.replacement, self.regex)
      display_rows[#display_rows + 1] = { kind = "del", lnum = m.lnum, text = m.line }
      if m.checked then
        display_rows[#display_rows + 1] = { kind = "add", lnum = m.lnum, text = after_line }
      end
    end
  end

  -- Apply preview scroll offset
  local max_off = math.max(0, #display_rows - content_h)
  self.preview_scroll = math.max(0, math.min(self.preview_scroll or 0, max_off))

  -- Populate real buffer lines so syntax/text are real buffer content
  for i = 1, content_h do
    local dr = display_rows[self.preview_scroll + i]
    if dr then
      buf_lines[2 + i] = dr.text or ""
    end
  end

  vim.bo[self.right_buf].modifiable = true
  vim.api.nvim_buf_set_lines(self.right_buf, 0, -1, false, buf_lines)
  vim.bo[self.right_buf].modifiable = false

  self._preview_render_seq = (self._preview_render_seq or 0) + 1
  local render_seq = self._preview_render_seq

  vim.api.nvim_buf_clear_namespace(self.right_buf, preview_ns, 0, -1)
  vim.api.nvim_buf_clear_namespace(self.right_buf, right_crayon_ns, 0, -1)

  -- Line 0: Crush Title
  local right_badge = filename ~= "" and util.truncate(filename, math.max(10, math.floor(w * 0.55))) or ""
  float.render_line_chunks(
    self.right_buf,
    preview_ns,
    0,
    float.title("Preview", w, right_badge),
    { priority = 100 }
  )

  if not m then
    local empty_msg = self.query == "" and "Enter a search query to preview live diff" or "No match selected"
    float.render_line_chunks(
      self.right_buf,
      preview_ns,
      2,
      { { " " .. util.truncate(empty_msg, math.max(8, w - 2)), "CharmFaint" } },
      { priority = 90 }
    )
  else
    local diff_entries = {}
    for i = 1, content_h do
      local dr = display_rows[self.preview_scroll + i]
      local row0 = 1 + i
      if dr then
        if dr.kind == "del" then
          pcall(vim.api.nvim_buf_set_extmark, self.right_buf, preview_ns, row0, 0, {
            virt_text = {
              { string.format(" %4d ", dr.lnum), "CharmGitDel" },
              { "- ", "CharmGitDel" },
            },
            virt_text_pos = "inline",
            line_hl_group = "DiffDelete",
            hl_eol = true,
            priority = 90,
          })
          diff_entries[#diff_entries + 1] = {
            l0 = row0,
            col_offset = 0,
            code = dr.text or "",
            kind = "del",
          }
        elseif dr.kind == "add" then
          pcall(vim.api.nvim_buf_set_extmark, self.right_buf, preview_ns, row0, 0, {
            virt_text = {
              { string.format(" %4d ", dr.lnum), "CharmGitAdd" },
              { "+ ", "CharmGitAdd" },
            },
            virt_text_pos = "inline",
            line_hl_group = "DiffAdd",
            hl_eol = true,
            priority = 90,
          })
          diff_entries[#diff_entries + 1] = {
            l0 = row0,
            col_offset = 0,
            code = dr.text or "",
            kind = "add",
          }
        elseif dr.kind == "skipped" then
          pcall(vim.api.nvim_buf_set_extmark, self.right_buf, preview_ns, row0, 0, {
            virt_text = {
              { string.format(" %4d ", dr.lnum), "CharmFaint" },
              { "· ", "CharmFaint" },
            },
            virt_text_pos = "inline",
            priority = 80,
          })
          pcall(vim.api.nvim_buf_set_extmark, self.right_buf, preview_ns, row0, 0, {
            virt_text = { { "  (unchecked)", "CharmFaint" } },
            virt_text_pos = "eol",
            priority = 80,
          })
          diff_entries[#diff_entries + 1] = {
            l0 = row0,
            col_offset = 0,
            code = dr.text or "",
            kind = "ctx",
          }
        else
          pcall(vim.api.nvim_buf_set_extmark, self.right_buf, preview_ns, row0, 0, {
            virt_text = {
              { string.format(" %4d ", dr.lnum), "CharmFaint" },
              { "│ ", "CharmSep" },
            },
            virt_text_pos = "inline",
            priority = 70,
          })
          diff_entries[#diff_entries + 1] = {
            l0 = row0,
            col_offset = 0,
            code = dr.text or "",
            kind = "ctx",
          }
        end
      end
    end

    local target_path = m.fullpath or m.relpath or m.filename or ""
    if target_path ~= "" and #diff_entries > 0 then
      pcall(function()
        require("charm.lang.crayon").apply_diff_highlights(self.right_buf, right_crayon_ns, target_path, diff_entries, {
          guard = function()
            return not self.closed and self._preview_render_seq == render_seq
          end,
        })
      end)
    end
  end

  -- Bottom line: summary ("N selected across M files • c-r apply all")
  local sel_matches, sel_occs, sel_files = self:count_selected()
  local summary_chunks = {
    { " ", "CharmFloat" },
    { tostring(sel_occs), sel_occs > 0 and "CharmSuccess" or "CharmFaint" },
    { " selected across ", "CharmDim" },
    { tostring(sel_files), sel_files > 0 and "CharmPrimary" or "CharmFaint" },
    { sel_files == 1 and " file" or " files", "CharmDim" },
    { " • ", "CharmSep" },
    { "c-r", "CharmHintKey" },
    { " apply all", "CharmHintDesc" },
  }
  float.render_line_chunks(self.right_buf, preview_ns, h - 1, summary_chunks, { priority = 100 })
  pcall(vim.api.nvim_win_set_cursor, self.right_win, { 1, 0 })
end

function ReplaceUI:render()
  self:render_left()
  self:render_preview()
  self:render_input_placeholder()
end

function ReplaceUI:visible_list_rows()
  if not self.left_win or not vim.api.nvim_win_is_valid(self.left_win) then
    return 10
  end
  local h = vim.api.nvim_win_get_height(self.left_win)
  return math.max(1, (h - 2) - self:list_start_row0() + 1)
end

function ReplaceUI:move(delta)
  if #self.match_indices == 0 then
    return
  end
  self.cursor = self.cursor + delta
  if self.cursor < 1 then
    self.cursor = #self.match_indices
  elseif self.cursor > #self.match_indices then
    self.cursor = 1
  end
  self.preview_scroll = 0
  self:render()
end

function ReplaceUI:move_clamped(delta)
  if #self.match_indices == 0 then
    return
  end
  local nxt = math.max(1, math.min(#self.match_indices, self.cursor + delta))
  if nxt == self.cursor then
    return
  end
  self.cursor = nxt
  self.preview_scroll = 0
  self:render()
end

function ReplaceUI:row0_to_entry(r0)
  local list_start = self:list_start_row0()
  if not self.left_win or not vim.api.nvim_win_is_valid(self.left_win) then
    return nil, nil
  end
  local list_end = vim.api.nvim_win_get_height(self.left_win) - 2
  if r0 < list_start or r0 > list_end then
    return nil, nil
  end
  local idx = (self.scroll_offset or 1) + (r0 - list_start)
  return idx, self.rows[idx]
end

function ReplaceUI:handle_mouse_move()
  if self.closed then
    return
  end
  local pos = vim.fn.getmousepos()
  if not pos or pos.winid ~= self.left_win then
    return
  end
  local r0 = (pos.line or 1) - 1
  local idx, entry = self:row0_to_entry(r0)
  if not entry or entry.kind ~= "match" then
    return
  end
  for ci, ri in ipairs(self.match_indices) do
    if ri == idx then
      if ci ~= self.cursor then
        self.cursor = ci
        self.preview_scroll = 0
        self:render()
      end
      break
    end
  end
end

function ReplaceUI:handle_mouse_click(double_click)
  if self.closed then
    return
  end
  local pos = vim.fn.getmousepos()
  if not pos or pos.winid == 0 then
    return
  end
  if pos.winid == self.input_win then
    pcall(vim.api.nvim_win_set_cursor, self.input_win, { 1, math.max(0, (pos.column or 1) - 1) })
    return
  end
  if pos.winid == self.left_win then
    local r0 = (pos.line or 1) - 1
    local col = pos.wincol or pos.column or 1
    if r0 == 1 then
      self:focus_field("find", true)
      return
    elseif r0 == 2 then
      self:focus_field("replace", true)
      return
    elseif r0 == 3 and self.scope == "project" then
      self:focus_field("glob", true)
      return
    elseif r0 == self:pills_row0() then
      for _, hit in ipairs(self._pill_hits or {}) do
        if col >= hit.start_col and col <= hit.end_col then
          if hit.action == "case" then
            self:toggle_case()
          elseif hit.action == "regex" then
            self:toggle_regex()
          elseif hit.action == "scope" then
            self:toggle_scope()
          end
          return
        end
      end
      if col <= 16 then
        self:toggle_case()
      elseif col <= 30 then
        self:toggle_regex()
      else
        self:toggle_scope()
      end
      return
    end
    local idx, entry = self:row0_to_entry(r0)
    if entry then
      if entry.kind == "match" then
        for ci, ri in ipairs(self.match_indices) do
          if ri == idx then
            self.cursor = ci
            if double_click then
              self:jump_selected()
              return
            end
            if col >= 2 and col <= 6 then
              entry.match.checked = not entry.match.checked
            end
            self.preview_scroll = 0
            self:render()
            break
          end
        end
      elseif entry.kind == "header" and entry.group and not double_click then
        local any_off = false
        for _, item in ipairs(entry.group.items) do
          if not item.checked then
            any_off = true
            break
          end
        end
        for _, item in ipairs(entry.group.items) do
          item.checked = any_off
        end
        self:render()
      end
    end
  end
end

function ReplaceUI:handle_wheel(delta)
  if self.closed then
    return
  end
  local pos = vim.fn.getmousepos()
  if pos and self.right_win and pos.winid == self.right_win then
    self.preview_scroll = math.max(0, (self.preview_scroll or 0) + delta)
    self:render_preview()
  else
    self:move_clamped(delta)
  end
end

function ReplaceUI:toggle_current()
  local m = self:selected_match()
  if not m then
    return
  end
  m.checked = not m.checked
  self:render()
end

function ReplaceUI:toggle_all()
  if #self.matches == 0 then
    return
  end
  local any_unchecked = false
  for _, m in ipairs(self.matches) do
    if not m.checked then
      any_unchecked = true
      break
    end
  end
  for _, m in ipairs(self.matches) do
    m.checked = any_unchecked
  end
  self:render()
end

function ReplaceUI:toggle_case()
  self.case_mode = self.case_mode == "smart" and "exact" or "smart"
  self:trigger_search()
end

function ReplaceUI:toggle_regex()
  self.regex = not self.regex
  self:trigger_search()
end

function ReplaceUI:toggle_scope()
  self.scope = self.scope == "project" and "buffer" or "project"
  if self.scope == "buffer" and self.active_field == "glob" then
    self:focus_field("find", vim.fn.mode():match("^[iR]") ~= nil)
  else
    self:position_input_win()
  end
  self:trigger_search()
end

function ReplaceUI:jump_selected()
  local m = self:selected_match()
  if not m then
    return
  end
  local buf = m.buf
  local fullpath = m.fullpath
  local lnum = m.lnum or 1
  local col = m.col or 1
  self:close()
  vim.schedule(function()
    if buf and vim.api.nvim_buf_is_valid(buf) then
      layout.open_buf(buf, "edit")
      local win = vim.api.nvim_get_current_win()
      local total = vim.api.nvim_buf_line_count(buf)
      local clamped = math.max(1, math.min(lnum, total))
      pcall(vim.api.nvim_win_set_cursor, win, { clamped, math.max(0, col - 1) })
      pcall(vim.cmd, "normal! zz")
    elseif fullpath and fullpath ~= "" then
      layout.open_file(fullpath, "edit", { lnum = lnum, col = col })
    end
  end)
end

function ReplaceUI:apply_replacements()
  -- Group checked matches by target (open buffer vs file path)
  local by_target = {}
  local target_order = {}
  local total_occs = 0

  for _, m in ipairs(self.matches) do
    if m.checked then
      local key = m.fullpath or ("buf:" .. tostring(m.buf or 0))
      if not by_target[key] then
        by_target[key] = {
          fullpath = m.fullpath,
          buf = m.buf,
          items = {},
        }
        target_order[#target_order + 1] = key
      end
      by_target[key].items[#by_target[key].items + 1] = m
      total_occs = total_occs + math.max(1, #(m.submatches or {}))
    end
  end

  if #target_order == 0 then
    notify.warn("no selected matches to replace")
    return
  end

  local applied_matches = 0
  local applied_files = 0
  local failed_files = 0

  for _, key in ipairs(target_order) do
    local group = by_target[key]
    local target_buf = nil
    if group.buf and vim.api.nvim_buf_is_valid(group.buf) and vim.api.nvim_buf_is_loaded(group.buf) then
      target_buf = group.buf
    elseif group.fullpath then
      local bn = vim.fn.bufnr(group.fullpath)
      if bn ~= -1 and vim.api.nvim_buf_is_valid(bn) and vim.api.nvim_buf_is_loaded(bn) then
        target_buf = bn
      end
    end

    if target_buf then
      -- Open buffer: single atomic nvim_buf_set_lines slice (100% undoable with `u`)
      local line_map = {}
      local min_lnum, max_lnum = math.huge, 0
      local group_occs = 0
      for _, m in ipairs(group.items) do
        line_map[m.lnum] = m
        if m.lnum < min_lnum then
          min_lnum = m.lnum
        end
        if m.lnum > max_lnum then
          max_lnum = m.lnum
        end
        group_occs = group_occs + math.max(1, #(m.submatches or {}))
      end

      local total_lines = vim.api.nvim_buf_line_count(target_buf)
      min_lnum = math.max(1, math.min(min_lnum, total_lines))
      max_lnum = math.max(min_lnum, math.min(max_lnum, total_lines))

      local slice = vim.api.nvim_buf_get_lines(target_buf, min_lnum - 1, max_lnum, false)
      local changed = false
      for i, orig in ipairs(slice) do
        local lnum = min_lnum + i - 1
        local m = line_map[lnum]
        if m then
          local updated = apply_line_replacement(orig, m.submatches, self.replacement, self.regex)
          if updated ~= orig then
            slice[i] = updated
            changed = true
          end
        end
      end

      if changed then
        local ok_set = pcall(vim.api.nvim_buf_set_lines, target_buf, min_lnum - 1, max_lnum, false, slice)
        if ok_set then
          applied_files = applied_files + 1
          applied_matches = applied_matches + group_occs
        else
          failed_files = failed_files + 1
        end
      end
    elseif group.fullpath then
      -- Unopened file on disk: read, replace checked matches, write atomically
      local lines, eol, trailing_nl = read_file_lines_raw(group.fullpath)
      if not lines then
        failed_files = failed_files + 1
      else
        local changed = false
        local group_occs = 0
        for _, m in ipairs(group.items) do
          local orig = lines[m.lnum]
          if orig then
            local updated = apply_line_replacement(orig, m.submatches, self.replacement, self.regex)
            if updated ~= orig then
              lines[m.lnum] = updated
              changed = true
            end
            group_occs = group_occs + math.max(1, #(m.submatches or {}))
          end
        end
        if changed then
          if write_file_atomic(group.fullpath, lines, eol, trailing_nl) then
            applied_files = applied_files + 1
            applied_matches = applied_matches + group_occs
          else
            failed_files = failed_files + 1
          end
        end
      end
    end
  end

  if failed_files > 0 then
    notify.warn(string.format("replaced %d matches in %d files (%d failed)", applied_matches, applied_files, failed_files))
  else
    notify.ok(string.format(
      "replaced %d %s in %d %s",
      applied_matches,
      applied_matches == 1 and "match" or "matches",
      applied_files,
      applied_files == 1 and "file" or "files"
    ))
  end

  if not self.closed then
    self:trigger_search()
  end
end

function ReplaceUI:request_replace()
  local _, total_occs, total_files = self:count_selected()
  if total_occs == 0 then
    notify.warn("no selected matches to replace")
    return
  end

  if total_files > 1 then
    if vim.fn.mode():match("^[iR]") then
      vim.cmd("stopinsert")
    end
    modal.confirm({
      title = "Confirm Replace",
      message = string.format(
        "Replace %d occurrence%s in %d files?",
        total_occs,
        total_occs == 1 and "" or "s",
        total_files
      ),
      yes = "Replace",
      no = "Cancel",
      danger = true,
      zindex = 70,
    }, function(confirmed)
      if self.closed then
        return
      end
      if confirmed then
        self:apply_replacements()
      end
      if not self.closed and self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
        pcall(vim.api.nvim_set_current_win, self.input_win)
      end
    end)
  else
    self:apply_replacements()
  end
end

function ReplaceUI:reposition()
  if self.closed then
    return
  end
  local g = compute_geometry()
  self.geom = g

  if self.left_win and vim.api.nvim_win_is_valid(self.left_win) then
    pcall(vim.api.nvim_win_set_config, self.left_win, {
      relative = "editor",
      row = g.row,
      col = g.left_col,
      width = g.left_w,
      height = g.height,
    })
  end

  self:position_input_win()

  if g.use_preview and self.right_win and vim.api.nvim_win_is_valid(self.right_win) then
    pcall(vim.api.nvim_win_set_config, self.right_win, {
      relative = "editor",
      row = g.row,
      col = g.right_col,
      width = g.right_w,
      height = g.height,
    })
  end

  self:render()
end

function ReplaceUI:close()
  if self.closed then
    return
  end
  self.closed = true
  self:stop_search()

  if self._resize_au then
    pcall(vim.api.nvim_del_autocmd, self._resize_au)
    self._resize_au = nil
  end
  if vim.fn.mode():match("^[iR]") then
    vim.cmd("stopinsert")
  end
  if self.input_win then
    float.close(self.input_win)
    self.input_win = nil
  end
  if self.right_win then
    float.close(self.right_win)
    self.right_win = nil
  end
  if self.left_win then
    float.close(self.left_win)
    self.left_win = nil
  end
  if current == self then
    current = nil
  end
end

function ReplaceUI:bind_keys()
  local buf = self.input_buf
  local function map(mode, lhs, rhs)
    vim.keymap.set(mode, lhs, rhs, { buffer = buf, nowait = true, silent = true })
  end

  -- Field navigation
  map({ "i", "n" }, "<Tab>", function()
    self:cycle_field(1)
  end)
  map({ "i", "n" }, "<S-Tab>", function()
    self:cycle_field(-1)
  end)

  -- Match list navigation
  map({ "i", "n" }, "<Down>", function()
    self:move(1)
  end)
  map({ "i", "n" }, "<C-n>", function()
    self:move(1)
  end)
  map("n", "j", function()
    self:move(1)
  end)

  map({ "i", "n" }, "<Up>", function()
    self:move(-1)
  end)
  map({ "i", "n" }, "<C-p>", function()
    self:move(-1)
  end)
  map("n", "k", function()
    self:move(-1)
  end)

  map({ "i", "n" }, "<PageDown>", function()
    self:move_clamped(self:visible_list_rows())
  end)
  map({ "i", "n" }, "<PageUp>", function()
    self:move_clamped(-self:visible_list_rows())
  end)

  -- Preview scrolling
  map({ "i", "n" }, "<C-d>", function()
    self.preview_scroll = (self.preview_scroll or 0) + 4
    self:render_preview()
  end)
  map({ "i", "n" }, "<C-u>", function()
    self.preview_scroll = math.max(0, (self.preview_scroll or 0) - 4)
    self:render_preview()
  end)

  -- Jump to selected match
  map({ "i", "n" }, "<CR>", function()
    self:jump_selected()
  end)

  -- Toggle match checkbox
  map("n", "<Space>", function()
    self:toggle_current()
  end)
  map({ "i", "n" }, "<C-g>", function()
    self:toggle_current()
  end)
  map("n", "a", function()
    self:toggle_all()
  end)

  -- Option toggles
  map("n", "i", function()
    self:toggle_case()
  end)
  map({ "i", "n" }, "<C-t>", function()
    self:toggle_case()
  end)

  map("n", "x", function()
    self:toggle_regex()
  end)
  map({ "i", "n" }, "<C-x>", function()
    self:toggle_regex()
  end)

  map("n", "s", function()
    self:toggle_scope()
  end)
  map({ "i", "n" }, "<C-s>", function()
    self:toggle_scope()
  end)

  -- Quick field jump in Normal mode (enters Insert mode)
  map("n", "f", function()
    self:focus_field("find", true)
  end)
  map("n", "r", function()
    self:focus_field("replace", true)
  end)
  map("n", "g", function()
    if self.scope == "project" then
      self:focus_field("glob", true)
    end
  end)
  map("n", "e", function()
    self:focus_field(self.active_field, true)
  end)

  -- Execute replace
  map({ "i", "n" }, "<C-r>", function()
    self:request_replace()
  end)

  -- Close / mode exit
  map("n", "<Esc>", function()
    self:close()
  end)
  map("n", "q", function()
    self:close()
  end)
  map({ "i", "n" }, "<C-c>", function()
    self:close()
  end)

  -- Block window navigation leaks inside modal
  for _, lhs in ipairs({ "<C-h>", "<C-j>", "<C-k>", "<C-l>" }) do
    map({ "i", "n" }, lhs, "<Nop>")
  end

  -- Mouse hover, click, double-click, and wheel scroll on input_buf (i & n)
  map({ "i", "n" }, "<MouseMove>", function()
    self:handle_mouse_move()
  end)
  map({ "i", "n" }, "<LeftMouse>", function()
    self:handle_mouse_click(false)
  end)
  map({ "i", "n" }, "<2-LeftMouse>", function()
    self:handle_mouse_click(true)
  end)
  map({ "i", "n" }, "<ScrollWheelDown>", function()
    self:handle_wheel(3)
  end)
  map({ "i", "n" }, "<ScrollWheelUp>", function()
    self:handle_wheel(-3)
  end)

  -- Same page + mouse bindings on left_buf (n mode)
  if self.left_buf and vim.api.nvim_buf_is_valid(self.left_buf) then
    local lopts = { buffer = self.left_buf, nowait = true, silent = true }
    vim.keymap.set("n", "<PageDown>", function()
      self:move_clamped(self:visible_list_rows())
    end, lopts)
    vim.keymap.set("n", "<PageUp>", function()
      self:move_clamped(-self:visible_list_rows())
    end, lopts)
    vim.keymap.set("n", "<MouseMove>", function()
      self:handle_mouse_move()
    end, lopts)
    vim.keymap.set("n", "<LeftMouse>", function()
      self:handle_mouse_click(false)
    end, lopts)
    vim.keymap.set("n", "<2-LeftMouse>", function()
      self:handle_mouse_click(true)
    end, lopts)
    vim.keymap.set("n", "<ScrollWheelDown>", function()
      self:handle_wheel(3)
    end, lopts)
    vim.keymap.set("n", "<ScrollWheelUp>", function()
      self:handle_wheel(-3)
    end, lopts)
  end

  -- Live text change handler
  vim.api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    buffer = buf,
    callback = function()
      if self.closed or self._syncing_input then
        return
      end
      local line_count = vim.api.nvim_buf_line_count(buf)
      if line_count > 1 then
        local all = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
        local merged = table.concat(all, " ")
        self._syncing_input = true
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { merged })
        pcall(vim.api.nvim_win_set_cursor, self.input_win, { 1, #merged })
        self._syncing_input = false
      end
      local text = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
      if text == self:field_value(self.active_field) then
        return
      end
      self:set_field_value(self.active_field, text)
      self:render_input_placeholder()

      if self.active_field == "replace" then
        -- Live diff preview update on every keystroke!
        self:render_preview()
      else
        self:trigger_search()
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      self:close()
    end,
  })
end

function M.open(opts)
  opts = opts or {}
  if current then
    current:close()
  end
  if not util.has_ui() then
    return nil
  end

  float.ensure_match_hl()

  local target_buf, target_win = resolve_target_buf()
  local scope = opts.scope == "buffer" and "buffer" or "project"
  local init_query = opts.query and tostring(opts.query) or ""
  local init_replace = opts.replacement and tostring(opts.replacement) or ""
  local init_glob = opts.glob and tostring(opts.glob) or ""

  local geom = compute_geometry()

  local blanks = {}
  for i = 1, geom.height do
    blanks[i] = ""
  end

  -- Left pane frame (scrim = true, rounded #6B50FF border)
  local left_buf, left_win = float.open({
    lines = blanks,
    width = geom.left_w,
    height = geom.height,
    row = geom.row,
    col = geom.left_col,
    chrome = false,
    scrim = true,
    border = "rounded",
    enter = false,
    focusable = false,
    modifiable = false,
    filetype = "charm_replace_frame",
    zindex = 50,
  })
  if not left_buf or not left_win then
    return nil
  end

  -- Right pane preview (rounded #6B50FF border)
  local right_buf, right_win
  if geom.use_preview then
    right_buf, right_win = float.open({
      lines = blanks,
      width = geom.right_w,
      height = geom.height,
      row = geom.row,
      col = geom.right_col,
      chrome = false,
      border = "rounded",
      enter = false,
      focusable = false,
      modifiable = false,
      filetype = "charm_replace_preview",
      zindex = 50,
    })
  end

  -- Active 1-line editable input float overlaid on the active field row
  local input_w = math.max(8, geom.left_w - FIELD_PREFIX_W - 1)
  local input_buf, input_win = float.open({
    lines = { init_query },
    width = input_w,
    height = 1,
    row = geom.row + 1 + 1,
    col = geom.left_col + 1 + FIELD_PREFIX_W,
    chrome = false,
    border = "none",
    enter = true,
    focusable = true,
    modifiable = true,
    filetype = "charm_replace",
    zindex = 52,
  })
  if not input_buf or not input_win then
    float.close(left_win)
    if right_win then
      float.close(right_win)
    end
    return nil
  end

  local self = setmetatable({
    geom = geom,
    cwd = vim.fn.getcwd(),
    target_buf = target_buf,
    target_win = target_win,
    scope = scope,
    case_mode = opts.case_mode == "exact" and "exact" or "smart",
    regex = opts.regex == true,
    query = init_query,
    replacement = init_replace,
    glob = init_glob,
    active_field = "find",
    matches = {},
    rows = {},
    match_indices = {},
    cursor = 1,
    scroll_offset = 1,
    preview_scroll = 0,
    loading = false,
    capped = false,
    search_err = nil,
    closed = false,
    left_buf = left_buf,
    left_win = left_win,
    right_buf = right_buf,
    right_win = right_win,
    input_buf = input_buf,
    input_win = input_win,
  }, ReplaceUI)

  current = self
  self:bind_keys()

  self._resize_au = vim.api.nvim_create_autocmd("VimResized", {
    callback = function()
      self:reposition()
    end,
  })

  self:render()

  -- If seeded with a query, run search immediately and focus Replace field for convenience
  if init_query ~= "" then
    self:trigger_search()
    self:focus_field("replace", true)
  else
    pcall(vim.api.nvim_win_set_cursor, self.input_win, { 1, #init_query })
    vim.cmd("startinsert!")
  end

  return self
end

function M.open_buffer(query)
  return M.open({ scope = "buffer", query = query })
end

function M.open_project(query)
  return M.open({ scope = "project", query = query })
end

function M.open_word()
  local word = vim.fn.expand("<cword>") or ""
  return M.open({ scope = "project", query = word })
end

function M.close()
  if current then
    current:close()
  end
end

return M
