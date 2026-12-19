local float = require("charm.ui.float")
local kitty = require("charm.theme.kitty")
local util = require("charm.core.util")
local git = require("charm.tools.git")

local M = {}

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

local TABS = {
  { id = "status", label = "Status" },
  { id = "commits", label = "Commits" },
  { id = "branches", label = "Branches" },
  { id = "stash", label = "Stash" },
}

local TAB_HINTS = {
  status = {
    { "s", "stage" },
    { "a/u", "all" },
    { "c/A", "commit" },
    { "x", "discard" },
    { "P/p", "push/pull" },
    { "S", "stash" },
    { "q", "close" },
  },
  commits = {
    { "enter", "view" },
    { "y", "yank" },
    { "1-4", "tabs" },
    { "r", "refresh" },
    { "q", "close" },
  },
  branches = {
    { "enter", "checkout" },
    { "n", "new" },
    { "D", "delete" },
    { "P/p", "push/pull" },
    { "q", "close" },
  },
  stash = {
    { "enter", "apply" },
    { "o", "pop" },
    { "D", "drop" },
    { "S", "push" },
    { "q", "close" },
  },
}

local RIGHT_HINTS = {
  { "c-d/u", "scroll" },
  { "c-l", "focus diff" },
  { "c-h", "back" },
}

local left_ns = vim.api.nvim_create_namespace("charm_forge_left")
local right_ns = vim.api.nvim_create_namespace("charm_forge_right")
local diff_crayon_ns = vim.api.nvim_create_namespace("charm_forge_diff_crayon")
local resize_group = vim.api.nvim_create_augroup("charm_forge_resize", { clear = true })

local ui = {
  left_buf = nil,
  left_win = nil,
  right_buf = nil,
  right_win = nil,
  prev_win = nil,
  tab = "status",
  items = {},
  idx = 1,
  scroll = 1,
  loading = false,
  preview_seq = 0,
  right_render_seq = 0,
  preview_lines = { "  loading…" },
  preview_title = "Preview",
  preview_stats = "",
  preview_scroll = 1,
  tab_hits = {},
  hover_tab = nil,
  hover_timer = nil,
  closing = false,
}

local function is_open()
  return ui.left_win ~= nil
    and vim.api.nvim_win_is_valid(ui.left_win)
    and ui.left_buf ~= nil
    and vim.api.nvim_buf_is_valid(ui.left_buf)
end

local function notify(msg, level)
  require("charm.ui.notify").push(msg, level or "info")
end

local function stop_hover_timer()
  if ui.hover_timer then
    pcall(ui.hover_timer.stop, ui.hover_timer)
    if not ui.hover_timer:is_closing() then
      pcall(ui.hover_timer.close, ui.hover_timer)
    end
    ui.hover_timer = nil
  end
end

local function close_all()
  if ui.closing then
    return
  end
  ui.closing = true
  stop_hover_timer()
  ui.tab_hits = {}
  ui.hover_tab = nil
  pcall(vim.api.nvim_clear_autocmds, { group = resize_group })
  local lw, rw, prev = ui.left_win, ui.right_win, ui.prev_win
  ui.left_win, ui.left_buf = nil, nil
  ui.right_win, ui.right_buf = nil, nil
  ui.prev_win = nil
  float.close(rw)
  float.close(lw)
  if prev and vim.api.nvim_win_is_valid(prev) then
    pcall(vim.api.nvim_set_current_win, prev)
  end
  ui.closing = false
end

local function compute_layout()
  local total_outer_w = math.max(68, math.min(vim.o.columns - 4, math.floor(vim.o.columns * 0.90)))
  local total_outer_h = math.max(18, math.min(vim.o.lines - 4, math.floor(vim.o.lines * 0.85)))
  local gap = 1
  local left_w = math.max(30, math.floor((total_outer_w - gap - 4) * 0.38))
  local right_w = math.max(30, total_outer_w - left_w - gap - 4)
  local height = total_outer_h - 2
  local top_row = math.max(0, math.floor((vim.o.lines - total_outer_h) / 2))
  local left_col = math.max(0, math.floor((vim.o.columns - total_outer_w) / 2))
  local right_col = left_col + left_w + 2 + gap
  return {
    top_row = top_row,
    left_col = left_col,
    left_w = left_w,
    right_col = right_col,
    right_w = right_w,
    height = height,
  }
end

local function tab_index(id)
  for i, t in ipairs(TABS) do
    if t.id == id then
      return i
    end
  end
  return 1
end

local function current_item()
  return ui.items[ui.idx]
end

local function blank_lines(n)
  local out = {}
  for i = 1, n do
    out[i] = ""
  end
  return out
end

local function compact_reltime(s)
  if not s or s == "" then
    return ""
  end
  return (s:gsub(" ago$", "")
    :gsub(" seconds?", "s")
    :gsub(" minutes?", "m")
    :gsub(" hours?", "h")
    :gsub(" days?", "d")
    :gsub(" weeks?", "w")
    :gsub(" months?", "mo")
    :gsub(" years?", "y"))
end

local function diff_stats(lines)
  local add, del = 0, 0
  for _, l in ipairs(lines or {}) do
    local c1 = l:sub(1, 1)
    local c3 = l:sub(1, 3)
    if c1 == "+" and c3 ~= "+++" then
      add = add + 1
    elseif c1 == "-" and c3 ~= "---" then
      del = del + 1
    end
  end
  if add == 0 and del == 0 then
    return ""
  end
  return "+" .. add .. " -" .. del
end

local function diff_line_hl(line)
  local c1 = line:sub(1, 1)
  local c3 = line:sub(1, 3)
  if line:sub(1, 2) == "@@" then
    return "diffLine"
  elseif line:sub(1, 5) == "diff " or line:sub(1, 6) == "index " or c3 == "---" or c3 == "+++" then
    return "diffFile"
  elseif c1 == "+" then
    return "DiffAdd"
  elseif c1 == "-" then
    return "DiffDelete"
  elseif line:sub(1, 7) == "commit " then
    return "CharmGitHash"
  elseif line:sub(1, 7) == "Author:" or line:sub(1, 5) == "Date:" then
    return "CharmMuted"
  end
  return nil
end

local function parse_diff_git_path(line)
  if not line or line:sub(1, 11) ~= "diff --git " then
    return nil
  end
  local bpath = line:match(" b/(.+)$")
  if bpath and bpath ~= "" then
    return bpath
  end
  return nil
end

local function parse_diff_plus_path(line)
  if not line or line:sub(1, 4) ~= "+++ " then
    return nil
  end
  local rest = line:sub(5)
  if rest == "/dev/null" then
    return nil
  end
  if rest:sub(1, 2) == "b/" then
    return rest:sub(3)
  end
  return rest ~= "" and rest or nil
end

local function render_right()
  if not ui.right_buf or not vim.api.nvim_buf_is_valid(ui.right_buf) then
    return
  end
  if not ui.right_win or not vim.api.nvim_win_is_valid(ui.right_win) then
    return
  end

  ui.right_render_seq = (ui.right_render_seq or 0) + 1
  local render_seq = ui.right_render_seq

  local width = vim.api.nvim_win_get_width(ui.right_win)
  local height = vim.api.nvim_win_get_height(ui.right_win)
  local vis_h = math.max(1, height - 4) -- lines 2 .. height-3
  local src = ui.preview_lines
  local total = #src

  local max_scroll = math.max(1, total - vis_h + 1)
  ui.preview_scroll = math.max(1, math.min(ui.preview_scroll, max_scroll))

  local has_scrollbar = total > vis_h
  local body_w = has_scrollbar and math.max(8, width - 2) or math.max(8, width - 1)
  local thumb_start, thumb_end = float.scrollbar_thumb(total, vis_h, ui.preview_scroll)

  local buf_lines = blank_lines(height)
  for v = 1, vis_h do
    local line = src[ui.preview_scroll + v - 1]
    if line then
      -- Replace tabs with spaces for clean width clamping
      local clean = line:gsub("\t", "  ")
      buf_lines[2 + v] = " " .. util.truncate(clean, body_w)
    end
  end

  vim.bo[ui.right_buf].modifiable = true
  vim.api.nvim_buf_set_lines(ui.right_buf, 0, -1, false, buf_lines)
  vim.bo[ui.right_buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(ui.right_buf, right_ns, 0, -1)
  vim.api.nvim_buf_clear_namespace(ui.right_buf, diff_crayon_ns, 0, -1)

  -- Real line 0: Crush title bar
  float.render_line_chunks(
    ui.right_buf,
    right_ns,
    0,
    float.title(ui.preview_title or "Preview", width, ui.preview_stats),
    { priority = 100 }
  )

  -- Determine active diff file & hunk state prior to visible scroll window
  local is_diff_tab = (ui.tab ~= "branches")
  local active_file = (ui.tab == "status" and ui.preview_title and ui.preview_title ~= "Preview")
      and ui.preview_title
    or nil
  local in_hunk = false
  if is_diff_tab then
    for idx = 1, ui.preview_scroll - 1 do
      local pre = src[idx]
      if pre then
        local dp = parse_diff_git_path(pre)
        if dp then
          active_file = dp
          in_hunk = false
        else
          local pp = parse_diff_plus_path(pre)
          if pp then
            active_file = pp
          elseif pre:sub(1, 2) == "@@" then
            in_hunk = true
          end
        end
      end
    end
  end

  -- Real lines 2 .. height-3: diff syntax highlighting + optional scrollbar
  local visible_raw = {}
  local diff_by_file = {}
  local diff_file_order = {}
  for v = 1, vis_h do
    local row0 = 1 + v
    local raw = src[ui.preview_scroll + v - 1]
    local clean = raw and raw:gsub("\t", "  ") or ""
    visible_raw[v] = clean
    if raw then
      local hl = diff_line_hl(raw)
      if hl then
        vim.api.nvim_buf_set_extmark(ui.right_buf, right_ns, row0, 0, {
          line_hl_group = hl,
          hl_eol = true,
          priority = 60,
        })
      end
      if is_diff_tab then
        local dp = parse_diff_git_path(raw)
        if dp then
          active_file = dp
          in_hunk = false
        else
          local pp = parse_diff_plus_path(raw)
          if pp then
            active_file = pp
          elseif raw:sub(1, 2) == "@@" then
            in_hunk = true
          elseif in_hunk and active_file and active_file ~= "" then
            local c1 = clean:sub(1, 1)
            local c3 = clean:sub(1, 3)
            local kind = nil
            if c1 == "+" and c3 ~= "+++" then
              kind = "add"
            elseif c1 == "-" and c3 ~= "---" then
              kind = "del"
            elseif c1 == " " then
              kind = "ctx"
            end
            if kind then
              local list = diff_by_file[active_file]
              if not list then
                list = {}
                diff_by_file[active_file] = list
                diff_file_order[#diff_file_order + 1] = active_file
              end
              list[#list + 1] = {
                l0 = row0,
                col_offset = 2,
                code = clean:sub(2),
                kind = kind,
              }
            end
          end
        end
      end
    end
    if has_scrollbar then
      local glyph = (thumb_start and v >= thumb_start and v <= thumb_end) and "┃" or "│"
      local shl = (thumb_start and v >= thumb_start and v <= thumb_end) and "CharmScrollThumb" or "CharmScrollTrack"
      vim.api.nvim_buf_set_extmark(ui.right_buf, right_ns, row0, 0, {
        virt_text = { { glyph, shl } },
        virt_text_win_col = width - 1,
        priority = 95,
      })
    end
  end

  pcall(function()
    local crayon = require("charm.lang.crayon")
    if #diff_file_order > 0 then
      crayon.clear_buf(ui.right_buf)
      for _, file_path in ipairs(diff_file_order) do
        local entries = diff_by_file[file_path]
        if entries and #entries > 0 then
          crayon.apply_diff_highlights(ui.right_buf, diff_crayon_ns, file_path, entries, {
            guard = function()
              return ui.right_render_seq == render_seq
            end,
          })
        end
      end
    else
      local preview_ft = (ui.tab == "branches") and "git" or "diff"
      crayon.highlight_buf(ui.right_buf, {
        ft = preview_ft,
        name = ui.preview_title or "Preview",
        lines = visible_raw,
        row_offset = 2,
        col_offset = 1,
        end_row = 2 + vis_h,
        keep_syntax = true,
      })
    end
  end)

  -- Real line height-1: Crush hints footer
  float.render_line_chunks(
    ui.right_buf,
    right_ns,
    height - 1,
    float.hints(RIGHT_HINTS, width),
    { priority = 100 }
  )

  pcall(vim.api.nvim_win_set_cursor, ui.right_win, { math.min(3, height), 0 })
end

local function scroll_preview(delta)
  if not ui.right_win or not vim.api.nvim_win_is_valid(ui.right_win) then
    return
  end
  local height = vim.api.nvim_win_get_height(ui.right_win)
  local vis_h = math.max(1, height - 4)
  local max_scroll = math.max(1, #ui.preview_lines - vis_h + 1)
  ui.preview_scroll = math.max(1, math.min(max_scroll, ui.preview_scroll + delta))
  render_right()
end

local function set_preview(lines, title, stats)
  if not lines or #lines == 0 then
    lines = { "  (empty)" }
  end
  ui.preview_lines = lines
  ui.preview_title = title or "Preview"
  ui.preview_stats = stats or ""
  ui.preview_scroll = 1
  render_right()
end

local function update_preview()
  if not is_open() then
    return
  end
  ui.preview_seq = ui.preview_seq + 1
  local seq = ui.preview_seq
  local item = current_item()
  if not item then
    set_preview({ "  nothing selected" }, "Preview", "")
    return
  end

  local root = git.root()
  if ui.tab == "status" then
    local st = item.status or "  "
    if st == "??" then
      local full = (root or vim.fn.getcwd()) .. "/" .. item.path
      if vim.fn.filereadable(full) == 1 then
        local raw = vim.fn.readfile(full, "", 400)
        local lines = {
          "diff --git a/" .. item.path .. " b/" .. item.path,
          "--- /dev/null",
          "+++ b/" .. item.path,
          "@@ -0,0 +1," .. #raw .. " @@",
        }
        for _, l in ipairs(raw) do
          lines[#lines + 1] = "+" .. l
        end
        set_preview(lines, item.path, "+" .. #raw .. " untracked")
      else
        set_preview({ "  untracked directory: " .. item.path }, item.path, "untracked")
      end
      return
    end
    local want_cached = item.staged and st:sub(2, 2) == " "
    local args = want_cached and { "diff", "--cached", "--", item.path } or { "diff", "--", item.path }
    git.run(args, root, function(text)
      if seq ~= ui.preview_seq or not is_open() then
        return
      end
      if not text or vim.trim(text) == "" then
        git.run({ "diff", "HEAD", "--", item.path }, root, function(fallback)
          if seq ~= ui.preview_seq or not is_open() then
            return
          end
          local lines = fallback and vim.trim(fallback) ~= "" and vim.split(fallback, "\n", { plain = true })
            or { "  (no diff)" }
          set_preview(lines, item.path, diff_stats(lines))
        end)
        return
      end
      local lines = vim.split(text, "\n", { plain = true })
      local stats = diff_stats(lines)
      if want_cached then
        stats = stats ~= "" and (stats .. " staged") or "staged"
      end
      set_preview(lines, item.path, stats)
    end)
  elseif ui.tab == "commits" then
    git.run({ "show", "--stat", "--patch", item.hash }, root, function(text)
      if seq ~= ui.preview_seq or not is_open() then
        return
      end
      local lines = text and vim.split(text, "\n", { plain = true }) or { "  (unable to load commit)" }
      set_preview(lines, item.hash .. " " .. (item.subject or ""), diff_stats(lines))
    end)
  elseif ui.tab == "branches" then
    git.run({
      "log",
      "-n",
      "40",
      "--pretty=format:%h  %<(14,trunc)%cr  %<(16,trunc)%an  %s",
      item.name,
    }, root, function(text)
      if seq ~= ui.preview_seq or not is_open() then
        return
      end
      local lines = text and vim.trim(text) ~= "" and vim.split(text, "\n", { plain = true })
        or { "  (no commits)" }
      local count_info = (#lines == 1 and lines[1] == "  (no commits)") and "" or (#lines .. " commits")
      set_preview(lines, item.name, count_info)
    end)
  elseif ui.tab == "stash" then
    git.run({ "stash", "show", "-p", item.ref }, root, function(text)
      if seq ~= ui.preview_seq or not is_open() then
        return
      end
      local lines = text and vim.trim(text) ~= "" and vim.split(text, "\n", { plain = true })
        or { "  (empty stash)" }
      set_preview(lines, item.ref .. " " .. (item.subject or ""), diff_stats(lines))
    end)
  end
end

local function format_item_chunks(item, selected, row_w, on_kitty_ready)
  local edge_hl = selected and "CharmSelect" or "CharmFloat"
  local file_hl = selected and "CharmSelect" or "CharmFile"
  local meta_hl = selected and "CharmSelectMuted" or "CharmFaint"
  local inner_w = math.max(4, row_w - 2) -- 1-space left + 1-space right padding
  local chunks = { { " ", edge_hl } }

  if ui.tab == "status" then
    local st = item.status or "  "
    local x, y = st:sub(1, 1), st:sub(2, 2)
    local staged = item.staged == true
    local staged_glyph = staged and "●" or " "
    local staged_hl = selected and "CharmSelect" or (staged and "CharmSuccess" or "CharmFloat")

    local code
    if st == "??" then
      code = "?"
    elseif y ~= " " then
      code = y
    else
      code = x
    end

    local badge_hl
    if selected then
      badge_hl = "CharmSelect"
    elseif code == "D" then
      badge_hl = "CharmGitDel"
    elseif code == "A" or code == "?" then
      badge_hl = "CharmGitAdd"
    else
      badge_hl = "CharmGitMod"
    end

    local ic = item.path and item.path ~= "" and icon_for(item.path) or nil
    local icon_text, icon_hl, icon_w
    if ic then
      local kic = ic.svg and kitty.get(ic.svg, on_kitty_ready) or nil
      icon_text = kic and kic.text or ic.glyph
      icon_hl = kic and (selected and kic.hl_sel or kic.hl)
        or (selected and (ic.group_sel or "CharmSelect") or ic.group)
      icon_w = kic and kic.width or util.display_width(ic.glyph)
    end

    local prefix_w = 4 + (icon_w and (icon_w + 1) or 0)
    local path_w = math.max(4, inner_w - prefix_w)
    local path_txt = util.pad(util.truncate(item.path or "", path_w), path_w)
    chunks[#chunks + 1] = { staged_glyph, staged_hl }
    chunks[#chunks + 1] = { " ", edge_hl }
    chunks[#chunks + 1] = { code, badge_hl }
    chunks[#chunks + 1] = { " ", edge_hl }
    if icon_text then
      chunks[#chunks + 1] = { icon_text, icon_hl }
      chunks[#chunks + 1] = { " ", edge_hl }
    end
    chunks[#chunks + 1] = { path_txt, file_hl }
  elseif ui.tab == "commits" then
    local hash = item.hash or ""
    local hash_hl = selected and "CharmSelect" or "CharmGitHash"
    local hash_w = util.display_width(hash)
    local rest_w = math.max(4, inner_w - hash_w - 1)

    local author = (item.author or ""):match("^(%S+)") or ""
    local rel = compact_reltime(item.reltime or "")
    local meta = (author ~= "" and rel ~= "") and (author .. " " .. rel) or (rel ~= "" and rel or author)
    local meta_w = util.display_width(meta)

    chunks[#chunks + 1] = { hash, hash_hl }
    chunks[#chunks + 1] = { " ", edge_hl }

    if meta ~= "" and meta_w + 6 <= rest_w then
      local subj_w = rest_w - meta_w - 2
      local subj = util.pad(util.truncate(item.subject or "", subj_w), subj_w)
      chunks[#chunks + 1] = { subj, file_hl }
      chunks[#chunks + 1] = { "  ", edge_hl }
      chunks[#chunks + 1] = { meta, meta_hl }
    else
      local subj = util.pad(util.truncate(item.subject or "", rest_w), rest_w)
      chunks[#chunks + 1] = { subj, file_hl }
    end
  elseif ui.tab == "branches" then
    local mark = item.current and "*" or " "
    local mark_hl = selected and "CharmSelect" or (item.current and "CharmSuccess" or "CharmFloat")
    local name_hl = selected and "CharmSelect" or (item.current and "CharmSuccess" or "CharmFile")
    local name_w = math.max(4, inner_w - 2)
    local name_txt = util.pad(util.truncate(item.name or "", name_w), name_w)
    chunks[#chunks + 1] = { mark, mark_hl }
    chunks[#chunks + 1] = { " ", edge_hl }
    chunks[#chunks + 1] = { name_txt, name_hl }
  elseif ui.tab == "stash" then
    local ref = item.ref or ""
    local ref_hl = selected and "CharmSelect" or "CharmPrimary"
    local ref_w = util.display_width(ref)
    local msg_w = math.max(4, inner_w - ref_w - 1)
    local msg_txt = util.pad(util.truncate(item.subject or "", msg_w), msg_w)
    chunks[#chunks + 1] = { ref, ref_hl }
    chunks[#chunks + 1] = { " ", edge_hl }
    chunks[#chunks + 1] = { msg_txt, file_hl }
  end

  chunks[#chunks + 1] = { " ", edge_hl }
  return chunks
end

local function render_left()
  if not is_open() then
    return
  end
  local width = vim.api.nvim_win_get_width(ui.left_win)
  local height = vim.api.nvim_win_get_height(ui.left_win)
  local visible_rows = math.max(1, height - 5) -- lines 3 .. height-3

  local total = #ui.items
  if total == 0 then
    ui.idx = 1
    ui.scroll = 1
  else
    ui.idx = math.max(1, math.min(ui.idx, total))
    if ui.idx < ui.scroll then
      ui.scroll = ui.idx
    elseif ui.idx > ui.scroll + visible_rows - 1 then
      ui.scroll = ui.idx - visible_rows + 1
    end
    ui.scroll = math.max(1, math.min(ui.scroll, math.max(1, total - visible_rows + 1)))
  end

  vim.bo[ui.left_buf].modifiable = true
  vim.api.nvim_buf_set_lines(ui.left_buf, 0, -1, false, blank_lines(height))
  vim.bo[ui.left_buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(ui.left_buf, left_ns, 0, -1)

  -- Real line 0: Crush title bar ("Git ╱╱╱╱╱ main +12 -4")
  local branch = git.branch()
  local added, deleted = git.delta()
  local info_parts = {}
  if branch ~= "" then
    info_parts[#info_parts + 1] = branch
  end
  if added > 0 or deleted > 0 then
    info_parts[#info_parts + 1] = "+" .. tostring(added) .. " -" .. tostring(deleted)
  end
  local branch_info = table.concat(info_parts, " ")
  float.render_line_chunks(
    ui.left_buf,
    left_ns,
    0,
    float.title("Git", width, branch_info),
    { priority = 100 }
  )

  -- Real line 1: Soft-Forge tab strip (Status │ Commits │ Branches │ Stash)
  local tab_chunks = { { " ", "CharmFloat" } }
  ui.tab_hits = {}
  local tab_col = 2
  for i, t in ipairs(TABS) do
    if i > 1 then
      tab_chunks[#tab_chunks + 1] = { " │ ", "CharmSep" }
      tab_col = tab_col + 3
    end
    local w = util.display_width(t.label)
    ui.tab_hits[#ui.tab_hits + 1] = {
      id = t.id,
      start_col = tab_col,
      end_col = tab_col + w - 1,
    }
    local active = (t.id == ui.tab)
    local hovered = (t.id == ui.hover_tab)
    local hl = active and "CharmTabSel" or (hovered and "CharmPrimary" or "CharmMuted")
    tab_chunks[#tab_chunks + 1] = { t.label, hl }
    tab_col = tab_col + w
  end
  float.render_line_chunks(ui.left_buf, left_ns, 1, tab_chunks, { priority = 100 })

  -- Real line 2: blank line

  -- Real lines 3 .. height-3: scrollable item list
  if total == 0 then
    local empty_msg
    if ui.loading then
      empty_msg = "loading…"
    elseif ui.tab == "status" then
      empty_msg = "working tree clean"
    elseif ui.tab == "commits" then
      empty_msg = "no commits"
    elseif ui.tab == "branches" then
      empty_msg = "no branches"
    else
      empty_msg = "no stashes"
    end
    float.render_line_chunks(ui.left_buf, left_ns, 3, { { " " .. empty_msg, "CharmFaint" } }, { priority = 90 })
  else
    local has_scrollbar = total > visible_rows
    local row_w = has_scrollbar and math.max(8, width - 1) or width
    local thumb_start, thumb_end = float.scrollbar_thumb(total, visible_rows, ui.scroll)
    local function schedule_render_left()
      if ui._kitty_repaint or not is_open() then
        return
      end
      ui._kitty_repaint = true
      vim.schedule(function()
        ui._kitty_repaint = false
        if is_open() then
          render_left()
        end
      end)
    end

    for v = 1, visible_rows do
      local i = ui.scroll + v - 1
      local item = ui.items[i]
      if item then
        local row0 = 2 + v
        local selected = (i == ui.idx)
        local row = format_item_chunks(item, selected, row_w, schedule_render_left)
        if has_scrollbar then
          if thumb_start and v >= thumb_start and v <= thumb_end then
            row[#row + 1] = { "┃", "CharmScrollThumb" }
          else
            row[#row + 1] = { "│", "CharmScrollTrack" }
          end
        end
        if selected then
          float.render_line_chunks(ui.left_buf, left_ns, row0, row, {
            line_hl_group = "CharmSelect",
            hl_eol = true,
            priority = 200,
          })
        else
          float.render_line_chunks(ui.left_buf, left_ns, row0, row, { priority = 200 })
        end
      end
    end
  end

  -- Real line height-2: blank line

  -- Real line height-1: context-aware Crush hints footer
  float.render_line_chunks(
    ui.left_buf,
    left_ns,
    height - 1,
    float.hints(TAB_HINTS[ui.tab] or TAB_HINTS.status, width),
    { priority = 100 }
  )

  pcall(vim.api.nvim_win_set_cursor, ui.left_win, { 1, 0 })
end

local function load_tab(keep_idx)
  if not is_open() then
    return
  end
  if not keep_idx then
    ui.idx = 1
    ui.scroll = 1
  end
  local tab = ui.tab
  ui.loading = true

  if tab == "status" then
    git.refresh(true, function()
      if not is_open() or ui.tab ~= "status" then
        return
      end
      ui.loading = false
      ui.items = git.status_items()
      render_left()
      update_preview()
    end)
  elseif tab == "commits" then
    git.refresh(false)
    git.log_items(function(items)
      if not is_open() or ui.tab ~= "commits" then
        return
      end
      ui.loading = false
      ui.items = items
      render_left()
      update_preview()
    end)
  elseif tab == "branches" then
    git.refresh(false)
    git.branches(function(items)
      if not is_open() or ui.tab ~= "branches" then
        return
      end
      ui.loading = false
      ui.items = items
      render_left()
      update_preview()
    end)
  elseif tab == "stash" then
    git.refresh(false)
    git.stash_list(function(items)
      if not is_open() or ui.tab ~= "stash" then
        return
      end
      ui.loading = false
      ui.items = items
      render_left()
      update_preview()
    end)
  end
end

local function switch_tab(id)
  stop_hover_timer()
  ui.tab = id
  ui.hover_tab = nil
  ui.items = {}
  ui.idx = 1
  ui.scroll = 1
  ui.loading = true
  render_left()
  load_tab(false)
end

local function step_tab(delta)
  local cur = tab_index(ui.tab)
  local nxt = ((cur - 1 + delta) % #TABS) + 1
  switch_tab(TABS[nxt].id)
end

local function move(delta)
  if #ui.items == 0 then
    return
  end
  stop_hover_timer()
  ui.idx = math.max(1, math.min(#ui.items, ui.idx + delta))
  render_left()
  update_preview()
end

local function jump(pos)
  if #ui.items == 0 then
    return
  end
  stop_hover_timer()
  ui.idx = math.max(1, math.min(#ui.items, pos))
  render_left()
  update_preview()
end

local function visible_list_height()
  if ui.left_win and vim.api.nvim_win_is_valid(ui.left_win) then
    return math.max(1, vim.api.nvim_win_get_height(ui.left_win) - 5)
  end
  return 10
end

local function visible_preview_height()
  if ui.right_win and vim.api.nvim_win_is_valid(ui.right_win) then
    return math.max(1, vim.api.nvim_win_get_height(ui.right_win) - 4)
  end
  return 16
end

local function tab_at_col(col)
  for _, hit in ipairs(ui.tab_hits or {}) do
    if col >= hit.start_col and col <= hit.end_col then
      return hit.id
    end
  end
  return nil
end

local function list_row_to_idx(line)
  local vis = visible_list_height()
  local v = line - 3
  if v < 1 or v > vis then
    return nil
  end
  local idx = ui.scroll + v - 1
  if idx >= 1 and idx <= #ui.items then
    return idx
  end
  return nil
end

local function schedule_preview_update()
  stop_hover_timer()
  local timer = vim.uv.new_timer()
  if not timer then
    update_preview()
    return
  end
  ui.hover_timer = timer
  timer:start(60, 0, vim.schedule_wrap(function()
    if ui.hover_timer == timer then
      stop_hover_timer()
    end
    if is_open() then
      update_preview()
    end
  end))
end

local function refocus_left()
  if ui.left_win and vim.api.nvim_win_is_valid(ui.left_win) then
    pcall(vim.api.nvim_set_current_win, ui.left_win)
  end
end

-- Status actions

local function stage_toggle()
  if ui.tab ~= "status" then
    return
  end
  local item = current_item()
  if not item then
    return
  end
  local root = git.root()
  local st = item.status or "  "
  local fully_staged = item.staged and st:sub(2, 2) == " "
  if fully_staged then
    git.run({ "restore", "--staged", "--", item.path }, root, function(out)
      if out == nil then
        git.run({ "reset", "HEAD", "--", item.path }, root, function()
          notify("unstaged " .. item.path, "info")
          load_tab(true)
        end)
        return
      end
      notify("unstaged " .. item.path, "info")
      load_tab(true)
    end)
  else
    git.run({ "add", "--", item.path }, root, function(out, err)
      if out == nil then
        notify("stage failed: " .. vim.trim(err or ""), "fail")
        return
      end
      notify("staged " .. item.path, "okay")
      load_tab(true)
    end)
  end
end

local function stage_all()
  if ui.tab ~= "status" then
    return
  end
  git.run({ "add", "-A" }, git.root(), function(out, err)
    if out == nil then
      notify("stage all failed: " .. vim.trim(err or ""), "fail")
      return
    end
    notify("staged all changes", "okay")
    load_tab(true)
  end)
end

local function unstage_all()
  if ui.tab ~= "status" then
    return
  end
  git.run({ "reset", "HEAD" }, git.root(), function(out, err)
    if out == nil then
      notify("unstage all failed: " .. vim.trim(err or ""), "fail")
      return
    end
    notify("unstaged all changes", "info")
    load_tab(true)
  end)
end

local function discard_item()
  if ui.tab ~= "status" then
    return
  end
  local item = current_item()
  if not item then
    return
  end
  require("charm.ui.modal").confirm({
    title = "Discard",
    message = "Discard changes to " .. item.path .. "?",
    danger = true,
    default = false,
  }, function(ok)
    refocus_left()
    if not ok then
      return
    end
    local root = git.root() or vim.fn.getcwd()
    local st = item.status or "  "
    if st == "??" then
      vim.fn.delete(root .. "/" .. item.path, "rf")
      pcall(vim.cmd, "checktime")
      notify("removed " .. item.path, "okay")
      load_tab(true)
      return
    end
    local function checkout_file()
      git.run({ "checkout", "--", item.path }, root, function(out, err)
        if out == nil then
          notify("discard failed: " .. vim.trim(err or ""), "fail")
          return
        end
        pcall(vim.cmd, "checktime")
        notify("discarded " .. item.path, "okay")
        load_tab(true)
      end)
    end
    if item.staged then
      git.run({ "reset", "HEAD", "--", item.path }, root, function(out, err)
        if out == nil then
          notify("discard failed: " .. vim.trim(err or ""), "fail")
          return
        end
        if st:sub(1, 1) == "A" then
          vim.fn.delete(root .. "/" .. item.path, "rf")
          pcall(vim.cmd, "checktime")
          notify("discarded " .. item.path, "okay")
          load_tab(true)
          return
        end
        checkout_file()
      end)
    else
      checkout_file()
    end
  end)
end

local function commit_staged()
  if ui.tab ~= "status" then
    return
  end
  require("charm.ui.input").ask({
    prompt = "Commit message",
    default = "",
  }, function(msg)
    refocus_left()
    if not msg or vim.trim(msg) == "" then
      return
    end
    git.run({ "commit", "-m", msg }, git.root(), function(out, err)
      if out == nil then
        notify("commit failed: " .. vim.trim(err or ""), "fail")
        return
      end
      notify("committed: " .. util.truncate(msg, 40), "okay")
      load_tab(false)
    end)
  end)
end

local function amend_commit()
  if ui.tab ~= "status" then
    return
  end
  local root = git.root()
  git.run({ "log", "-1", "--pretty=%s" }, root, function(last_msg)
    if not is_open() then
      return
    end
    local prefill = last_msg and vim.trim(last_msg) or ""
    require("charm.ui.input").ask({
      prompt = "Amend commit",
      default = prefill,
    }, function(msg)
      refocus_left()
      if not msg or vim.trim(msg) == "" then
        return
      end
      git.run({ "commit", "--amend", "-m", msg }, root, function(out, err)
        if out == nil then
          notify("amend failed: " .. vim.trim(err or ""), "fail")
          return
        end
        notify("amended: " .. util.truncate(msg, 40), "okay")
        load_tab(false)
      end)
    end)
  end)
end

-- Remote actions (Status + Branches)

local function git_push()
  if ui.tab ~= "status" and ui.tab ~= "branches" then
    return
  end
  notify("pushing…", "info")
  git.run({ "push" }, git.root(), function(out, err)
    if out == nil then
      notify("push failed: " .. vim.trim(err or ""), "fail")
      return
    end
    notify("pushed!", "okay")
    git.refresh(true, function()
      if is_open() then
        load_tab(true)
      end
    end)
  end)
end

local function git_pull()
  if ui.tab ~= "status" and ui.tab ~= "branches" then
    return
  end
  notify("pulling…", "info")
  git.run({ "pull", "--rebase" }, git.root(), function(out, err)
    if out == nil then
      notify("pull failed: " .. vim.trim(err or ""), "fail")
      return
    end
    pcall(vim.cmd, "checktime")
    notify("pulled!", "okay")
    git.refresh(true, function()
      if is_open() then
        load_tab(true)
      end
    end)
  end)
end

-- Stash actions

local function stash_push()
  if ui.tab ~= "status" and ui.tab ~= "stash" then
    return
  end
  require("charm.ui.input").ask({
    prompt = "Stash message (optional)",
    default = "",
  }, function(msg)
    refocus_left()
    if msg == nil then
      return
    end
    local args = { "stash", "push" }
    if vim.trim(msg) ~= "" then
      args[#args + 1] = "-m"
      args[#args + 1] = vim.trim(msg)
    end
    git.run(args, git.root(), function(out, err)
      if out == nil then
        notify("stash failed: " .. vim.trim(err or ""), "fail")
        return
      end
      pcall(vim.cmd, "checktime")
      notify("stashed changes", "okay")
      git.refresh(true, function()
        if is_open() then
          load_tab(false)
        end
      end)
    end)
  end)
end

local function stash_pop()
  if ui.tab ~= "stash" then
    return
  end
  local item = current_item()
  if not item then
    return
  end
  git.run({ "stash", "pop", item.ref }, git.root(), function(out, err)
    if out == nil then
      notify("stash pop failed: " .. vim.trim(err or ""), "fail")
      return
    end
    pcall(vim.cmd, "checktime")
    notify("popped " .. item.ref, "okay")
    git.refresh(true, function()
      if is_open() then
        load_tab(true)
      end
    end)
  end)
end

-- Commits actions

local function yank_commit()
  if ui.tab ~= "commits" then
    return
  end
  local item = current_item()
  if not item or not item.hash then
    return
  end
  pcall(vim.fn.setreg, '"', item.hash)
  pcall(vim.fn.setreg, "+", item.hash)
  notify("yanked " .. item.hash, "okay")
end

-- Branches actions

local function new_branch()
  if ui.tab ~= "branches" then
    return
  end
  require("charm.ui.input").ask({
    prompt = "New branch",
    default = "",
  }, function(name)
    refocus_left()
    if not name or vim.trim(name) == "" then
      return
    end
    local target = vim.trim(name)
    git.run({ "checkout", "-b", target }, git.root(), function(out, err)
      if out == nil then
        notify("branch failed: " .. vim.trim(err or ""), "fail")
        return
      end
      pcall(vim.cmd, "checktime")
      notify("created & checked out " .. target, "okay")
      git.refresh(true, function()
        if is_open() then
          load_tab(false)
        end
      end)
    end)
  end)
end

local function delete_item()
  local item = current_item()
  if not item then
    return
  end
  local root = git.root()
  if ui.tab == "branches" then
    if item.current then
      notify("cannot delete current branch", "warn")
      return
    end
    require("charm.ui.modal").confirm({
      title = "Delete Branch",
      message = "Delete branch " .. item.name .. "?",
      danger = true,
      default = false,
    }, function(ok)
      refocus_left()
      if not ok then
        return
      end
      git.run({ "branch", "-d", item.name }, root, function(out, err)
        if out == nil then
          notify("delete failed: " .. vim.trim(err or ""), "fail")
          return
        end
        notify("deleted " .. item.name, "okay")
        git.refresh(true, function()
          if is_open() then
            load_tab(true)
          end
        end)
      end)
    end)
  elseif ui.tab == "stash" then
    require("charm.ui.modal").confirm({
      title = "Drop Stash",
      message = "Drop " .. item.ref .. " (" .. util.truncate(item.subject or "", 40) .. ")?",
      danger = true,
      default = false,
    }, function(ok)
      refocus_left()
      if not ok then
        return
      end
      git.run({ "stash", "drop", item.ref }, root, function(out, err)
        if out == nil then
          notify("stash drop failed: " .. vim.trim(err or ""), "fail")
          return
        end
        notify("dropped " .. item.ref, "okay")
        load_tab(true)
      end)
    end)
  end
end

-- Enter / activate per tab

local function activate_item()
  local item = current_item()
  if not item then
    return
  end
  local root = git.root() or vim.fn.getcwd()
  if ui.tab == "status" then
    local full = root .. "/" .. item.path
    close_all()
    require("charm.core.layout").open_file(full, "edit")
  elseif ui.tab == "commits" then
    git.run({ "show", "--stat", "--patch", item.hash }, root, function(text)
      if not is_open() then
        return
      end
      local lines = text and vim.split(text, "\n", { plain = true }) or { "  (unable to load commit)" }
      require("charm.ui.modal").viewer({
        title = item.hash .. " " .. util.truncate(item.subject or "", 48),
        lines = lines,
        ft = "diff",
        width = math.min(110, vim.o.columns - 8),
        height = math.min(34, vim.o.lines - 6),
        on_close = refocus_left,
      })
    end)
  elseif ui.tab == "branches" then
    local target = item.name:gsub("^origin/", "")
    git.run({ "checkout", target }, root, function(out, err)
      if out == nil then
        notify("checkout failed: " .. vim.trim(err or ""), "fail")
        return
      end
      pcall(vim.cmd, "checktime")
      notify("checked out " .. target, "okay")
      git.refresh(true, function()
        if is_open() then
          load_tab(false)
        end
      end)
    end)
  elseif ui.tab == "stash" then
    git.run({ "stash", "apply", item.ref }, root, function(out, err)
      if out == nil then
        notify("stash apply failed: " .. vim.trim(err or ""), "fail")
        return
      end
      pcall(vim.cmd, "checktime")
      notify("applied " .. item.ref, "okay")
      git.refresh(true, function()
        if is_open() then
          load_tab(true)
        end
      end)
    end)
  end
end

function M.open(tab)
  if is_open() then
    if tab then
      switch_tab(tab)
    end
    vim.api.nvim_set_current_win(ui.left_win)
    return
  end

  local function launch()
    if not git.root() then
      notify("not inside a git repository", "warn")
      return
    end

    ui.prev_win = vim.api.nvim_get_current_win()
    ui.tab = tab or "status"
    ui.items = {}
    ui.idx = 1
    ui.scroll = 1
    ui.loading = true
    ui.preview_lines = { "  loading…" }
    ui.preview_title = "Preview"
    ui.preview_stats = ""
    ui.preview_scroll = 1

    local geom = compute_layout()

    local rbuf, rwin = float.open({
      chrome = false,
      lines = blank_lines(geom.height),
      row = geom.top_row,
      col = geom.right_col,
      width = geom.right_w,
      height = geom.height,
      enter = false,
      scrim = false,
      modifiable = false,
      wrap = false,
      cursorline = false,
      filetype = "charm_forge_preview",
      border = "rounded",
      zindex = 50,
    })

    local lbuf, lwin = float.open({
      chrome = false,
      lines = blank_lines(geom.height),
      row = geom.top_row,
      col = geom.left_col,
      width = geom.left_w,
      height = geom.height,
      enter = true,
      scrim = true,
      modifiable = false,
      wrap = false,
      cursorline = false,
      filetype = "charm_forge",
      border = "rounded",
      zindex = 52,
    })

    if not lwin or not rwin then
      float.close(rwin)
      float.close(lwin)
      return
    end

    ui.left_buf = lbuf
    ui.left_win = lwin
    ui.right_buf = rbuf
    ui.right_win = rwin

    local lopts = { buffer = lbuf, nowait = true, silent = true }
    -- Tabs
    vim.keymap.set("n", "1", function() switch_tab("status") end, lopts)
    vim.keymap.set("n", "2", function() switch_tab("commits") end, lopts)
    vim.keymap.set("n", "3", function() switch_tab("branches") end, lopts)
    vim.keymap.set("n", "4", function() switch_tab("stash") end, lopts)
    vim.keymap.set("n", "<Tab>", function() step_tab(1) end, lopts)
    vim.keymap.set("n", "<S-Tab>", function() step_tab(-1) end, lopts)

    -- Navigation
    vim.keymap.set("n", "j", function() move(1) end, lopts)
    vim.keymap.set("n", "<Down>", function() move(1) end, lopts)
    vim.keymap.set("n", "k", function() move(-1) end, lopts)
    vim.keymap.set("n", "<Up>", function() move(-1) end, lopts)
    vim.keymap.set("n", "<PageDown>", function() move(visible_list_height()) end, lopts)
    vim.keymap.set("n", "<PageUp>", function() move(-visible_list_height()) end, lopts)
    vim.keymap.set("n", "gg", function() jump(1) end, lopts)
    vim.keymap.set("n", "G", function() jump(#ui.items) end, lopts)

    -- Actions
    vim.keymap.set("n", "s", stage_toggle, lopts)
    vim.keymap.set("n", "a", stage_all, lopts)
    vim.keymap.set("n", "u", unstage_all, lopts)
    vim.keymap.set("n", "x", discard_item, lopts)
    vim.keymap.set("n", "c", commit_staged, lopts)
    vim.keymap.set("n", "A", amend_commit, lopts)
    vim.keymap.set("n", "P", git_push, lopts)
    vim.keymap.set("n", "p", git_pull, lopts)
    vim.keymap.set("n", "S", stash_push, lopts)
    vim.keymap.set("n", "y", yank_commit, lopts)
    vim.keymap.set("n", "n", new_branch, lopts)
    vim.keymap.set("n", "o", stash_pop, lopts)
    vim.keymap.set("n", "D", delete_item, lopts)
    vim.keymap.set("n", "<CR>", activate_item, lopts)
    vim.keymap.set("n", "r", function()
      git.refresh(true, function()
        if is_open() then
          load_tab(true)
        end
      end)
    end, lopts)
    vim.keymap.set("n", "q", close_all, lopts)
    vim.keymap.set("n", "<Esc>", close_all, lopts)

    -- Preview scroll & focus from left pane
    vim.keymap.set("n", "<C-d>", function()
      local h = ui.right_win and vim.api.nvim_win_is_valid(ui.right_win) and vim.api.nvim_win_get_height(ui.right_win) or 20
      scroll_preview(math.max(1, math.floor((h - 4) / 2)))
    end, lopts)
    vim.keymap.set("n", "<C-u>", function()
      local h = ui.right_win and vim.api.nvim_win_is_valid(ui.right_win) and vim.api.nvim_win_get_height(ui.right_win) or 20
      scroll_preview(-math.max(1, math.floor((h - 4) / 2)))
    end, lopts)
    vim.keymap.set("n", "<C-l>", function()
      if ui.right_win and vim.api.nvim_win_is_valid(ui.right_win) then
        vim.api.nvim_set_current_win(ui.right_win)
      end
    end, lopts)
    vim.keymap.set("n", "<C-h>", "<Nop>", lopts)
    vim.keymap.set("n", "<C-j>", "<Nop>", lopts)
    vim.keymap.set("n", "<C-k>", "<Nop>", lopts)

    -- Right pane keymaps
    local ropts = { buffer = rbuf, nowait = true, silent = true }
    vim.keymap.set("n", "j", function() scroll_preview(1) end, ropts)
    vim.keymap.set("n", "<Down>", function() scroll_preview(1) end, ropts)
    vim.keymap.set("n", "k", function() scroll_preview(-1) end, ropts)
    vim.keymap.set("n", "<Up>", function() scroll_preview(-1) end, ropts)
    vim.keymap.set("n", "<PageDown>", function() scroll_preview(visible_preview_height()) end, ropts)
    vim.keymap.set("n", "<PageUp>", function() scroll_preview(-visible_preview_height()) end, ropts)
    vim.keymap.set("n", "<C-d>", function()
      local h = ui.right_win and vim.api.nvim_win_is_valid(ui.right_win) and vim.api.nvim_win_get_height(ui.right_win) or 20
      scroll_preview(math.max(1, math.floor((h - 4) / 2)))
    end, ropts)
    vim.keymap.set("n", "<C-u>", function()
      local h = ui.right_win and vim.api.nvim_win_is_valid(ui.right_win) and vim.api.nvim_win_get_height(ui.right_win) or 20
      scroll_preview(-math.max(1, math.floor((h - 4) / 2)))
    end, ropts)
    vim.keymap.set("n", "gg", function()
      ui.preview_scroll = 1
      render_right()
    end, ropts)
    vim.keymap.set("n", "G", function()
      scroll_preview(#ui.preview_lines)
    end, ropts)
    vim.keymap.set("n", "q", close_all, ropts)
    vim.keymap.set("n", "<Esc>", function()
      if ui.left_win and vim.api.nvim_win_is_valid(ui.left_win) then
        vim.api.nvim_set_current_win(ui.left_win)
      else
        close_all()
      end
    end, ropts)
    vim.keymap.set("n", "<C-h>", function()
      if ui.left_win and vim.api.nvim_win_is_valid(ui.left_win) then
        vim.api.nvim_set_current_win(ui.left_win)
      end
    end, ropts)
    vim.keymap.set("n", "<C-l>", "<Nop>", ropts)
    vim.keymap.set("n", "<C-j>", "<Nop>", ropts)
    vim.keymap.set("n", "<C-k>", "<Nop>", ropts)

    -- Mouse hover, click, double-click, and wheel scroll across both panes
    local function handle_mouse_move()
      if not is_open() then
        return
      end
      local pos = vim.fn.getmousepos()
      if not pos or pos.winid ~= ui.left_win then
        if ui.hover_tab ~= nil then
          ui.hover_tab = nil
          render_left()
        end
        return
      end
      if pos.line == 2 then
        local col = pos.wincol or pos.column or 0
        local hit = tab_at_col(col)
        if hit ~= ui.hover_tab then
          ui.hover_tab = hit
          render_left()
        end
        return
      end
      local need_render = false
      if ui.hover_tab ~= nil then
        ui.hover_tab = nil
        need_render = true
      end
      local idx = list_row_to_idx(pos.line or 0)
      if idx and idx ~= ui.idx then
        ui.idx = idx
        render_left()
        schedule_preview_update()
      elseif need_render then
        render_left()
      end
    end

    local function handle_left_click(double_click)
      if not is_open() then
        return
      end
      local pos = vim.fn.getmousepos()
      if not pos or pos.winid == 0 then
        close_all()
        return
      end
      if pos.winid == ui.right_win then
        if ui.right_win and vim.api.nvim_win_is_valid(ui.right_win) then
          pcall(vim.api.nvim_set_current_win, ui.right_win)
        end
        return
      end
      if pos.winid ~= ui.left_win then
        close_all()
        return
      end
      if vim.api.nvim_get_current_win() ~= ui.left_win then
        pcall(vim.api.nvim_set_current_win, ui.left_win)
      end
      if pos.line == 2 then
        local col = pos.wincol or pos.column or 0
        local hit = tab_at_col(col)
        if hit and hit ~= ui.tab then
          switch_tab(hit)
        end
        return
      end
      local idx = list_row_to_idx(pos.line or 0)
      if idx then
        if idx ~= ui.idx then
          stop_hover_timer()
          ui.idx = idx
          render_left()
          update_preview()
        end
        if double_click then
          activate_item()
        end
      end
    end

    local function handle_wheel(delta, default_right)
      if not is_open() then
        return
      end
      local pos = vim.fn.getmousepos()
      if pos and pos.winid == ui.right_win then
        scroll_preview(delta)
      elseif pos and pos.winid == ui.left_win then
        move(delta)
      elseif default_right then
        scroll_preview(delta)
      else
        move(delta)
      end
    end

    vim.keymap.set("n", "<MouseMove>", handle_mouse_move, lopts)
    vim.keymap.set("n", "<LeftMouse>", function() handle_left_click(false) end, lopts)
    vim.keymap.set("n", "<2-LeftMouse>", function() handle_left_click(true) end, lopts)
    vim.keymap.set("n", "<ScrollWheelDown>", function() handle_wheel(3, false) end, lopts)
    vim.keymap.set("n", "<ScrollWheelUp>", function() handle_wheel(-3, false) end, lopts)

    vim.keymap.set("n", "<MouseMove>", handle_mouse_move, ropts)
    vim.keymap.set("n", "<LeftMouse>", function() handle_left_click(false) end, ropts)
    vim.keymap.set("n", "<2-LeftMouse>", function() handle_left_click(true) end, ropts)
    vim.keymap.set("n", "<ScrollWheelDown>", function() handle_wheel(3, true) end, ropts)
    vim.keymap.set("n", "<ScrollWheelUp>", function() handle_wheel(-3, true) end, ropts)

    -- Lifecycle cleanup on BOTH panes
    for _, b in ipairs({ lbuf, rbuf }) do
      vim.api.nvim_create_autocmd("BufWipeout", {
        buffer = b,
        once = true,
        callback = function()
          close_all()
        end,
      })
    end
    for _, w in ipairs({ lwin, rwin }) do
      vim.api.nvim_create_autocmd("WinClosed", {
        pattern = tostring(w),
        once = true,
        callback = function()
          close_all()
        end,
      })
    end

    vim.api.nvim_create_autocmd("VimResized", {
      group = resize_group,
      callback = function()
        if not is_open() then
          return
        end
        local g = compute_layout()
        pcall(vim.api.nvim_win_set_config, ui.left_win, {
          relative = "editor",
          row = g.top_row,
          col = g.left_col,
          width = g.left_w,
          height = g.height,
        })
        if ui.right_win and vim.api.nvim_win_is_valid(ui.right_win) then
          pcall(vim.api.nvim_win_set_config, ui.right_win, {
            relative = "editor",
            row = g.top_row,
            col = g.right_col,
            width = g.right_w,
            height = g.height,
          })
        end
        render_left()
        render_right()
      end,
    })

    render_left()
    render_right()
    load_tab(false)
  end

  if git.root() then
    launch()
  else
    git.refresh(true, launch)
  end
end

function M.close()
  close_all()
end

function M.twig()
  if not util.executable("twig") then
    M.open("status")
    return
  end
  local root = git.root() or vim.fn.getcwd()
  local width = math.max(60, math.min(vim.o.columns - 4, math.floor(vim.o.columns * 0.92)))
  local height = math.max(18, math.min(vim.o.lines - 4, math.floor(vim.o.lines * 0.90)))
  local buf = vim.api.nvim_create_buf(false, true)
  local _, win = float.open({
    buf = buf,
    keep_buftype = true,
    title = "twig",
    width = width,
    height = height,
    enter = true,
    scrim = true,
    border = "rounded",
    filetype = "charm_twig",
    zindex = 55,
  })
  if not win then
    return
  end
  vim.fn.jobstart({ "twig", "-C", root }, {
    term = true,
    cwd = root,
    on_exit = function()
      vim.schedule(function()
        float.close(win)
        pcall(vim.cmd, "checktime")
        git.refresh(true)
      end)
    end,
  })
  vim.cmd("startinsert")
end

function M.lazygit()
  if not util.executable("lazygit") then
    M.open("status")
    return
  end
  local width = math.max(60, math.min(vim.o.columns - 4, math.floor(vim.o.columns * 0.90)))
  local height = math.max(18, math.min(vim.o.lines - 4, math.floor(vim.o.lines * 0.90)))
  local buf = vim.api.nvim_create_buf(false, true)
  local _, win = float.open({
    buf = buf,
    keep_buftype = true,
    title = "lazygit",
    width = width,
    height = height,
    enter = true,
    scrim = false,
    border = "rounded",
    filetype = "charm_lazygit",
    zindex = 55,
  })
  if not win then
    return
  end
  vim.fn.jobstart({ "lazygit" }, {
    term = true,
    cwd = git.root() or vim.fn.getcwd(),
    on_exit = function()
      vim.schedule(function()
        float.close(win)
        pcall(vim.cmd, "checktime")
        git.refresh(true)
      end)
    end,
  })
  vim.cmd("startinsert")
end

return M
