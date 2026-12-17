local float = require("charm.ui.float")
local layout = require("charm.core.layout")
local palette = require("charm.theme.palette")
local state = require("charm.core.state")
local util = require("charm.core.util")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_glow")
local group = vim.api.nvim_create_augroup("charm_glow", { clear = true })
local render_timer = nil

local TARGET_FT = {
  markdown = true,
  mdx = true,
  charm_crush = true,
  charm_glow = true,
}

local HEADING_MARKERS = {
  [2] = "◈ ",
  [3] = "◇ ",
  [4] = "▸ ",
  [5] = "· ",
  [6] = "· ",
}

local CALLOUTS = {
  NOTE = { hl = "CharmInfo", icon = "ℹ", label = "Note" },
  TIP = { hl = "CharmSuccess", icon = "✦", label = "Tip" },
  IMPORTANT = { hl = "CharmPrimary", icon = "◆", label = "Important" },
  WARNING = { hl = "CharmWarn", icon = "▲", label = "Warning" },
  CAUTION = { hl = "CharmError", icon = "×", label = "Caution" },
}

local IMAGE_EXTS = {
  png = true,
  jpg = true,
  jpeg = true,
  gif = true,
  webp = true,
  bmp = true,
  svg = true,
  avif = true,
  ico = true,
}

local function is_enabled()
  return state.get("ui.glamour") ~= false
end

local function is_target(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  return TARGET_FT[vim.bo[buf].filetype] == true
end

local function stop_render_timer()
  if render_timer then
    pcall(function()
      render_timer:stop()
      if not render_timer:is_closing() then
        render_timer:close()
      end
    end)
    render_timer = nil
  end
end

local function schedule_render(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if not render_timer or render_timer:is_closing() then
    render_timer = vim.uv.new_timer()
  else
    pcall(function()
      render_timer:stop()
    end)
  end
  render_timer:start(50, 0, vim.schedule_wrap(function()
    if vim.api.nvim_buf_is_valid(buf) and is_target(buf) then
      M.render_buf(buf)
    end
  end))
end

local function buf_win_width(buf)
  local wins = vim.fn.win_findbuf(buf)
  if wins and wins[1] and vim.api.nvim_win_is_valid(wins[1]) then
    return math.max(24, vim.api.nvim_win_get_width(wins[1]) - 2)
  end
  return 72
end

local function ensure_conceal(buf)
  local wins = vim.fn.win_findbuf(buf)
  for _, win in ipairs(wins or {}) do
    if vim.api.nvim_win_is_valid(win) then
      if vim.wo[win].conceallevel < 2 then
        vim.wo[win].conceallevel = 2
      end
      if vim.wo[win].concealcursor == "" then
        vim.wo[win].concealcursor = "nc"
      end
    end
  end
end

local function set_extmark(buf, row, col, opts)
  pcall(vim.api.nvim_buf_set_extmark, buf, ns, row, col, opts)
end

local function spans_overlap(spans, s, e)
  for _, sp in ipairs(spans) do
    if s <= sp[2] and e >= sp[1] then
      return true
    end
  end
  return false
end

local function add_span(spans, s, e)
  spans[#spans + 1] = { s, e }
end

local function resolve_image_path(buf, raw_path)
  if not raw_path or raw_path == "" then
    return nil
  end
  local path = vim.trim(raw_path)
  if path:sub(1, 1) == "<" then
    path = path:match("^<([^>]+)>") or path
  else
    path = path:match("^([^%s]+)") or path
  end
  if path == "" or path:match("^https?://") or path:match("^data:") then
    return nil
  end
  local clean = path:gsub("[?#].*$", "")
  local ext = clean:match("%.([%a%d]+)$")
  if not ext or not IMAGE_EXTS[ext:lower()] then
    return nil
  end

  local expanded = vim.fn.expand(clean)
  local candidate
  if expanded:sub(1, 1) == "/" then
    candidate = expanded
  else
    local buf_name = vim.api.nvim_buf_get_name(buf)
    local base_dir = (buf_name ~= "" and vim.fn.fnamemodify(buf_name, ":p:h")) or vim.fn.getcwd()
    candidate = vim.fn.fnamemodify(base_dir .. "/" .. expanded, ":p")
  end

  local st = vim.uv.fs_stat(candidate)
  if st and st.type == "file" then
    return candidate
  end
  return nil
end

local function render_inline(buf, row, line, start_pos, win_w)
  local len = #line
  local init = start_pos or 1
  if init > len then
    return
  end

  local occupied = {}

  -- 1. Inline code: `code`
  local pos = init
  while pos <= len do
    local s, e = line:find("`[^`]+`", pos)
    if not s then
      break
    end
    set_extmark(buf, row, s - 1, {
      end_col = s,
      conceal = "",
      priority = 92,
    })
    if s < e - 1 then
      set_extmark(buf, row, s, {
        end_col = e - 1,
        hl_group = "CharmGlowCode",
        priority = 90,
      })
    end
    set_extmark(buf, row, e - 1, {
      end_col = e,
      conceal = "",
      priority = 92,
    })
    add_span(occupied, s, e)
    pos = e + 1
  end

  -- 2. Inline images: ![alt](path)
  pos = init
  while pos <= len do
    local s, e, alt, raw_path = line:find("!%[([^%]]*)%]%(([^%)]+)%)", pos)
    if not s then
      break
    end
    if not spans_overlap(occupied, s, e) then
      local full_path = resolve_image_path(buf, raw_path)
      if full_path then
        local fname = vim.fn.fnamemodify(full_path, ":t")
        set_extmark(buf, row, 0, {
          virt_text = { { " 🖼 " .. fname .. " ", "CharmAccent" } },
          virt_text_pos = "eol",
          priority = 95,
        })
        local ok_media, media = pcall(require, "charm.tools.media")
        if ok_media and type(media) == "table" and type(media.render_inline_image) == "function" then
          pcall(media.render_inline_image, buf, row, full_path, {
            alt = alt,
            win_w = win_w,
          })
        end
      end
      add_span(occupied, s, e)
    end
    pos = e + 1
  end

  -- 3. Links: [label](url)
  pos = init
  while pos <= len do
    local s, e, label = line:find("%[([^%]]+)%]%(([^%)]+)%)", pos)
    if not s then
      break
    end
    local is_img = s > 1 and line:sub(s - 1, s - 1) == "!"
    if not is_img and not spans_overlap(occupied, s, e) then
      local label_end = s + #label
      set_extmark(buf, row, s - 1, {
        end_col = s,
        conceal = "",
        priority = 92,
      })
      set_extmark(buf, row, s, {
        end_col = label_end,
        hl_group = "CharmGlowLink",
        priority = 88,
      })
      set_extmark(buf, row, label_end, {
        end_col = e,
        conceal = "",
        virt_text = { { " ↗", "CharmFaint" } },
        virt_text_pos = "inline",
        priority = 92,
      })
      add_span(occupied, s, e)
    end
    pos = e + 1
  end

  -- 4. Bold: **bold** and __bold__
  for _, pat in ipairs({ "%*%*([^%*]+)%*%*", "__([^_]+)__" }) do
    local is_under = pat:sub(1, 1) == "_"
    pos = init
    while pos <= len do
      local s, e = line:find(pat, pos)
      if not s then
        break
      end
      local valid = not spans_overlap(occupied, s, e)
      if valid and is_under then
        local prev_ch = s > 1 and line:sub(s - 1, s - 1) or ""
        local next_ch = e < len and line:sub(e + 1, e + 1) or ""
        if prev_ch:match("[%w_]") or next_ch:match("[%w_]") then
          valid = false
        end
      end
      if valid and s + 1 < e - 2 then
        set_extmark(buf, row, s - 1, {
          end_col = s + 1,
          conceal = "",
          priority = 87,
        })
        set_extmark(buf, row, s + 1, {
          end_col = e - 2,
          hl_group = "@markup.strong",
          priority = 86,
        })
        set_extmark(buf, row, e - 2, {
          end_col = e,
          conceal = "",
          priority = 87,
        })
        add_span(occupied, s, s + 1)
        add_span(occupied, e - 1, e)
      end
      pos = e + 1
    end
  end

  -- 5. Strikethrough: ~~strike~~
  pos = init
  while pos <= len do
    local s, e = line:find("~~([^~]+)~~", pos)
    if not s then
      break
    end
    if not spans_overlap(occupied, s, e) and s + 1 < e - 2 then
      set_extmark(buf, row, s - 1, {
        end_col = s + 1,
        conceal = "",
        priority = 86,
      })
      set_extmark(buf, row, s + 1, {
        end_col = e - 2,
        hl_group = "@markup.strikethrough",
        priority = 85,
      })
      set_extmark(buf, row, e - 2, {
        end_col = e,
        conceal = "",
        priority = 86,
      })
      add_span(occupied, s, s + 1)
      add_span(occupied, e - 1, e)
    end
    pos = e + 1
  end

  -- 6. Italic: *italic* and _italic_
  for _, spec in ipairs({
    { pat = "%*([^%*]+)%*", ch = "*", under = false },
    { pat = "_([^_]+)_", ch = "_", under = true },
  }) do
    pos = init
    while pos <= len do
      local s, e, inner = line:find(spec.pat, pos)
      if not s then
        break
      end
      local valid = inner and not inner:match("^%s") and not inner:match("%s$")
        and not spans_overlap(occupied, s, s)
        and not spans_overlap(occupied, e, e)
      if valid then
        local prev_ch = s > 1 and line:sub(s - 1, s - 1) or ""
        local next_ch = e < len and line:sub(e + 1, e + 1) or ""
        if prev_ch == spec.ch or next_ch == spec.ch then
          valid = false
        elseif spec.under and (prev_ch:match("[%w_]") or next_ch:match("[%w_]")) then
          valid = false
        end
      end
      if valid and s < e - 1 then
        set_extmark(buf, row, s - 1, {
          end_col = s,
          conceal = "",
          priority = 85,
        })
        set_extmark(buf, row, s, {
          end_col = e - 1,
          hl_group = "@markup.italic",
          priority = 84,
        })
        set_extmark(buf, row, e - 1, {
          end_col = e,
          conceal = "",
          priority = 85,
        })
        add_span(occupied, s, s)
        add_span(occupied, e, e)
      end
      pos = e + 1
    end
  end
end

local function is_table_row(line)
  local trimmed = vim.trim(line)
  return #trimmed >= 3 and trimmed:sub(1, 1) == "|" and trimmed:sub(-1) == "|"
end

local function is_table_sep(line)
  if not is_table_row(line) then
    return false
  end
  local trimmed = vim.trim(line)
  local inner = trimmed:sub(2, -2)
  local has_dash = false
  for cell in (inner .. "|"):gmatch("([^|]*)|") do
    if not cell:match("^%s*:?%-+:?%s*$") then
      return false
    end
    has_dash = true
  end
  return has_dash
end

local function build_table_border(ref_line, left_ch, mid_ch, right_ch)
  local indent = ref_line:match("^(%s*)") or ""
  local body = vim.trim(ref_line)
  local pipes = {}
  local pos = 1
  while true do
    local p = body:find("|", pos, true)
    if not p then
      break
    end
    pipes[#pipes + 1] = p
    pos = p + 1
  end
  if #pipes < 2 then
    return indent .. left_ch .. string.rep("─", math.max(3, util.display_width(body) - 2)) .. right_ch
  end

  local out = { indent }
  for k = 1, #pipes do
    if k == 1 then
      out[#out + 1] = left_ch
    elseif k == #pipes then
      out[#out + 1] = right_ch
    else
      out[#out + 1] = mid_ch
    end
    if k < #pipes then
      local seg = body:sub(pipes[k] + 1, pipes[k + 1] - 1)
      local seg_w = math.max(1, util.display_width(seg))
      out[#out + 1] = string.rep("─", seg_w)
    end
  end
  return table.concat(out)
end

local function render_table_block(buf, lines, t_start, t_end, sep_idx, skip_row, win_w)
  local sep_line = lines[sep_idx]
  local top_rule = build_table_border(sep_line, "╭", "┬", "╮")
  local mid_rule = build_table_border(sep_line, "├", "┼", "┤")
  local bot_rule = build_table_border(sep_line, "╰", "┴", "╯")

  local first_row = t_start - 1
  if first_row ~= skip_row then
    set_extmark(buf, first_row, 0, {
      virt_lines = { { { top_rule, "CharmSep" } } },
      virt_lines_above = true,
      priority = 95,
    })
  end

  for idx = t_start, t_end do
    local row = idx - 1
    local line = lines[idx]
    if row ~= skip_row then
      if idx == sep_idx then
        local sep_indent = line:match("^(%s*)") or ""
        local trimmed_mid = mid_rule:sub(#sep_indent + 1)
        set_extmark(buf, row, #sep_indent, {
          virt_text = { { trimmed_mid, "CharmSep" } },
          virt_text_pos = "overlay",
          priority = 105,
        })
      else
        local is_header = idx < sep_idx
        local pipe_positions = {}
        local p = 1
        while true do
          local found = line:find("|", p, true)
          if not found then
            break
          end
          pipe_positions[#pipe_positions + 1] = found
          set_extmark(buf, row, found - 1, {
            virt_text = { { "│", "CharmSep" } },
            virt_text_pos = "overlay",
            priority = 105,
          })
          p = found + 1
        end

        if is_header then
          for k = 1, #pipe_positions - 1 do
            local cs = pipe_positions[k]
            local ce = pipe_positions[k + 1] - 1
            if cs < ce then
              set_extmark(buf, row, cs, {
                end_col = ce,
                hl_group = "CharmPrimary",
                priority = 90,
              })
            end
          end
        else
          render_inline(buf, row, line, 1, win_w)
        end
      end
    end
  end

  local last_row = t_end - 1
  if last_row ~= skip_row then
    set_extmark(buf, last_row, 0, {
      virt_lines = { { { bot_rule, "CharmSep" } } },
      priority = 95,
    })
  end
end

local function render_callout_block(buf, lines, c_start, c_end, spec, skip_row, win_w)
  for idx = c_start, c_end do
    local row = idx - 1
    local line = lines[idx]

    set_extmark(buf, row, 0, {
      line_hl_group = "CharmGlowCodeBlock",
      priority = 60,
    })

    if row ~= skip_row then
      if idx == c_start then
        local indent, tag_end, extra = line:match("^(%s*)>%s*%[!%u+%]()(.*)$")
        local col = #(indent or "")
        local custom = vim.trim(extra or "")
        if custom == "" then
          set_extmark(buf, row, col, {
            end_col = #line,
            conceal = "",
            virt_text = {
              { "▌ ", spec.hl },
              { spec.icon .. " " .. spec.label, spec.hl },
            },
            virt_text_pos = "inline",
            priority = 105,
          })
        else
          local conceal_end = (tag_end or (#line + 1)) - 1
          set_extmark(buf, row, col, {
            end_col = conceal_end,
            conceal = "",
            virt_text = {
              { "▌ ", spec.hl },
              { spec.icon .. " ", spec.hl },
            },
            virt_text_pos = "inline",
            priority = 105,
          })
          if conceal_end < #line then
            set_extmark(buf, row, conceal_end, {
              end_col = #line,
              hl_group = spec.hl,
              priority = 95,
            })
          end
        end
      else
        local indent, after_gt = line:match("^(%s*)>%s?()")
        local col = #(indent or "")
        local conceal_end = (after_gt or (col + 2)) - 1
        conceal_end = math.min(#line, math.max(col + 1, conceal_end))
        set_extmark(buf, row, col, {
          end_col = conceal_end,
          conceal = "",
          virt_text = { { "▌ ", spec.hl } },
          virt_text_pos = "inline",
          priority = 105,
        })
        render_inline(buf, row, line, conceal_end + 1, win_w)
      end
    end
  end
end

local function indent_width(ws)
  local w = 0
  for i = 1, #ws do
    if ws:sub(i, i) == "\t" then
      w = w + 2
    else
      w = w + 1
    end
  end
  return w
end

function M.render_buf(buf, opts)
  buf = buf or vim.api.nvim_get_current_buf()
  opts = opts or {}
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if not opts.force and not is_target(buf) then
    return
  end

  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)

  if not opts.force and not is_enabled() then
    return
  end

  local count = vim.api.nvim_buf_line_count(buf)
  if count == 0 or count > 4000 then
    return
  end

  ensure_conceal(buf)

  local skip_row = -1
  if not opts.force and vim.api.nvim_get_current_buf() == buf then
    local mode = vim.fn.mode()
    if mode:match("^[iR]") then
      local ok, cur = pcall(vim.api.nvim_win_get_cursor, 0)
      if ok and cur then
        skip_row = cur[1] - 1
      end
    end
  end

  local win_w = buf_win_width(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, count, false)
  local in_code = false
  local fence_char = nil
  local fence_len = 0

  local i = 1
  while i <= count do
    local line = lines[i]
    local row = i - 1

    if in_code then
      set_extmark(buf, row, 0, {
        line_hl_group = "CharmGlowCodeBlock",
        priority = 60,
      })
      local close_indent, close_fence = line:match("^(%s*)(" .. fence_char .. "+)%s*$")
      if close_fence and #close_fence >= fence_len then
        if row ~= skip_row then
          local c_indent = #(close_indent or "")
          local rule_len = math.max(12, win_w - c_indent - 1)
          local orig_w = util.display_width(line:sub(c_indent + 1))
          if rule_len + 1 < orig_w then
            rule_len = orig_w - 1
          end
          set_extmark(buf, row, c_indent, {
            virt_text = { { "╰" .. string.rep("─", rule_len), "CharmSep" } },
            virt_text_pos = "overlay",
            priority = 110,
          })
        end
        in_code = false
        fence_char = nil
        fence_len = 0
      end
      i = i + 1
    else
      local indent, fence, rest = line:match("^(%s*)(```+)(.*)$")
      if not fence then
        indent, fence, rest = line:match("^(%s*)(~~~+)(.*)$")
      end

      if fence then
        in_code = true
        fence_char = fence:sub(1, 1)
        fence_len = #fence
        set_extmark(buf, row, 0, {
          line_hl_group = "CharmGlowCodeBlock",
          priority = 60,
        })
        if row ~= skip_row then
          local lang = vim.trim((rest or ""):match("^([^%s]+)") or "")
          local badge = lang ~= "" and (" ◈ " .. lang .. " ") or " ◈ code "
          local left = "╭─"
          local avail = math.max(16, win_w - #indent)
          local used = util.display_width(left) + util.display_width(badge) + 1
          local rem = math.max(4, avail - used)
          local orig_w = util.display_width(line:sub(#indent + 1))
          if used + rem < orig_w then
            rem = orig_w - used
          end
          set_extmark(buf, row, #indent, {
            virt_text = {
              { left, "CharmSep" },
              { badge, "CharmBadge" },
              { " " .. string.rep("─", rem), "CharmSep" },
            },
            virt_text_pos = "overlay",
            priority = 110,
          })
        end
        i = i + 1
      elseif is_table_row(line) then
        local t_end = i
        local sep_idx = nil
        while t_end + 1 <= count and is_table_row(lines[t_end + 1]) do
          t_end = t_end + 1
          if not sep_idx and is_table_sep(lines[t_end]) then
            sep_idx = t_end
          end
        end
        if t_end > i and sep_idx then
          render_table_block(buf, lines, i, t_end, sep_idx, skip_row, win_w)
          i = t_end + 1
        else
          if row ~= skip_row then
            render_inline(buf, row, line, 1, win_w)
          end
          i = i + 1
        end
      elseif line:match("^%s*>%s*%[!(%u+)%]") then
        local kind = line:match("^%s*>%s*%[!(%u+)%]")
        local spec = CALLOUTS[kind] or {
          hl = "CharmInfo",
          icon = "ℹ",
          label = kind:sub(1, 1) .. kind:sub(2):lower(),
        }
        local c_end = i
        while c_end + 1 <= count and lines[c_end + 1]:match("^%s*>") do
          c_end = c_end + 1
        end
        render_callout_block(buf, lines, i, c_end, spec, skip_row, win_w)
        i = c_end + 1
      else
        if row ~= skip_row then
          local hashes, ws, title = line:match("^(#+)(%s+)(.+)$")
          if hashes and title and #hashes <= 6 then
            local level = #hashes
            local prefix_len = #hashes + #ws
            local hl_group = "CharmGlowH" .. level
            if level == 1 then
              set_extmark(buf, row, 0, {
                end_col = prefix_len,
                conceal = "",
                priority = 95,
              })
              set_extmark(buf, row, prefix_len, {
                end_col = #line,
                hl_group = "CharmGlowH1",
                priority = 100,
              })
              local rule_w = math.max(1, math.min(win_w - 2, util.display_width(title) + 4))
              set_extmark(buf, row, 0, {
                virt_lines = { { { string.rep("─", rule_w), "CharmSep" } } },
                priority = 95,
              })
            else
              local marker = HEADING_MARKERS[level] or "· "
              set_extmark(buf, row, 0, {
                end_col = prefix_len,
                conceal = "",
                virt_text = { { marker, hl_group } },
                virt_text_pos = "inline",
                priority = 95,
              })
              set_extmark(buf, row, prefix_len, {
                end_col = #line,
                hl_group = hl_group,
                priority = 100,
              })
            end
            render_inline(buf, row, line, prefix_len + 1, win_w)
          elseif line:match("^%s*([%-%*_])%s*%1%s*%1[%-%*_%s]*$") then
            local rule = string.rep("─", math.max(20, win_w))
            set_extmark(buf, row, 0, {
              virt_text = { { rule, "CharmGlowRule" } },
              virt_text_pos = "overlay",
              priority = 100,
            })
          elseif line:match("^%s*>") then
            local pos_q = 1
            local depth = 0
            local last_gt = 0
            while pos_q <= #line do
              local s_ws, e_ws = line:find("^%s*", pos_q)
              pos_q = (e_ws or pos_q - 1) + 1
              if pos_q <= #line and line:sub(pos_q, pos_q) == ">" then
                depth = depth + 1
                last_gt = pos_q
                local rail_hl = depth == 1 and "CharmRail" or "CharmPrimary"
                set_extmark(buf, row, pos_q - 1, {
                  virt_text = { { "│", rail_hl } },
                  virt_text_pos = "overlay",
                  priority = 100,
                })
                pos_q = pos_q + 1
              else
                break
              end
            end
            if last_gt < #line then
              set_extmark(buf, row, last_gt, {
                end_col = #line,
                hl_group = "CharmGlowQuote",
                priority = 80,
              })
              render_inline(buf, row, line, last_gt + 1, win_w)
            end
          else
            local cb_prefix, cb_state = line:match("^(%s*[-*+]%s+%[([ xX%-])%])%s+")
            if cb_prefix and cb_state then
              local cb_indent = cb_prefix:match("^(%s*)") or ""
              local col = #cb_indent
              local icon, hl_group
              local checked = cb_state == "x" or cb_state == "X"
              if checked then
                icon = "✓"
                hl_group = "CharmGlowCheck"
              elseif cb_state == "-" then
                icon = "◐"
                hl_group = "CharmWarn"
              else
                icon = "○"
                hl_group = "CharmMuted"
              end
              local end_col = math.min(#line, #cb_prefix)
              set_extmark(buf, row, col, {
                end_col = end_col,
                conceal = "",
                virt_text = { { icon, hl_group } },
                virt_text_pos = "inline",
                priority = 100,
              })
              if checked and end_col < #line then
                set_extmark(buf, row, end_col, {
                  end_col = #line,
                  hl_group = "CharmMuted",
                  priority = 75,
                })
              end
              render_inline(buf, row, line, end_col + 1, win_w)
            else
              local li_indent = line:match("^(%s*)[%-%*%+]%s+")
              if li_indent then
                local col = #li_indent
                local depth = math.floor(indent_width(li_indent) / 2)
                local bullet, bullet_hl
                if depth == 0 then
                  bullet = "•"
                  bullet_hl = "CharmSecondary"
                elseif depth == 1 then
                  bullet = "◦"
                  bullet_hl = "CharmMuted"
                else
                  bullet = "▪"
                  bullet_hl = "CharmMuted"
                end
                set_extmark(buf, row, col, {
                  virt_text = { { bullet, bullet_hl } },
                  virt_text_pos = "overlay",
                  priority = 100,
                })
                render_inline(buf, row, line, col + 2, win_w)
              else
                render_inline(buf, row, line, 1, win_w)
              end
            end
          end
        end
        i = i + 1
      end
    end
  end
end

local function refresh_all()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and is_target(buf) then
      M.render_buf(buf)
    end
  end
end

function M.toggle()
  local next_val = state.toggle("ui.glamour")
  refresh_all()
  pcall(function()
    require("charm.ui.notify").push("glamour markdown " .. (next_val and "enabled" or "disabled"), "info")
  end)
  return next_val
end

local function open_external_glow(path)
  if not path or path == "" or not util.executable("glow") then
    return
  end
  local width = math.floor(vim.o.columns * 0.82)
  local height = math.floor(vim.o.lines * 0.85)
  local style = palette.current().light and "light" or "dark"
  local term_buf = vim.api.nvim_create_buf(false, true)
  local buf, win = float.open({
    buf = term_buf,
    keep_buftype = true,
    title = "glow · " .. vim.fn.fnamemodify(path, ":t"),
    width = width,
    height = height,
    scrim = true,
    enter = true,
    modifiable = true,
    filetype = "charm_glow",
    hints = {
      { "j/k", "scroll" },
      { "q", "close" },
    },
  })
  if not buf or not win then
    return
  end
  local cmd = { "glow", "-p", "-s", style, "-w", tostring(math.max(40, width - 2)), path }
  vim.api.nvim_win_call(win, function()
    vim.fn.jobstart(cmd, {
      term = true,
      on_exit = function()
        vim.schedule(function()
          float.close(win)
        end)
      end,
    })
  end)
  vim.keymap.set("n", "q", function()
    float.close(win)
  end, { buffer = buf, nowait = true, silent = true })
  vim.cmd("startinsert")
end

function M.read(path_or_buf)
  if not util.has_ui() then
    return
  end

  local lines
  local file_path
  local label = "glow"

  if type(path_or_buf) == "string" and path_or_buf ~= "" then
    file_path = vim.fn.fnamemodify(path_or_buf, ":p")
    if vim.fn.filereadable(file_path) == 0 then
      require("charm.ui.notify").push("cannot read file: " .. path_or_buf, "fail")
      return
    end
    lines = vim.fn.readfile(file_path)
    label = "glow · " .. vim.fn.fnamemodify(file_path, ":t")
  else
    local src = type(path_or_buf) == "number" and path_or_buf or vim.api.nvim_get_current_buf()
    if not vim.api.nvim_buf_is_valid(src) then
      return
    end
    lines = vim.api.nvim_buf_get_lines(src, 0, -1, false)
    local name = vim.api.nvim_buf_get_name(src)
    if name ~= "" then
      file_path = vim.fn.fnamemodify(name, ":p")
      label = "glow · " .. vim.fn.fnamemodify(file_path, ":t")
    end
  end

  if not lines or #lines == 0 then
    lines = { "" }
  end

  local has_glow = file_path ~= nil and util.executable("glow")
  local hints = {
    { "j/k", "scroll" },
    { "/", "search" },
    { "e", "edit" },
  }
  if has_glow then
    hints[#hints + 1] = { "g", "glow" }
  end
  hints[#hints + 1] = { "q", "close" }

  local width = math.floor(vim.o.columns * 0.82)
  local height = math.floor(vim.o.lines * 0.85)
  local buf, win = float.open({
    title = label,
    lines = lines,
    width = width,
    height = height,
    scrim = true,
    enter = true,
    wrap = true,
    modifiable = false,
    filetype = "charm_glow",
    hints = hints,
  })

  vim.wo[win].conceallevel = 2
  vim.wo[win].concealcursor = "nvic"
  vim.wo[win].linebreak = true
  pcall(vim.treesitter.start, buf, "markdown")
  M.render_buf(buf, { force = true })

  local function map(lhs, rhs)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true })
  end

  map("q", function()
    float.close(win)
  end)
  map("<Esc>", function()
    float.close(win)
  end)
  map("j", "gj")
  map("k", "gk")
  map("<PageDown>", "<C-f>")
  map("<PageUp>", "<C-b>")
  map("<ScrollWheelDown>", "3<C-e>")
  map("<ScrollWheelUp>", "3<C-y>")
  map("e", function()
    float.close(win)
    if file_path then
      layout.open_file(file_path, "edit")
    end
  end)
  if has_glow then
    map("g", function()
      float.close(win)
      open_external_glow(file_path)
    end)
  end
end

function M.stash()
  local root = require("charm.tools.git").root() or vim.fn.getcwd()
  local cmd
  if util.executable("rg") then
    cmd = {
      "rg",
      "--files",
      "--glob",
      "*.md",
      "--glob",
      "*.mdx",
      "--glob",
      "!.git",
      "--glob",
      "!**/.git/**",
      "--glob",
      "!**/node_modules/**",
      "--color",
      "never",
    }
  elseif util.executable("fd") then
    cmd = {
      "fd",
      "--type",
      "f",
      "-e",
      "md",
      "-e",
      "mdx",
      "--exclude",
      ".git",
      "--exclude",
      "node_modules",
    }
  else
    cmd = {
      "find",
      ".",
      "-type",
      "f",
      "(",
      "-name",
      "*.md",
      "-o",
      "-name",
      "*.mdx",
      ")",
      "-not",
      "-path",
      "*/.git/*",
      "-not",
      "-path",
      "*/node_modules/*",
    }
  end

  local picker = require("charm.ui.picker").open({
    title = "glow stash",
    loading = true,
    hints = {
      { "enter", "read" },
      { "c-v", "vsplit" },
      { "c-x", "split" },
      { "esc", "close" },
    },
    format = function(item)
      if item.ago and item.ago ~= "" then
        return item.rel .. "  " .. item.ago
      end
      return item.rel
    end,
    preview = function(item)
      if not item or not item.full or vim.fn.filereadable(item.full) == 0 then
        return { "" }, "markdown"
      end
      local lines = vim.fn.readfile(item.full, "", 80)
      return lines, "markdown"
    end,
    on_close = function(res)
      if not res or not res.item then
        return
      end
      local full = res.item.full
      if res.how == "vsplit" or res.how == "split" or res.how == "tab" then
        layout.open_file(full, res.how)
      else
        M.read(full)
      end
    end,
  })
  if not picker then
    return
  end

  picker.job = vim.system(cmd, { cwd = root, text = true }, function(obj)
    vim.schedule(function()
      if picker.closed then
        return
      end
      local items = {}
      local stdout = obj.stdout or ""
      for line in stdout:gmatch("[^\r\n]+") do
        local rel = line:gsub("^%./", "")
        if rel ~= "" then
          local full = root .. "/" .. rel
          local st = vim.uv.fs_stat(full)
          local mtime = st and st.mtime and st.mtime.sec or 0
          items[#items + 1] = {
            text = rel,
            path = rel,
            rel = rel,
            full = full,
            mtime = mtime,
            ago = util.relative_time(mtime),
          }
        end
      end
      table.sort(items, function(a, b)
        if a.mtime == b.mtime then
          return a.rel < b.rel
        end
        return a.mtime > b.mtime
      end)
      picker:set_items(items)
    end)
  end)
end

M.open = M.read

function M.setup()
  vim.api.nvim_create_autocmd({
    "BufEnter",
    "BufWritePost",
    "TextChanged",
    "InsertEnter",
    "InsertLeave",
  }, {
    group = group,
    callback = function(ev)
      if is_target(ev.buf) then
        M.render_buf(ev.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "TextChangedI", "CursorMovedI" }, {
    group = group,
    callback = function(ev)
      if is_target(ev.buf) then
        schedule_render(ev.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = stop_render_timer,
  })

  state.on("ui.glamour", function()
    vim.schedule(refresh_all)
  end)
end

return M
