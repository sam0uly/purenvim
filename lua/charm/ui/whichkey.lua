local util = require("charm.core.util")
local float = require("charm.ui.float")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_whichkey")
local wk_buf = nil
local wk_win = nil
local groups_map = {}
local registry_list = {}
local action_by_key = {}
local menu_fn = nil

local GROUP_ORDER = { "f", "s", "b", "w", "c", "d", "g", "t", "T", "a", "m", "u", "q" }

local ROOT_DIRECT_KEYS = {
  { key = "<space>", desc = "command palette" },
  { key = "/", desc = "live grep" },
  { key = "e", desc = "file tree" },
  { key = "E", desc = "reveal in tree" },
  { key = "G", desc = "git" },
  { key = "k", desc = "crush" },
  { key = "M", desc = "glow reader" },
  { key = "-", desc = "horizontal split" },
  { key = "|", desc = "vertical split" },
  { key = "?", desc = "help drawer" },
}

local PREFIX_ORDER = { "z", "g", "[", "]", "<C-w>" }

local PREFIX_MENUS = {
  z = {
    title = "Fold & View (z)",
    raw = "z",
    entries = {
      { key = "a", desc = "toggle fold" },
      { key = "o", desc = "open fold" },
      { key = "c", desc = "close fold" },
      { key = "O", desc = "open fold recursively" },
      { key = "C", desc = "close fold recursively" },
      { key = "R", desc = "open all folds" },
      { key = "M", desc = "close all folds" },
      { key = "z", desc = "center cursor line" },
      { key = "t", desc = "cursor to top" },
      { key = "b", desc = "cursor to bottom" },
      { key = "h", desc = "scroll left" },
      { key = "l", desc = "scroll right" },
      { key = "=", desc = "spelling suggestions" },
      { key = "g", desc = "add word to spellfile" },
    },
  },
  g = {
    title = "Goto & Actions (g)",
    raw = "g",
    entries = {
      { key = "d", desc = "go to definition" },
      { key = "D", desc = "go to declaration" },
      { key = "t", desc = "type definition" },
      { key = "i", desc = "implementation" },
      { key = "r", desc = "references" },
      { key = "K", desc = "signature help" },
      { key = "g", desc = "top of file" },
      { key = "e", desc = "end of prev word" },
      { key = "c", desc = "comment (gcc line)" },
      { key = "x", desc = "open link under cursor" },
      { key = "f", desc = "goto file under cursor" },
      { key = "?", desc = "toggle help drawer" },
      { key = "v", desc = "reselect last visual" },
    },
  },
  ["["] = {
    title = "Previous ([)",
    raw = "[",
    entries = {
      { key = "b", desc = "prev buffer" },
      { key = "d", desc = "prev diagnostic" },
      { key = "c", desc = "prev git hunk" },
      { key = "t", desc = "prev terminal" },
      { key = "q", desc = "prev quickfix" },
      { key = "l", desc = "prev loclist" },
      { key = "[", desc = "prev section" },
    },
  },
  ["]"] = {
    title = "Next (])",
    raw = "]",
    entries = {
      { key = "b", desc = "next buffer" },
      { key = "d", desc = "next diagnostic" },
      { key = "c", desc = "next git hunk" },
      { key = "t", desc = "next terminal" },
      { key = "q", desc = "next quickfix" },
      { key = "l", desc = "next loclist" },
      { key = "]", desc = "next section" },
    },
  },
  ["<C-w>"] = {
    title = "Windows (c-w)",
    raw = vim.api.nvim_replace_termcodes("<C-w>", true, false, true),
    entries = {
      { key = "h", desc = "window left" },
      { key = "j", desc = "window down" },
      { key = "k", desc = "window up" },
      { key = "l", desc = "window right" },
      { key = "H", desc = "move left" },
      { key = "J", desc = "move down" },
      { key = "K", desc = "move up" },
      { key = "L", desc = "move right" },
      { key = "s", desc = "split horizontal" },
      { key = "v", desc = "split vertical" },
      { key = "q", desc = "close window" },
      { key = "o", desc = "close other windows" },
      { key = "=", desc = "equalize splits" },
      { key = "r", desc = "rotate windows" },
      { key = "T", desc = "break to tab" },
      { key = "w", desc = "next window" },
      { key = "p", desc = "previous window" },
    },
  },
}

local function format_badge(val)
  if type(val) == "boolean" then
    return val and "[ON]" or "[OFF]", val and "CharmSuccess" or "CharmFaint"
  end
  if type(val) == "string" and val ~= "" then
    return "[" .. val .. "]", "CharmAccent"
  end
  return nil, nil
end

local function collect_entries(prefix)
  local entries = {}
  if prefix == "" then
    local seen_group = {}
    for _, k in ipairs(GROUP_ORDER) do
      if groups_map[k] then
        seen_group[k] = true
        entries[#entries + 1] = {
          key = k,
          desc = groups_map[k],
          is_group = true,
        }
      end
    end
    for k, label in pairs(groups_map) do
      if not seen_group[k] then
        entries[#entries + 1] = {
          key = k,
          desc = label,
          is_group = true,
        }
      end
    end
    for _, item in ipairs(ROOT_DIRECT_KEYS) do
      entries[#entries + 1] = {
        key = item.key,
        desc = item.desc,
        is_group = false,
      }
    end
    return entries
  end

  for _, action in ipairs(registry_list) do
    local mode = action.mode or "n"
    if mode == "n" then
      local keys = { action.key }
      if action.alias then
        for _, al in ipairs(action.alias) do
          keys[#keys + 1] = al
        end
      end
      for _, full_key in ipairs(keys) do
        if full_key:sub(1, #prefix) == prefix and #full_key > #prefix then
          local rest = full_key:sub(#prefix + 1)
          local badge, badge_hl
          if type(action.state) == "function" then
            local ok, val = pcall(action.state)
            if ok then
              badge, badge_hl = format_badge(val)
            end
          end
          entries[#entries + 1] = {
            key = rest,
            desc = action.desc or "",
            badge = badge,
            badge_hl = badge_hl,
            is_group = false,
          }
        end
      end
    end
  end
  return entries
end

local function add_hl(hls, row, c0, c1, group)
  if c1 > c0 then
    hls[#hls + 1] = { row, c0, c1, group }
  end
end

local function render_modal(title, entries, opts)
  opts = opts or {}
  local is_root = opts.is_root ~= false
  local key_col_w = opts.key_col_w or (is_root and 7 or 3)

  if #entries == 0 then
    entries = { { key = "-", desc = "no bindings", is_group = false } }
  end

  local max_cols = math.min(98, math.max(38, vim.o.columns - 6))
  local num_cols
  if max_cols >= 78 and #entries >= 9 then
    num_cols = 3
  elseif max_cols >= 50 and #entries >= 4 then
    num_cols = 2
  else
    num_cols = 1
  end

  local gap = 3
  local pad_x = 1
  local inner_w = max_cols
  local col_w = math.max(22, math.floor((inner_w - pad_x * 2 - gap * (num_cols - 1)) / num_cols))
  inner_w = pad_x * 2 + col_w * num_cols + gap * (num_cols - 1)

  local rows_count = math.max(1, math.ceil(#entries / num_cols))

  local lines = {}
  local hls = {}

  -- Real line 0: Crush Title ╱╱╱
  do
    local head = " " .. title .. " "
    local head_w = util.display_width(head)
    local slash_n = math.max(3, inner_w - head_w - 1)
    local parts = { head }
    add_hl(hls, 0, 1, 1 + #title, "CharmPrimary")

    local byte_pos = #head
    local slash_bytes = #"╱"
    for i = 0, slash_n - 1 do
      parts[#parts + 1] = "╱"
      local s_idx = math.floor(i * 11 / math.max(slash_n - 1, 1))
      add_hl(hls, 0, byte_pos, byte_pos + slash_bytes, "CharmSlash" .. s_idx)
      byte_pos = byte_pos + slash_bytes
    end
    lines[#lines + 1] = table.concat(parts)
  end

  lines[#lines + 1] = ""

  for r = 1, rows_count do
    local row_idx = #lines
    local parts = { string.rep(" ", pad_x) }
    local byte_pos = pad_x

    for c = 1, num_cols do
      if c > 1 then
        parts[#parts + 1] = string.rep(" ", gap)
        byte_pos = byte_pos + gap
      end

      local idx = (c - 1) * rows_count + r
      local entry = entries[idx]
      if entry then
        local k_str = util.pad(entry.key, key_col_w)
        local k_hl = entry.is_group and "CharmPrimary" or "CharmSecondary"
        parts[#parts + 1] = k_str
        add_hl(hls, row_idx, byte_pos, byte_pos + #k_str, k_hl)
        byte_pos = byte_pos + #k_str

        parts[#parts + 1] = "  "
        byte_pos = byte_pos + 2

        local rest_w = math.max(6, col_w - key_col_w - 2)
        if entry.badge then
          local b_w = util.display_width(entry.badge)
          local d_str = util.truncate(entry.desc, math.max(4, rest_w - b_w - 1))
          local mid_pad = math.max(1, rest_w - util.display_width(d_str) - b_w)
          local d_hl = entry.is_group and "CharmSecondary" or "CharmDim"
          parts[#parts + 1] = d_str
          add_hl(hls, row_idx, byte_pos, byte_pos + #d_str, d_hl)
          byte_pos = byte_pos + #d_str
          parts[#parts + 1] = string.rep(" ", mid_pad)
          byte_pos = byte_pos + mid_pad
          parts[#parts + 1] = entry.badge
          add_hl(hls, row_idx, byte_pos, byte_pos + #entry.badge, entry.badge_hl or "CharmAccent")
          byte_pos = byte_pos + #entry.badge
        else
          local d_str = util.pad(entry.desc, rest_w)
          local d_hl = entry.is_group and "CharmSecondary" or "CharmDim"
          parts[#parts + 1] = d_str
          add_hl(hls, row_idx, byte_pos, byte_pos + #d_str, d_hl)
          byte_pos = byte_pos + #d_str
        end
      else
        parts[#parts + 1] = string.rep(" ", col_w)
        byte_pos = byte_pos + col_w
      end
    end

    lines[#lines + 1] = table.concat(parts)
  end

  lines[#lines + 1] = ""

  -- Bottom hint line
  do
    local row_idx = #lines
    local segs = is_root and {
      { " ", nil },
      { "esc", "CharmHintKey" },
      { " close", "CharmHintDesc" },
      { " • ", "CharmSep" },
      { "type key", "CharmHintKey" },
      { " to run", "CharmHintDesc" },
    } or {
      { " ", nil },
      { "bs", "CharmHintKey" },
      { " back", "CharmHintDesc" },
      { " • ", "CharmSep" },
      { "esc", "CharmHintKey" },
      { " close", "CharmHintDesc" },
    }
    local parts = {}
    local byte_pos = 0
    for _, seg in ipairs(segs) do
      parts[#parts + 1] = seg[1]
      if seg[2] then
        add_hl(hls, row_idx, byte_pos, byte_pos + #seg[1], seg[2])
      end
      byte_pos = byte_pos + #seg[1]
    end
    lines[#lines + 1] = table.concat(parts)
  end

  return lines, hls, inner_w, #lines
end

local function render_content(prefix)
  local is_root = prefix == ""
  local title = is_root and "Leader" or (groups_map[prefix] or ("+" .. prefix))
  local entries = collect_entries(prefix)
  return render_modal(title, entries, { is_root = is_root })
end

function M.close()
  if wk_win and vim.api.nvim_win_is_valid(wk_win) then
    pcall(vim.api.nvim_win_close, wk_win, true)
  end
  wk_win = nil
  if wk_buf and vim.api.nvim_buf_is_valid(wk_buf) then
    pcall(vim.api.nvim_buf_delete, wk_buf, { force = true })
  end
  wk_buf = nil
end

local function open_float(lines, hls, width, height)
  local max_h = math.max(4, vim.o.lines - 5)
  height = math.min(height, max_h)

  local col = math.max(0, math.floor((vim.o.columns - (width + 2)) / 2))
  local row = math.max(1, vim.o.lines - (height + 2) - 2)

  if not wk_buf or not vim.api.nvim_buf_is_valid(wk_buf) then
    wk_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[wk_buf].buftype = "nofile"
    vim.bo[wk_buf].bufhidden = "wipe"
    vim.bo[wk_buf].swapfile = false
    vim.bo[wk_buf].filetype = "charm_float"
  end

  vim.bo[wk_buf].modifiable = true
  vim.api.nvim_buf_set_lines(wk_buf, 0, -1, false, lines)
  vim.bo[wk_buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(wk_buf, ns, 0, -1)
  for _, h in ipairs(hls) do
    pcall(vim.api.nvim_buf_set_extmark, wk_buf, ns, h[1], h[2], {
      end_col = h[3],
      hl_group = h[4],
    })
  end

  local cfg = {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    zindex = 75,
    focusable = false,
    noautocmd = true,
  }

  if wk_win and vim.api.nvim_win_is_valid(wk_win) then
    pcall(vim.api.nvim_win_set_config, wk_win, cfg)
  else
    local ok, win = pcall(vim.api.nvim_open_win, wk_buf, false, cfg)
    if not ok then
      M.close()
      return
    end
    wk_win = win
    vim.wo[win].winhighlight = float.winhl()
    vim.wo[win].wrap = false
    vim.wo[win].cursorline = false
    vim.wo[win].sidescrolloff = 0
  end

  pcall(vim.cmd.redraw)
end

function M.show(prefix)
  if not util.has_ui() then
    return
  end
  prefix = prefix or ""
  local lines, hls, width, height = render_content(prefix)
  open_float(lines, hls, width, height)
end

function M.show_prefix(prefix_key)
  if not util.has_ui() then
    return
  end
  local spec = PREFIX_MENUS[prefix_key]
  if not spec then
    return
  end
  local lines, hls, width, height = render_modal(spec.title, spec.entries, {
    is_root = true,
    key_col_w = 3,
  })
  open_float(lines, hls, width, height)
end

local function has_children(prefix)
  for key in pairs(action_by_key) do
    if key:sub(1, #prefix) == prefix and #key > #prefix then
      return true
    end
  end
  return false
end

local function read_next_key(shown)
  if not shown then
    -- Fast-chord grace window: if user types next key within 180ms, don't flash popup
    local ready = vim.wait(180, function()
      return vim.fn.getchar(1) ~= 0
    end, 8)
    if not ready then
      return nil, true -- timed out -> show popup
    end
  end
  local ok, ch = pcall(vim.fn.getcharstr)
  if not ok or not ch or ch == "" then
    return nil, false
  end
  return ch, false
end

function M.trigger(initial_prefix)
  local prefix = initial_prefix or ""
  local shown = false

  while true do
    local ch, timed_out = read_next_key(shown)
    if timed_out then
      M.show(prefix)
      shown = true
    else
      if not ch or ch == "\27" or ch == "\3" then
        M.close()
        return
      end

      -- Backspace goes up a level
      if ch == "\8" or ch == "\127" or ch == vim.api.nvim_replace_termcodes("<BS>", true, false, true) then
        if #prefix > 0 then
          prefix = prefix:sub(1, #prefix - 1)
          if shown then
            M.show(prefix)
          end
        else
          M.close()
          return
        end
      elseif prefix == "" and ch == " " then
        M.close()
        if type(menu_fn) == "function" then
          menu_fn()
        end
        return
      else
        local candidate = prefix .. ch
        if action_by_key[candidate] then
          M.close()
          action_by_key[candidate]()
          return
        elseif groups_map[candidate] or has_children(candidate) then
          prefix = candidate
          if shown then
            M.show(prefix)
          end
        else
          M.close()
          require("charm.ui.notify").warn("no keybind for <leader>" .. candidate)
          return
        end
      end
    end
  end
end

local function invoke_mapping(lhs, count_str, suffix)
  local map = vim.fn.maparg(lhs, "n", false, true)
  if not map or next(map) == nil then
    return false
  end

  if type(map.callback) == "function" then
    if map.expr == 1 then
      local ok, res = pcall(map.callback)
      if ok and type(res) == "string" and res ~= "" then
        if map.replace_keycodes == 1 then
          res = vim.api.nvim_replace_termcodes(res, true, false, true)
        end
        vim.api.nvim_feedkeys(count_str .. res .. (suffix or ""), "n", false)
      end
    else
      map.callback()
      if suffix and suffix ~= "" then
        vim.api.nvim_feedkeys(suffix, "n", false)
      end
    end
    return true
  end

  if type(map.rhs) == "string" and map.rhs ~= "" then
    local rhs = map.rhs
    if map.expr == 1 then
      local ok, res = pcall(vim.fn.eval, rhs)
      if ok and type(res) == "string" then
        rhs = res
      end
    end
    local keys = vim.api.nvim_replace_termcodes(rhs, true, false, true)
    vim.api.nvim_feedkeys(count_str .. keys .. (suffix or ""), "n", false)
    return true
  end

  return false
end

function M.trigger_prefix(prefix_key)
  local spec = PREFIX_MENUS[prefix_key]
  if not spec then
    return
  end

  -- Capture count before getcharstr() so 5gg, 2]d, 3<C-w>w work identically to native Vim
  local count = vim.v.count
  local count_str = count > 0 and tostring(count) or ""

  -- Never open the global prefix modal inside floats or special buffers
  local ok_l, layout = pcall(require, "charm.core.layout")
  if vim.bo.buftype ~= "" or (ok_l and type(layout.is_float_win) == "function" and layout.is_float_win(0)) then
    local ok, ch = pcall(vim.fn.getcharstr)
    if not ok or not ch or ch == "" or ch == "\27" or ch == "\3" then
      return
    end
    local lhs = prefix_key .. ch
    if invoke_mapping(lhs, count_str) then
      return
    end
    vim.api.nvim_feedkeys(count_str .. spec.raw .. ch, "n", false)
    return
  end

  local shown = false
  local ch
  while true do
    local next_ch, timed_out = read_next_key(shown)
    if timed_out then
      M.show_prefix(prefix_key)
      shown = true
    else
      ch = next_ch
      break
    end
  end

  M.close()

  if not ch or ch == "\27" or ch == "\3" then
    return
  end

  -- Special case for gc (gcc line comment or gc<motion>) without recursing on g
  if prefix_key == "g" and ch == "c" then
    local ok, ch2 = pcall(vim.fn.getcharstr)
    if not ok or not ch2 or ch2 == "" or ch2 == "\27" or ch2 == "\3" then
      return
    end
    if ch2 == "c" then
      if invoke_mapping("gcc", count_str) then
        return
      end
      vim.api.nvim_feedkeys(count_str .. "gcc", "n", false)
      return
    end
    if invoke_mapping("gc", count_str, ch2) then
      return
    end
    vim.api.nvim_feedkeys(count_str .. "gc" .. ch2, "n", false)
    return
  end

  local lhs = prefix_key .. ch
  if invoke_mapping(lhs, count_str) then
    return
  end

  -- Native noremap execution (zero recursion)
  vim.api.nvim_feedkeys(count_str .. spec.raw .. ch, "n", false)
end

function M.setup(groups, registry, opts)
  groups_map = groups or {}
  registry_list = registry or {}
  menu_fn = opts and opts.menu or nil

  action_by_key = {}
  for _, action in ipairs(registry_list) do
    if (action.mode or "n") == "n" then
      action_by_key[action.key] = action.run
      if action.alias then
        for _, al in ipairs(action.alias) do
          action_by_key[al] = action.run
        end
      end
    end
  end

  -- Map <leader> directly with nowait so pressing Space immediately enters the dispatcher
  -- (0ms delay on fast chords, instant LazyVim Crush panel after 180ms pause, stays open indefinitely!)
  vim.keymap.set("n", "<leader>", function()
    M.trigger("")
  end, { nowait = true, silent = true, desc = "leader menu" })

  -- Map standard Vim multi-key prefixes with nowait so fast chords have 0ms delay and
  -- pausing >180ms opens the Crush modal (buffer-local maps take precedence automatically)
  for _, prefix_key in ipairs(PREFIX_ORDER) do
    local spec = PREFIX_MENUS[prefix_key]
    vim.keymap.set("n", prefix_key, function()
      M.trigger_prefix(prefix_key)
    end, { nowait = true, silent = true, desc = spec.title })
  end
end

return M
