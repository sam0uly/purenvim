local util = require("charm.core.util")
local float = require("charm.ui.float")

local M = {}

local ui_ns = vim.api.nvim_create_namespace("charm_cmdline_ui")
local pop_ns = vim.api.nvim_create_namespace("charm_cmdline_popup")
local attached = false
local all_cmds_cache = nil
local user_cmds_set = nil
local stepping = false
local step_expected = nil

local COMMON_COMMANDS = {
  { text = "w", kind = "cmd" },
  { text = "q", kind = "cmd" },
  { text = "qa", kind = "cmd" },
  { text = "wq", kind = "cmd" },
  { text = "e", kind = "cmd" },
  { text = "vsplit", kind = "cmd" },
  { text = "split", kind = "cmd" },
  { text = "checkhealth", kind = "cmd" },
  { text = "CharmSettings", kind = "user" },
  { text = "CharmTheme", kind = "user" },
  { text = "CharmBrowse", kind = "user" },
  { text = "CharmForge", kind = "user" },
  { text = "CharmDebug", kind = "user" },
  { text = "CharmExplorer", kind = "user" },
  { text = "CharmHelp", kind = "user" },
  { text = "CharmSession", kind = "user" },
  { text = "CharmGlow", kind = "user" },
}

local cmd = {
  active = false,
  dismissed = false,
  firstc = "",
  prompt = "",
  text = "",
  pos = 0,
  ghost = "",
  matches = {},
  selected = 0,
  preview_text = nil, -- non-nil while stepping through modal without mutating Neovim's real cmdline!
}

local popup = {
  buf = nil,
  win = nil,
}

local ERROR_KINDS = {
  emsg = true,
  echoerr = true,
  lua_error = true,
  rpc_error = true,
  shell_err = true,
}

local WARN_KINDS = {
  wmsg = true,
}

local OKAY_KINDS = {
  bufwrite = true,
}

local IGNORE_KINDS = {
  return_prompt = true,
  search_count = true,
  empty = true,
}

local function close_popup()
  if popup.win and vim.api.nvim_win_is_valid(popup.win) then
    pcall(vim.api.nvim_win_close, popup.win, true)
  end
  popup.win = nil
  popup.buf = nil
end

local function mode_badge()
  if cmd.firstc == ":" then
    return "COMMAND", "CharmModeCommand"
  elseif cmd.firstc == "/" then
    return "SEARCH /", "CharmModeVisual"
  elseif cmd.firstc == "?" then
    return "SEARCH ?", "CharmModeVisual"
  elseif cmd.prompt ~= "" then
    return "PROMPT", "CharmModeCommand"
  end
  return "CMD", "CharmModeCommand"
end

local function ensure_command_cache()
  if all_cmds_cache then
    return
  end
  all_cmds_cache = {}
  user_cmds_set = {}
  local ok_u, ucmds = pcall(vim.api.nvim_get_commands, {})
  if ok_u and type(ucmds) == "table" then
    for name in pairs(ucmds) do
      user_cmds_set[name] = true
    end
  end
  local ok, list = pcall(vim.fn.getcompletion, "", "command")
  if ok and type(list) == "table" then
    for _, name in ipairs(list) do
      if type(name) == "string" and name ~= "" then
        all_cmds_cache[#all_cmds_cache + 1] = name
      end
    end
  end
end

local function empty_suggestions()
  local out = {}
  local seen = {}
  -- Recent command history first (LazyVim / Noice UX)
  for i = 1, 10 do
    local ok, h = pcall(vim.fn.histget, ":", -i)
    if ok and type(h) == "string" then
      local trimmed = vim.trim(h)
      if trimmed ~= "" and not seen[trimmed] then
        seen[trimmed] = true
        out[#out + 1] = { text = trimmed, kind = "hist", pos = {} }
      end
    end
  end
  for _, c in ipairs(COMMON_COMMANDS) do
    if not seen[c.text] then
      seen[c.text] = true
      out[#out + 1] = { text = c.text, kind = c.kind, pos = {} }
    end
  end
  return out
end

local function compute_completions(text)
  if cmd.firstc ~= ":" then
    return {}, "", 0
  end
  local raw = tostring(text or "")
  local trimmed = vim.trim(raw)
  if trimmed == "" then
    return empty_suggestions(), "", 0
  end

  local has_space = raw:find("%s") ~= nil
  local matches = {}

  if not has_space then
    ensure_command_cache()
    local q = trimmed
    local q_low = q:lower()
    local scored = {}

    for _, name in ipairs(all_cmds_cache or {}) do
      local n_low = name:lower()
      local sc, pos
      if n_low == q_low then
        sc = 10000
        pos = {}
        for i = 1, #q do
          pos[i] = i
        end
      elseif n_low:sub(1, #q_low) == q_low then
        sc = 5000 - (#name - #q)
        pos = {}
        for i = 1, #q do
          pos[i] = i
        end
      else
        sc, pos = util.score(q, name)
      end
      if sc then
        scored[#scored + 1] = {
          text = name,
          kind = user_cmds_set[name] and "user" or "cmd",
          score = sc,
          pos = pos,
        }
      end
    end

    table.sort(scored, function(a, b)
      if a.score == b.score then
        return a.text < b.text
      end
      return a.score > b.score
    end)

    for i = 1, math.min(#scored, 30) do
      matches[i] = scored[i]
    end
  else
    local ok, list = pcall(vim.fn.getcompletion, raw, "cmdline")
    if ok and type(list) == "table" then
      local seen = {}
      local token = raw:match("([^%s]+)$") or ""
      for _, item in ipairs(list) do
        if type(item) == "string" and item ~= "" and not seen[item] then
          seen[item] = true
          local pos = {}
          if token ~= "" then
            local _, p = util.score(token, item)
            pos = p or {}
          end
          matches[#matches + 1] = { text = item, kind = "arg", pos = pos }
          if #matches >= 30 then
            break
          end
        end
      end
    end
  end

  local token = raw:match("([^%s]+)$") or ""
  local ghost = ""
  if token ~= "" and #matches > 0 then
    local lower_tok = token:lower()
    for _, m in ipairs(matches) do
      if m.text:lower() == lower_tok then
        ghost = ""
        break
      elseif m.text:lower():sub(1, #lower_tok) == lower_tok then
        ghost = m.text:sub(#token + 1)
        break
      end
    end
  end

  return matches, ghost, 0
end

local function update_popup()
  if not cmd.active or cmd.dismissed or cmd.firstc ~= ":" or #cmd.matches == 0 or not util.has_ui() then
    close_popup()
    return
  end

  float.ensure_match_hl()

  local badge = mode_badge()
  local badge_w = util.display_width(badge) + 2
  local total = #cmd.matches
  local visible = math.min(total, 8)

  local start_idx = 1
  if cmd.selected > visible then
    start_idx = cmd.selected - visible + 1
  end

  local max_w = 28
  for i = start_idx, start_idx + visible - 1 do
    local m = cmd.matches[i]
    if m then
      max_w = math.max(max_w, util.display_width(m.text) + 12)
    end
  end
  local width = math.min(math.max(40, max_w), math.max(28, vim.o.columns - badge_w - 4))
  local height = visible + 4 -- title + blank + rows + blank + footer
  local row = math.max(0, vim.o.lines - (height + 2) - 1)
  local col = math.min(badge_w, math.max(0, vim.o.columns - width - 2))

  if not popup.buf or not vim.api.nvim_buf_is_valid(popup.buf) then
    popup.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[popup.buf].buftype = "nofile"
    vim.bo[popup.buf].bufhidden = "wipe"
    vim.bo[popup.buf].swapfile = false
    vim.bo[popup.buf].filetype = "charm_float"
  end

  local lines = { "", "" }
  local show_scroll = total > visible
  local thumb_s, thumb_e = float.scrollbar_thumb(total, visible, start_idx)
  local inner_w = width - (show_scroll and 1 or 0)

  for i = 1, visible do
    local idx = start_idx + i - 1
    local m = cmd.matches[idx]
    local tag = m.kind or ""
    local left_budget = math.max(8, inner_w - #tag - 4)
    local shown = util.truncate(m.text, left_budget)
    local gap = math.max(1, inner_w - util.display_width(shown) - #tag - 2)
    local row_text = " " .. shown .. string.rep(" ", gap) .. tag .. " "
    if show_scroll then
      local in_thumb = thumb_s and i >= thumb_s and i <= thumb_e
      row_text = row_text .. (in_thumb and "┃" or "│")
    end
    lines[#lines + 1] = row_text
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = ""

  vim.bo[popup.buf].modifiable = true
  vim.api.nvim_buf_set_lines(popup.buf, 0, -1, false, lines)
  vim.bo[popup.buf].modifiable = false

  local win_cfg = {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = #lines,
    style = "minimal",
    border = "rounded",
    focusable = false,
    zindex = 85,
    noautocmd = true,
  }

  if popup.win and vim.api.nvim_win_is_valid(popup.win) then
    pcall(vim.api.nvim_win_set_config, popup.win, win_cfg)
  else
    local ok, win = pcall(vim.api.nvim_open_win, popup.buf, false, win_cfg)
    if not ok then
      return
    end
    popup.win = win
    vim.wo[win].winhighlight = float.winhl()
    vim.wo[win].wrap = false
    vim.wo[win].cursorline = false
  end

  vim.api.nvim_buf_clear_namespace(popup.buf, pop_ns, 0, -1)

  local info = cmd.selected > 0 and string.format("%d/%d", cmd.selected, total) or tostring(total)
  float.render_line_chunks(popup.buf, pop_ns, 0, float.title("Commands", width, info))

  for i = 1, visible do
    local idx = start_idx + i - 1
    local m = cmd.matches[idx]
    local l0 = 2 + i - 1
    local is_sel = idx == cmd.selected
    local row_hl = is_sel and "CharmSelect" or "CharmFile"
    local tag_hl = is_sel and "CharmSelectMuted" or "CharmFaint"
    local match_hl = is_sel and "CharmPickerMatchSel" or "CharmPickerMatch"

    vim.api.nvim_buf_set_extmark(popup.buf, pop_ns, l0, 0, {
      line_hl_group = row_hl,
      hl_eol = true,
      priority = 40,
    })

    for _, p in ipairs(m.pos or {}) do
      if p >= 1 and p <= #m.text then
        pcall(vim.api.nvim_buf_set_extmark, popup.buf, pop_ns, l0, p, {
          end_col = p + 1,
          hl_group = match_hl,
          priority = 60,
        })
      end
    end

    local line_str = lines[l0 + 1] or ""
    local tag = m.kind or ""
    if tag ~= "" then
      local scroll_bytes = show_scroll and (#"┃") or 0
      local tag_end = #line_str - scroll_bytes - 1
      local tag_start = tag_end - #tag
      if tag_start > 1 and tag_end <= #line_str then
        pcall(vim.api.nvim_buf_set_extmark, popup.buf, pop_ns, l0, tag_start, {
          end_col = tag_end,
          hl_group = tag_hl,
          priority = 55,
        })
      end
    end

    if show_scroll then
      local in_thumb = thumb_s and i >= thumb_s and i <= thumb_e
      local s_hl = in_thumb and "CharmScrollThumb" or "CharmScrollTrack"
      local s_bytes = in_thumb and #"┃" or #"│"
      pcall(vim.api.nvim_buf_set_extmark, popup.buf, pop_ns, l0, #line_str - s_bytes, {
        end_col = #line_str,
        hl_group = s_hl,
        priority = 65,
      })
    end
  end

  float.render_line_chunks(popup.buf, pop_ns, #lines - 1, float.hints({
    { "tab", "next" },
    { "s-tab", "prev" },
    { "c-y", "accept" },
    { "enter", "run" },
  }, width))
end

local function build_replacement(chosen_text)
  if cmd.text:find("%s") then
    local prefix = cmd.text:match("^(.*%s)[^%s]*$") or ""
    return prefix .. chosen_text
  end
  return chosen_text
end

function M.step(delta)
  if not cmd.active or #cmd.matches == 0 then
    return ""
  end
  cmd.dismissed = false
  if cmd.selected == 0 then
    cmd.selected = delta > 0 and 1 or #cmd.matches
  else
    cmd.selected = ((cmd.selected - 1 + delta) % #cmd.matches) + 1
  end
  local chosen = cmd.matches[cmd.selected]
  if not chosen then
    return ""
  end
  -- Visually preview in the command bar WITHOUT mutating Neovim's real cmdline buffer,
  -- so typing any letter stays 100% reactive on what the user actually typed!
  cmd.preview_text = build_replacement(chosen.text)
  cmd.ghost = ""
  vim.schedule(function()
    update_popup()
    pcall(vim.cmd, "redraw")
  end)
  return ""
end

function M.accept(suffix)
  if not cmd.active or #cmd.matches == 0 then
    return ""
  end
  local idx = cmd.selected > 0 and cmd.selected or 1
  local chosen = cmd.matches[idx]
  if not chosen then
    return ""
  end
  local replacement = build_replacement(chosen.text) .. (suffix or "")
  cmd.preview_text = nil
  cmd.selected = 0
  cmd.ghost = ""
  return vim.api.nvim_replace_termcodes("<C-u>", true, false, true) .. replacement
end

function M.is_active()
  return cmd.active == true
end

function M.render_statusline(cols)
  if not cmd.active then
    return nil
  end
  cols = cols or vim.o.columns
  local label, badge_hl = mode_badge()
  local mode_stl = "%#" .. badge_hl .. "# " .. label .. " "
  local mode_w = util.display_width(label) + 2

  local budget = math.max(1, cols - mode_w)
  local prefix_text = cmd.firstc ~= "" and (" " .. cmd.firstc) or (" " .. cmd.prompt)
  local prefix_hl = cmd.firstc == ":" and "CharmPrompt" or "CharmSecondary"

  local text = cmd.preview_text or cmd.text or ""
  local pos = cmd.preview_text and #text or math.max(0, math.min(cmd.pos or #text, #text))
  local before = text:sub(1, pos)
  local cur_ch = text:sub(pos + 1, pos + 1)
  local after = cur_ch ~= "" and text:sub(pos + 2) or ""
  if cur_ch == "" then
    cur_ch = " "
  end

  local ghost = cmd.ghost or ""
  local used = util.display_width(prefix_text)
    + util.display_width(before)
    + util.display_width(cur_ch)
    + util.display_width(after)

  if used > budget - 2 then
    local keep = math.max(4, budget - util.display_width(prefix_text) - 4)
    local chars = util.chars(before)
    local slice = {}
    local w = 0
    for i = #chars, 1, -1 do
      local cw = util.display_width(chars[i])
      if w + cw > keep then
        break
      end
      table.insert(slice, 1, chars[i])
      w = w + cw
    end
    before = "…" .. table.concat(slice)
    after = ""
    ghost = ""
    used = util.display_width(prefix_text) + util.display_width(before) + util.display_width(cur_ch)
  end

  local ghost_room = math.max(0, budget - used - 1)
  if #ghost > 0 and ghost_room > 0 then
    ghost = util.truncate(ghost, ghost_room)
    used = used + util.display_width(ghost)
  else
    ghost = ""
  end

  local pad = math.max(0, budget - used)
  local parts = {
    mode_stl,
    "%#" .. prefix_hl .. "#" .. util.stl(prefix_text),
    "%#CharmBarValue#" .. util.stl(before),
    "%#CharmCursor#" .. util.stl(cur_ch),
    "%#CharmBarValue#" .. util.stl(after),
  }
  if ghost ~= "" then
    parts[#parts + 1] = "%#CharmFaint#" .. util.stl(ghost)
  end
  if pad > 0 then
    parts[#parts + 1] = "%#CharmBarValue#" .. string.rep(" ", pad)
  end
  return table.concat(parts)
end

local function flatten_chunks(content)
  local out = {}
  for _, chunk in ipairs(content or {}) do
    if type(chunk) == "table" and type(chunk[2]) == "string" then
      out[#out + 1] = chunk[2]
    elseif type(chunk) == "string" then
      out[#out + 1] = chunk
    end
  end
  return table.concat(out)
end

local function handle_msg_show(kind, content)
  if IGNORE_KINDS[kind] then
    return
  end
  local text = flatten_chunks(content)
  local trimmed = vim.trim(text)
  if trimmed == "" then
    return
  end

  local lines = vim.split(trimmed, "\n", { plain = true })
  if #lines > 4 and not ERROR_KINDS[kind] then
    vim.schedule(function()
      require("charm.ui.modal").viewer({
        title = kind ~= "" and kind or "Output",
        lines = lines,
        filetype = "text",
      })
    end)
    return
  end

  local level = "info"
  if ERROR_KINDS[kind] then
    level = "fail"
  elseif WARN_KINDS[kind] then
    level = "warn"
  elseif OKAY_KINDS[kind] then
    level = "okay"
  end

  vim.schedule(function()
    require("charm.ui.notify").push(trimmed, level)
  end)
end

local function on_ui_event(event, ...)
  if event == "cmdline_show" then
    local content, pos, firstc, prompt = ...
    local text = flatten_chunks(content)
    local text_changed = (not cmd.active) or (text ~= cmd.text) or ((firstc or "") ~= cmd.firstc)
    cmd.active = true
    if text_changed then
      cmd.dismissed = false
      cmd.preview_text = nil
    end
    cmd.firstc = firstc or ""
    cmd.prompt = prompt or ""
    cmd.text = text
    cmd.pos = pos or #text
    vim.schedule(function()
      if not cmd.active then
        return
      end
      if text_changed then
        cmd.matches, cmd.ghost, cmd.selected = compute_completions(cmd.text)
      end
      update_popup()
      pcall(vim.cmd, "redraw")
    end)
  elseif event == "cmdline_pos" then
    local pos = ...
    cmd.pos = pos or cmd.pos
    vim.schedule(function()
      if cmd.active then
        pcall(vim.cmd, "redraw")
      end
    end)
  elseif event == "cmdline_hide" then
    cmd.active = false
    cmd.dismissed = false
    cmd.preview_text = nil
    cmd.text = ""
    cmd.ghost = ""
    cmd.matches = {}
    cmd.selected = 0
    all_cmds_cache = nil
    vim.schedule(function()
      close_popup()
      pcall(vim.cmd, "redraw")
    end)
  elseif event == "msg_show" then
    local kind, content = ...
    handle_msg_show(kind or "", content)
  elseif event == "msg_history_show" then
    local entries = ...
    local lines = {}
    for _, entry in ipairs(entries or {}) do
      local txt = flatten_chunks(entry[2])
      for _, l in ipairs(vim.split(txt, "\n", { plain = true })) do
        lines[#lines + 1] = l
      end
    end
    if #lines > 0 then
      vim.schedule(function()
        require("charm.ui.modal").viewer({
          title = "Messages",
          lines = lines,
          filetype = "text",
        })
      end)
    end
  end
end

function M.attach()
  if attached or not util.has_ui() or type(vim.ui_attach) ~= "function" then
    return
  end
  local ok = pcall(vim.ui_attach, ui_ns, {
    ext_messages = true,
    ext_cmdline = true,
  }, on_ui_event)
  if ok then
    attached = true
    vim.opt.wildoptions = ""
  end
end

function M.detach()
  if not attached then
    return
  end
  pcall(vim.ui_detach, ui_ns)
  attached = false
  close_popup()
end

function M.setup()
  if util.has_ui() then
    M.attach()
  end

  vim.keymap.set("c", "<Tab>", function()
    if cmd.active and cmd.firstc == ":" and #cmd.matches > 0 then
      return M.step(1)
    end
    return "<Tab>"
  end, { expr = true, silent = true })

  vim.keymap.set("c", "<S-Tab>", function()
    if cmd.active and cmd.firstc == ":" and #cmd.matches > 0 then
      return M.step(-1)
    end
    return "<S-Tab>"
  end, { expr = true, silent = true })

  vim.keymap.set("c", "<C-n>", function()
    if cmd.active and cmd.firstc == ":" and #cmd.matches > 0 then
      return M.step(1)
    end
    return "<C-n>"
  end, { expr = true, silent = true })

  vim.keymap.set("c", "<C-p>", function()
    if cmd.active and cmd.firstc == ":" and #cmd.matches > 0 then
      return M.step(-1)
    end
    return "<C-p>"
  end, { expr = true, silent = true })

  vim.keymap.set("c", "<C-y>", function()
    if cmd.active and cmd.firstc == ":" and #cmd.matches > 0 then
      return M.accept("")
    end
    return "<C-y>"
  end, { expr = true, silent = true })

  vim.keymap.set("c", "<Space>", function()
    if cmd.active and cmd.firstc == ":" and cmd.preview_text then
      return M.accept(" ")
    end
    return " "
  end, { expr = true, silent = true })

  vim.keymap.set("c", "<CR>", function()
    if cmd.active and cmd.firstc == ":" and cmd.preview_text then
      local run_text = cmd.preview_text
      cmd.preview_text = nil
      cmd.selected = 0
      return vim.api.nvim_replace_termcodes("<C-u>", true, false, true)
        .. run_text
        .. vim.api.nvim_replace_termcodes("<CR>", true, false, true)
    end
    return "<CR>"
  end, { expr = true, silent = true })

  vim.keymap.set("c", "<C-e>", function()
    if cmd.active and (cmd.preview_text or (popup.win and vim.api.nvim_win_is_valid(popup.win))) then
      cmd.preview_text = nil
      cmd.selected = 0
      cmd.dismissed = true
      close_popup()
      pcall(vim.cmd, "redraw")
      return ""
    end
    return "<C-e>"
  end, { expr = true, silent = true })

  local group = vim.api.nvim_create_augroup("charm_cmdline", { clear = true })
  vim.api.nvim_create_autocmd("UIEnter", {
    group = group,
    callback = M.attach,
  })
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      if cmd.active then
        update_popup()
        pcall(vim.cmd, "redraw")
      end
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = M.detach,
  })
end

return M
