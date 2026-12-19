local util = require("charm.core.util")
local state = require("charm.core.state")
local layout = require("charm.core.layout")

local M = {}

local SPECIAL_FT = {
  charm_dash = true,
  charm_explorer = true,
  charm_picker = true,
  charm_help = true,
  charm_crush = true,
  charm_crush_input = true,
  charm_forge = true,
  charm_glow = true,
  charm_runner = true,
  charm_input = true,
  charm_modal = true,
  charm_float = true,
  charm_lsp_info = true,
  charm_lazygit = true,
}

local MODES = {
  n = { "NORMAL", "CharmModeNormal" },
  i = { "INSERT", "CharmModeInsert" },
  ic = { "INSERT", "CharmModeInsert" },
  ix = { "INSERT", "CharmModeInsert" },
  v = { "VISUAL", "CharmModeVisual" },
  V = { "V-LINE", "CharmModeVisual" },
  ["\22"] = { "V-BLOCK", "CharmModeVisual" },
  c = { "COMMAND", "CharmModeCommand" },
  R = { "REPLACE", "CharmModeReplace" },
  Rv = { "REPLACE", "CharmModeReplace" },
  t = { "TERM", "CharmModeTerm" },
  s = { "SELECT", "CharmModeSelect" },
  S = { "S-LINE", "CharmModeSelect" },
  nt = { "TERM", "CharmModeTerm" },
}

local ws_diag = { err = 0, warn = 0 }

local function refresh_ws_diag()
  local ok_e, errs = pcall(vim.diagnostic.get, nil, { severity = vim.diagnostic.severity.ERROR })
  local ok_w, warns = pcall(vim.diagnostic.get, nil, { severity = vim.diagnostic.severity.WARN })
  ws_diag.err = (ok_e and errs) and #errs or 0
  ws_diag.warn = (ok_w and warns) and #warns or 0
end

local function is_zen()
  return state.get("ui.zen") == true
end

local function is_special_buf(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return true
  end
  local ft = vim.bo[buf].filetype
  local bt = vim.bo[buf].buftype
  if SPECIAL_FT[ft] or ft:match("^charm_") or ft == "qf" or ft == "help" then
    return true
  end
  if bt == "terminal" or bt == "prompt" or bt == "quickfix" or bt == "help" then
    return true
  end
  return false
end

local function mode_info()
  local m = vim.api.nvim_get_mode().mode
  return MODES[m] or MODES[m:sub(1, 1)] or { m:upper(), "CharmModeNormal" }
end

local function chip_text(text)
  local chars = util.chars(text)
  local n = #chars
  local parts = {}
  for i, ch in ipairs(chars) do
    local idx = n == 1 and 8 or math.floor((i - 1) * 23 / (n - 1))
    parts[#parts + 1] = "%#CharmChip" .. idx .. "#" .. util.stl(ch)
  end
  return table.concat(parts)
end

local function slashes(n)
  local parts = {}
  for i = 0, n - 1 do
    local idx = math.floor(i * 11 / math.max(n - 1, 1))
    parts[#parts + 1] = "%#CharmSlash" .. idx .. "#╱"
  end
  return table.concat(parts)
end

local function file_label(buf)
  buf = buf or 0
  local ft = vim.bo[buf].filetype
  if ft == "charm_dash" then
    return "welcome"
  elseif ft == "charm_explorer" then
    return "files"
  elseif ft == "charm_help" then
    return "help"
  elseif ft == "charm_forge" then
    return "git"
  elseif ft == "charm_glow" then
    return "glow"
  elseif ft == "charm_runner" then
    return "runner"
  elseif ft == "charm_crush" or ft == "charm_crush_input" then
    return "crush"
  end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" then
    return "unnamed"
  end
  if vim.bo[buf].buftype == "terminal" then
    return "term"
  end
  return util.relpath(name)
end

local function buf_diag_seg()
  if vim.bo.buftype ~= "" and vim.bo.buftype ~= "acwrite" then
    return "", 0
  end
  local ok, diags = pcall(vim.diagnostic.count, 0)
  if not ok or not diags then
    return "", 0
  end
  local parts = {}
  local width = 0
  local function add(n, hl)
    if n and n > 0 then
      local s = "◆" .. n
      parts[#parts + 1] = "%#" .. hl .. "#" .. s
      width = width + util.display_width(s)
    end
  end
  add(diags[vim.diagnostic.severity.ERROR], "CharmBarDiagErr")
  add(diags[vim.diagnostic.severity.WARN], "CharmBarDiagWarn")
  if #parts == 0 then
    return "", 0
  end
  local gap_w = (#parts - 1)
  return table.concat(parts, "%#CharmBarValue# ") .. "%#CharmBarValue# ", width + gap_w + 1
end

local function search_seg()
  if vim.v.hlsearch == 0 then
    return "", 0
  end
  local ok, sc = pcall(vim.fn.searchcount, { maxcount = 999, timeout = 30 })
  if not ok or not sc or (sc.total or 0) == 0 then
    return "", 0
  end
  local label = string.format(" /%d/%d ", sc.current or 0, sc.total or 0)
  return "%#CharmBarSearch#" .. label .. "%#CharmBarValue# ", util.display_width(label) + 1
end

local function rec_seg()
  local rec = vim.fn.reg_recording()
  if rec == "" then
    return "", 0
  end
  local label = " ● REC " .. rec .. " "
  return "%#CharmBarRec#" .. util.stl(label) .. "%#CharmBarValue# ", util.display_width(label) + 1
end

local function dap_seg()
  local ok, dap = pcall(require, "charm.lang.dap")
  if not ok or type(dap.is_active) ~= "function" or not dap.is_active() then
    return "", 0
  end
  local label = " ● DEBUG "
  return "%#CharmBarRec#" .. util.stl(label) .. "%#CharmBarValue# ", util.display_width(label) + 1
end

local function crush_model_short(raw)
  if type(raw) ~= "string" or raw == "" then
    return ""
  end
  local s = raw:match("([^/:]+)$") or raw
  s = s:gsub("%-20%d%d%d%d%d%d$", "")
  return util.truncate(s, 16)
end

local function crush_seg(avail_w)
  local crush = state.get("crush") or {}
  local is_pending = crush.pending == true
    or crush.pending_permission == true
    or crush.pending_question == true
    or (type(crush.pending) == "number" and crush.pending > 0)
  local is_busy = crush.busy == true or crush.status == "busy"
  local is_ready = crush.status == "ready" or crush.connected == true
  local is_starting = crush.status == "starting"

  local icon, hl, pad_pill
  if is_pending then
    icon, hl, pad_pill = "!", "CharmBarCrushPend", true
  elseif is_busy then
    icon, hl, pad_pill = "⟳", "CharmBarCrushBusy", true
  elseif is_ready then
    icon, hl, pad_pill = "●", "CharmBarCrushReady", false
  elseif is_starting then
    icon, hl, pad_pill = "⋯", "CharmBarCrushReady", false
  else
    return "", 0
  end

  local base = icon .. " crush"
  local model = crush_model_short(crush.model)
  if model ~= "" and (avail_w or 0) >= 44 then
    base = base .. " · " .. model
  end

  if pad_pill then
    local label = " " .. base .. " "
    return "%#" .. hl .. "#" .. util.stl(label) .. "%#CharmBarValue# ", util.display_width(label) + 1
  end
  local label = base .. " "
  return "%#" .. hl .. "#" .. util.stl(label) .. "%#CharmBarValue#", util.display_width(label)
end

local function branch_seg()
  local g = state.get("git") or {}
  local branch = g.branch or ""
  if branch == "" then
    return "", 0
  end
  local b_shown = util.truncate(branch, 20)
  local parts = { "%#CharmBarBranch#  " .. util.stl(b_shown) }
  local w = util.display_width(b_shown) + 4
  if (g.added or 0) > 0 then
    local a = " +" .. g.added
    parts[#parts + 1] = "%#CharmBarBranchAdd#" .. a
    w = w + #a
  end
  if (g.deleted or 0) > 0 then
    local d = " -" .. g.deleted
    parts[#parts + 1] = "%#CharmBarBranchDel#" .. d
    w = w + #d
  end
  parts[#parts + 1] = "%#CharmBarBranch# "
  return table.concat(parts), w
end

local function info_seg()
  local cur_line = vim.fn.line(".")
  local cur_col = vim.fn.col(".")
  local total = math.max(vim.fn.line("$"), 1)
  local pct = cur_line == 1 and "Top" or (cur_line == total and "Bot" or string.format("%d%%", math.floor(cur_line * 100 / total)))
  local plain = string.format(" %s  %d:%d ", pct, cur_line, cur_col)
  return "%#CharmBarInfo#" .. util.stl(plain), util.display_width(plain)
end

local function value_seg(width)
  if width <= 0 then
    return ""
  end

  local n_ok, n_seg = pcall(function()
    return require("charm.ui.notify").render_segment(width)
  end)
  if n_ok and n_seg and n_seg.active then
    return n_seg.stl
  end

  local dbg_stl, dbg_w = dap_seg()
  local r_stl, r_w = rec_seg()
  local s_stl, s_w = search_seg()
  local c_stl, c_w = crush_seg(width)
  local d_stl, d_w = buf_diag_seg()

  -- Priority order to keep on narrow terminals: debug > rec > search > diags > crush
  local extras = {
    { stl = dbg_stl, w = dbg_w, prio = 5 },
    { stl = r_stl, w = r_w, prio = 4 },
    { stl = s_stl, w = s_w, prio = 3 },
    { stl = c_stl, w = c_w, prio = 1 },
    { stl = d_stl, w = d_w, prio = 2 },
  }

  local min_file_space = math.min(12, width)
  local function total_extras_w()
    local sum = 0
    for _, ex in ipairs(extras) do
      sum = sum + ex.w
    end
    return sum
  end

  for drop_prio = 1, 5 do
    if width - total_extras_w() >= min_file_space then
      break
    end
    for _, ex in ipairs(extras) do
      if ex.prio == drop_prio then
        ex.stl = ""
        ex.w = 0
      end
    end
  end

  local ex_w = total_extras_w()
  local ex_parts = {}
  for _, ex in ipairs(extras) do
    if ex.w > 0 then
      ex_parts[#ex_parts + 1] = ex.stl
    end
  end
  local ex_stl = table.concat(ex_parts)

  local file_budget = width - ex_w
  if file_budget <= 0 then
    return "%#CharmBarValue#" .. string.rep(" ", width)
  end

  local raw_file = file_label(0)
  local mod = (vim.bo.modified and vim.bo.buftype == "") and " ●" or ""
  local inner_budget = math.max(0, file_budget - 2)
  local shown
  if inner_budget <= 0 then
    shown = ""
  elseif #mod > 0 and inner_budget > 3 then
    shown = util.truncate(raw_file, inner_budget - util.display_width(mod)) .. mod
  else
    shown = util.truncate(raw_file, inner_budget)
  end

  local left_plain = " " .. shown .. (inner_budget > 0 and " " or "")
  local left_w = util.display_width(left_plain)
  if left_w > file_budget then
    left_plain = util.truncate(left_plain, file_budget)
    left_w = util.display_width(left_plain)
  end
  local pad = math.max(0, file_budget - left_w)

  return "%#CharmBarValue#" .. util.stl(left_plain) .. string.rep(" ", pad) .. ex_stl
end

function M.set_notice(text, group, hold)
  local kind = "info"
  if group == "CharmOkayText" or group == "CharmOkay" then
    kind = "okay"
  elseif group == "CharmHmmText" or group == "CharmHmm" then
    kind = "warn"
  elseif group == "CharmOopsText" or group == "CharmOops" then
    kind = "fail"
  end
  require("charm.ui.notify").push(text, kind, { timeout = hold })
end

function M.statusline()
  local ok, line = pcall(function()
    local cmd_ok, cmdline = pcall(require, "charm.ui.cmdline")
    if cmd_ok and type(cmdline.is_active) == "function" and cmdline.is_active() then
      local rendered = cmdline.render_statusline(vim.o.columns)
      if rendered then
        return rendered
      end
    end

    if is_zen() then
      return "%#StatusLine#"
    end

    local cols = vim.o.columns
    local info = mode_info()
    local mode_stl = "%#" .. info[2] .. "# " .. info[1] .. " "
    local mode_w = util.display_width(info[1]) + 2

    local i_stl, i_w = info_seg()
    local b_stl, b_w = branch_seg()
    local h_stl = "%@v:lua.charm_click_help@%#CharmBarHelp# ? Help %X"
    local h_w = util.display_width(" ? Help ")

    local show_branch = b_w > 0
    local show_info = true
    local show_help = true
    local min_value = 12

    local function right_width()
      return (show_info and i_w or 0) + (show_branch and b_w or 0) + (show_help and h_w or 0)
    end

    if cols - mode_w - right_width() < min_value and show_branch then
      show_branch = false
    end
    if cols - mode_w - right_width() < min_value and show_info then
      show_info = false
    end
    if cols - mode_w - right_width() < min_value and show_help then
      show_help = false
    end

    local value_w = math.max(0, cols - mode_w - right_width())
    local val_stl = value_seg(value_w)

    return mode_stl
      .. val_stl
      .. (show_info and i_stl or "")
      .. (show_branch and b_stl or "")
      .. (show_help and h_stl or "")
  end)
  if not ok then
    return "%#StatusLine# charm "
  end
  return line
end

local function only_dashboard_visible()
  local cur = vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(cur) or vim.bo[cur].filetype ~= "charm_dash" then
    return false
  end
  for _, w in ipairs(layout.editor_wins()) do
    if vim.api.nvim_win_is_valid(w) then
      local b = vim.api.nvim_win_get_buf(w)
      if vim.bo[b].filetype ~= "charm_dash" then
        return false
      end
    end
  end
  return true
end

local function explorer_width()
  local exp_ok, exp = pcall(require, "charm.ui.explorer")
  local exp_w = (exp_ok and type(exp.win_width) == "function") and exp.win_width() or 0
  if exp_w == 0 then
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_is_valid(w) and not layout.is_float_win(w) then
        local b = vim.api.nvim_win_get_buf(w)
        if vim.bo[b].filetype == "charm_explorer" and vim.api.nvim_win_get_position(w)[2] == 0 then
          exp_w = vim.api.nvim_win_get_width(w)
          break
        end
      end
    end
  end
  return exp_w
end

local function sync_tabline_visibility()
  local exp_w = explorer_width()
  local listed = vim.fn.getbufinfo({ buflisted = 1 })
  if is_zen() or only_dashboard_visible() or (exp_w == 0 and #listed <= 1) then
    if vim.o.showtabline ~= 0 then
      vim.o.showtabline = 0
    end
  else
    if vim.o.showtabline ~= 2 then
      vim.o.showtabline = 2
    end
  end
end

M.sync_tabline = sync_tabline_visibility

function M.tabline()
  local ok, line = pcall(function()
    if is_zen() then
      return "%#TabLineFill#"
    end
    local cols = vim.o.columns

    local exp_ok, exp = pcall(require, "charm.ui.explorer")
    local exp_w = (exp_ok and type(exp.win_width) == "function") and exp.win_width() or 0
    if exp_w == 0 then
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.api.nvim_win_is_valid(w) and not layout.is_float_win(w) then
          local b = vim.api.nvim_win_get_buf(w)
          if vim.bo[b].filetype == "charm_explorer" and vim.api.nvim_win_get_position(w)[2] == 0 then
            exp_w = vim.api.nvim_win_get_width(w)
            break
          end
        end
      end
    end

    local icons = require("charm.theme.icons")
    local kitty = require("charm.theme.kitty")
    local function redraw_tab()
      if util.has_ui() then
        pcall(vim.cmd.redrawtabline)
      end
    end

    local head, head_w
    if exp_w > 0 then
      local exp_ok2, exp2 = pcall(require, "charm.ui.explorer")
      local exp_root = exp_ok2 and type(exp2.root) == "function" and exp2.root() or nil
      local git_ok, git = pcall(require, "charm.tools.git")
      local root = exp_root or (git_ok and type(git.root) == "function" and git.root()) or vim.fn.getcwd()
      local project_name = vim.fn.fnamemodify(root, ":t")
      if project_name == "" then
        project_name = root
      end

      local g = state.get("git") or {}
      local branch = g.branch or ""
      local right_meta = ""
      if branch ~= "" then
        right_meta = " " .. branch
      end

      -- Build Twig-style full-cell gradient project pill (no folder icon)
      local inner = math.max(1, exp_w - 2)
      local left_text = project_name
      local pill_plain
      if right_meta ~= "" and util.display_width(left_text) + util.display_width(right_meta) + 3 <= inner then
        local gap = inner - util.display_width(left_text) - util.display_width(right_meta)
        pill_plain = " " .. left_text .. string.rep(" ", gap) .. right_meta .. " "
      else
        local shown_proj = util.truncate(left_text, inner)
        pill_plain = " " .. util.pad(shown_proj, inner) .. " "
      end

      local chars = util.chars(pill_plain)
      local n = #chars
      local grad_parts = {}
      for i, ch in ipairs(chars) do
        local idx = n <= 1 and 0 or math.floor((i - 1) * 23 / (n - 1))
        grad_parts[#grad_parts + 1] = "%#CharmProj" .. idx .. "#" .. util.stl(ch)
      end

      head = "%@v:lua.charm_click_project@"
        .. table.concat(grad_parts)
        .. "%X%#CharmBorder#│%#TabLineFill# "
      head_w = exp_w + 2
    else
      head = "%#TabLineFill#  "
      head_w = 2
    end

    local cur = vim.api.nvim_get_current_buf()
    local bufs = vim.fn.getbufinfo({ buflisted = 1 })
    local items = {}

    for _, info in ipairs(bufs) do
      local name = vim.fn.fnamemodify(info.name, ":t")
      if name == "" then
        name = "[unnamed]"
      end
      local active = info.bufnr == cur
      local hl = active and "CharmTabSel" or "CharmTab"
      local ic = icons.for_buf(info.bufnr)
      local kic = ic.svg and kitty.get(ic.svg, redraw_tab) or nil
      local icon_text = kic and kic.text or ic.glyph
      local icon_hl = kic and kic.hl or ic.group
      local icon_w = kic and kic.width or util.display_width(ic.glyph)
      local shown = util.truncate(name, 20)

      local parts = { "%" .. info.bufnr .. "@v:lua.charm_click_buf@" }
      local w = 0
      parts[#parts + 1] = "%#" .. icon_hl .. "#" .. util.stl(icon_text) .. "%#TabLineFill# "
      parts[#parts + 1] = "%#" .. hl .. "#" .. util.stl(shown)
      w = w + icon_w + 1 + util.display_width(shown)
      if info.changed == 1 then
        parts[#parts + 1] = "%#" .. (active and "CharmTabModSel" or "CharmTabMod") .. "# ●"
        w = w + 2
      end
      local close_hl = active and "CharmDim" or "CharmFaint"
      parts[#parts + 1] = "%X%" .. info.bufnr .. "@v:lua.charm_close_buf@%#" .. close_hl .. "# ×%X%#TabLineFill#"
      w = w + 2

      items[#items + 1] = {
        piece = table.concat(parts),
        width = w,
        active = active,
        bufnr = info.bufnr,
      }
    end

    local right = "%#TabLineFill#"
    local right_w = 0
    if ws_diag.err > 0 then
      local s = "◆" .. ws_diag.err .. " "
      right = right .. "%#DiagnosticError#" .. s
      right_w = right_w + util.display_width(s)
    end
    if ws_diag.warn > 0 then
      local s = "◆" .. ws_diag.warn .. " "
      right = right .. "%#DiagnosticWarn#" .. s
      right_w = right_w + util.display_width(s)
    end
    if right_w > 0 then
      right = right .. " "
      right_w = right_w + 1
    end

    local sep_stl = "%#CharmTabSep# │ "
    local sep_w = 3
    local budget = math.max(10, cols - head_w - right_w - 4)
    local active_i = 1
    for i, item in ipairs(items) do
      if item.active then
        active_i = i
        break
      end
    end

    local from, to = 1, #items
    if #items > 0 then
      local acc = items[active_i].width
      local lo, hi = active_i, active_i
      while (lo > 1 or hi < #items) and acc < budget do
        if hi < #items and acc + sep_w + items[hi + 1].width <= budget then
          hi = hi + 1
          acc = acc + sep_w + items[hi].width
        elseif lo > 1 and acc + sep_w + items[lo - 1].width <= budget then
          lo = lo - 1
          acc = acc + sep_w + items[lo].width
        else
          break
        end
      end
      from, to = lo, hi
    end

    local body = {}
    if from > 1 then
      body[#body + 1] = "%#CharmFaint#‹ "
    end
    for i = from, to do
      if i > from then
        body[#body + 1] = sep_stl
      end
      body[#body + 1] = items[i].piece
    end
    if to < #items then
      body[#body + 1] = "%#CharmFaint# ›"
    end

    return head .. table.concat(body) .. "%#TabLineFill#%=" .. right
  end)
  if not ok then
    return "%#TabLineFill#"
  end
  return line
end

function M.winbar()
  local ok, line = pcall(function()
    if is_zen() then
      return ""
    end
    if #layout.editor_wins() <= 1 then
      return ""
    end
    local win = vim.g.statusline_winid
    if not win or not vim.api.nvim_win_is_valid(win) then
      win = vim.api.nvim_get_current_win()
    end
    if layout.is_float_win(win) then
      return ""
    end
    local buf = vim.api.nvim_win_get_buf(win)
    if is_special_buf(buf) then
      return ""
    end

    local name = vim.api.nvim_buf_get_name(buf)
    local file = name == "" and "unnamed" or util.relpath(name)
    local focused = win == vim.api.nvim_get_current_win()
    local mod = vim.bo[buf].modified and "%#CharmGitMod# ●" or ""
    local body_hl = focused and "CharmDim" or "CharmFaint"
    return "  %#" .. body_hl .. "#" .. util.stl(file) .. mod .. "%#WinBar#%="
  end)
  if not ok then
    return ""
  end
  return line
end

function M.close_buf(minwid)
  if not minwid or not vim.api.nvim_buf_is_valid(minwid) then
    return
  end
  local ok, edit = pcall(require, "charm.core.edit")
  if ok and type(edit.close_buf) == "function" then
    edit.close_buf(minwid)
    return
  end
  local listed = vim.fn.getbufinfo({ buflisted = 1 })
  local alt = nil
  for _, info in ipairs(listed) do
    if info.bufnr ~= minwid and vim.api.nvim_buf_is_valid(info.bufnr) then
      alt = info.bufnr
      break
    end
  end
  for _, win in ipairs(vim.fn.win_findbuf(minwid)) do
    if vim.api.nvim_win_is_valid(win) then
      if alt then
        pcall(vim.api.nvim_win_set_buf, win, alt)
      else
        local scratch = vim.api.nvim_create_buf(true, false)
        pcall(vim.api.nvim_win_set_buf, win, scratch)
      end
    end
  end
  local del_ok = pcall(vim.api.nvim_buf_delete, minwid, { force = false })
  if not del_ok then
    pcall(vim.cmd, "bdelete " .. minwid)
  end
  if util.has_ui() then
    pcall(vim.cmd.redrawtabline)
  end
end

function M.click_buf(minwid, _, button)
  if not vim.api.nvim_buf_is_valid(minwid) then
    return
  end
  if button == "m" or button == "r" then
    M.close_buf(minwid)
    return
  end
  layout.open_buf(minwid)
end

function M.click_project(_, _, button)
  if button == "r" then
    require("charm.ui.menu").open({ mouse = true, area = "project_root" })
    return
  end
  local exp = require("charm.ui.explorer")
  if type(exp.focus_root) == "function" then
    exp.focus_root()
  else
    exp.open()
  end
end

function M.zen()
  local next_zen = not is_zen()
  state.set("ui.zen", next_zen)
  if next_zen then
    vim.o.showtabline = 0
    vim.o.laststatus = 0
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if not layout.is_float_win(win) and not layout.is_panel_win(win) then
        vim.wo[win].number = false
        vim.wo[win].relativenumber = false
        vim.wo[win].signcolumn = "no"
        vim.wo[win].winbar = ""
      end
    end
  else
    sync_tabline_visibility()
    vim.o.laststatus = 3
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if not layout.is_float_win(win) and not layout.is_panel_win(win) then
        layout.restore_editor_win_opts(win)
        local buf = vim.api.nvim_win_get_buf(win)
        if not is_special_buf(buf) then
          vim.wo[win].winbar = "%{%v:lua.require('charm.ui.chrome').winbar()%}"
        end
      end
    end
  end
  require("charm.ui.notify").info(next_zen and "zen" or "chrome back")
end

function M.setup()
  _G.charm_click_buf = function(minwid, clicks, button, mods)
    M.click_buf(minwid, clicks, button, mods)
  end
  _G.charm_click_project = function(minwid, clicks, button, mods)
    M.click_project(minwid, clicks, button, mods)
  end
  _G.charm_close_buf = function(minwid)
    M.close_buf(minwid)
  end
  _G.charm_click_help = function()
    require("charm.ui.help").open()
  end

  vim.o.statusline = "%!v:lua.require('charm.ui.chrome').statusline()"
  vim.o.tabline = "%!v:lua.require('charm.ui.chrome').tabline()"

  refresh_ws_diag()

  local function redraw()
    if not util.has_ui() then
      return
    end
    pcall(vim.cmd.redrawstatus)
    pcall(vim.cmd.redrawtabline)
  end
  state.on("git", redraw)
  state.on("crush", redraw)
  state.on("ui", redraw)

  local group = vim.api.nvim_create_augroup("charm_chrome", { clear = true })

  vim.api.nvim_create_autocmd("DiagnosticChanged", {
    group = group,
    callback = function()
      refresh_ws_diag()
      redraw()
    end,
  })

  local function sync_winbars()
    local multi = #layout.editor_wins() > 1
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if not layout.is_float_win(win) and not layout.is_panel_win(win) then
        local buf = vim.api.nvim_win_get_buf(win)
        if not is_special_buf(buf) then
          if is_zen() or not multi then
            vim.wo[win].winbar = ""
          else
            vim.wo[win].winbar = "%{%v:lua.require('charm.ui.chrome').winbar()%}"
          end
        end
      end
    end
  end

  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter", "BufWinEnter", "WinClosed" }, {
    group = group,
    callback = function()
      sync_tabline_visibility()
    end,
  })

  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    callback = redraw,
  })

  vim.api.nvim_create_autocmd({ "WinEnter", "BufWinEnter", "WinNew", "WinClosed" }, {
    group = group,
    callback = function()
      vim.schedule(sync_winbars)
    end,
  })

  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if is_zen() or layout.is_float_win(win) or layout.is_panel_win(win) then
        return
      end
      local buf = vim.api.nvim_win_get_buf(win)
      local ft = vim.bo[buf].filetype
      if SPECIAL_FT[ft] or ft:match("^charm_") then
        return
      end
      vim.wo[win].winhighlight = "WinSeparator:CharmBorderFocus,SignColumn:Normal"
    end,
  })

  vim.api.nvim_create_autocmd("WinLeave", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if layout.is_float_win(win) or layout.is_panel_win(win) then
        return
      end
      local buf = vim.api.nvim_win_get_buf(win)
      local ft = vim.bo[buf].filetype
      if SPECIAL_FT[ft] or ft:match("^charm_") then
        return
      end
      local cur = vim.wo[win].winhighlight or ""
      if cur:find("CharmBorderFocus") then
        vim.wo[win].winhighlight = "WinSeparator:CharmBorder,SignColumn:Normal"
      end
    end,
  })
end

return M
