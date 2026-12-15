local util = require("charm.util")

local M = {}

local notice = nil
local notice_timer = nil
local zen = false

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

local HINTS = {
  n = {
    { "spc f", "files" },
    { "spc e", "tree" },
    { "spc k", "crush" },
    { "c-p", "menu" },
  },
  v = {
    { "y", "yank" },
    { "d", "cut" },
    { ">", "indent" },
    { "gc", "comment" },
  },
  i = {
    { "c-space", "complete" },
    { "c-n", "next" },
    { "c-p", "prev" },
  },
  t = {
    { "c-t", "hide" },
    { "esc", "normal" },
  },
  c = {
    { "esc", "close" },
    { "tab", "complete" },
  },
}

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

local function hints_for(mode, budget)
  local key = mode:sub(1, 1)
  if key == "V" or key == "\22" or key == "s" or key == "S" then
    key = "v"
  elseif key == "R" then
    key = "i"
  elseif key == "c" then
    key = "c"
  elseif key == "t" then
    key = "t"
  elseif key ~= "i" and key ~= "v" then
    key = "n"
  end
  local list = HINTS[key] or HINTS.n
  local parts = {}
  local used = 0
  for i, pair in ipairs(list) do
    local piece = pair[1] .. " " .. pair[2]
    local extra = util.display_width(piece) + (i > 1 and 3 or 0)
    if used + extra > budget then
      break
    end
    if i > 1 then
      parts[#parts + 1] = "%#CharmSep# • "
    end
    parts[#parts + 1] = "%#CharmHintKey#" .. util.stl(pair[1])
    parts[#parts + 1] = "%#CharmHintDesc# " .. util.stl(pair[2])
    used = used + extra
  end
  return table.concat(parts), used
end

local function diag_seg()
  if vim.bo.buftype ~= "" and vim.bo.buftype ~= "acwrite" then
    return "", 0
  end
  local ok, diags = pcall(vim.diagnostic.count, 0)
  if not ok or not diags then
    return "", 0
  end
  local parts = {}
  local function add(n, hl)
    if n and n > 0 then
      parts[#parts + 1] = "%#" .. hl .. "#◆" .. n
    end
  end
  add(diags[vim.diagnostic.severity.ERROR], "DiagnosticError")
  add(diags[vim.diagnostic.severity.WARN], "DiagnosticWarn")
  add(diags[vim.diagnostic.severity.INFO], "DiagnosticInfo")
  if #parts == 0 then
    return "", 0
  end
  local text = table.concat(parts, " ")
  return " " .. text, 1 + (diags[1] and 2 or 0)
end

local function file_label()
  local ft = vim.bo.filetype
  if ft == "charm_dash" then
    return "welcome"
  end
  if ft == "charm_explorer" then
    return "files"
  end
  if ft == "charm_help" then
    return "help"
  end
  if ft == "charm_crush" or ft == "charm_crush_input" then
    return "crush"
  end
  local name = vim.api.nvim_buf_get_name(0)
  if name == "" then
    return "unnamed"
  end
  if vim.bo.buftype == "terminal" then
    return "term"
  end
  return util.relpath(name)
end

function M.set_notice(text, group, hold)
  notice = { text = text or "", group = group or "CharmOkayText" }
  if notice_timer then
    pcall(vim.fn.timer_stop, notice_timer)
    notice_timer = nil
  end
  if not util.has_ui() then
    return
  end
  pcall(vim.cmd.redrawstatus)
  notice_timer = vim.fn.timer_start(hold or 2400, function()
    notice = nil
    notice_timer = nil
    pcall(vim.cmd.redrawstatus)
  end)
end

function M.statusline()
  local ok, line = pcall(function()
    if zen then
      return "%#StatusLine#"
    end
    local info = mode_info()
    local cols = vim.o.columns
    local rec = vim.fn.reg_recording()
    local left = "%#" .. info[2] .. "# " .. info[1] .. " "
    local file = file_label()
    local max_file = math.max(8, math.floor(cols * 0.28))
    file = util.truncate(file, max_file)
    local git = ""
    local g = require("charm.state").get("git") or {}
    local branch = g.branch or ""
    if branch ~= "" then
      git = "%#CharmSep# · %#CharmGitBranch#" .. util.stl(branch)
      if (g.added or 0) > 0 then
        git = git .. "%#CharmGitAdd# +" .. g.added
      end
      if (g.deleted or 0) > 0 then
        git = git .. "%#CharmGitDel# -" .. g.deleted
      end
    end
    local crush = require("charm.state").get("crush") or {}
    local crush_seg = ""
    if crush.pending then
      crush_seg = "%#CharmHey# hey "
    elseif crush.busy then
      crush_seg = "%#CharmSuccess# ● crush "
    elseif crush.status == "ready" then
      crush_seg = "%#CharmFaint# crush "
    elseif crush.status == "starting" then
      crush_seg = "%#CharmFaint# crush… "
    end
    local mid = "%#CharmDim# " .. util.stl(file) .. git
    local pos = string.format("%d:%d", vim.fn.line("."), vim.fn.col("."))
    local pct = vim.fn.line(".") == 1 and "top" or (vim.fn.line(".") == vim.fn.line("$") and "bot" or ("%d%%%%"):format(math.floor(vim.fn.line(".") * 100 / math.max(vim.fn.line("$"), 1))))
    local right_tail = "%#CharmFaint# " .. pos .. "  " .. pct .. " "
    local diag = diag_seg()
    local budget = cols - util.display_width(info[1]) - util.display_width(file) - util.display_width(pos) - 24
    local hint = ""
    if notice then
      hint = "%#" .. (notice.group == "CharmOkayText" and "CharmOkay" or notice.group == "CharmHeyText" and "CharmHey" or notice.group == "CharmHmmText" and "CharmHmm" or "CharmOops") .. "# " .. util.stl(util.truncate(notice.text, math.max(8, budget))) .. " %#StatusLine#"
    elseif rec ~= "" then
      hint = "%#CharmHmm# REC " .. util.stl(rec) .. " "
    elseif budget > 18 then
      hint = select(1, hints_for(vim.api.nvim_get_mode().mode, budget))
    end
    return left .. mid .. "%#StatusLine#%=%#StatusLine#" .. hint .. crush_seg .. diag .. right_tail
  end)
  if not ok then
    return "%#StatusLine# neovim "
  end
  return line
end

function M.tabline()
  local ok, line = pcall(function()
    if zen then
      return "%#TabLineFill#"
    end
    local cols = vim.o.columns
    local logo = chip_text(" neovim ")
    local slash_n = cols > 90 and 6 or 3
    local head = logo .. slashes(slash_n) .. "%#TabLineFill# "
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
      local ic = require("charm.icons").for_buf(info.bufnr)
      local shown = util.truncate(name, 16)
      local label = ic.glyph .. " " .. shown
      local mod = ""
      if info.changed == 1 then
        mod = "%#" .. (active and "CharmTabModSel" or "CharmTabMod") .. "#●%#" .. hl .. "#"
      end
      local piece = "%" .. info.bufnr .. "@v:lua.charm_click_buf@%#" .. ic.group .. "#" .. util.stl(ic.glyph) .. " %#" .. hl .. "#" .. util.stl(shown) .. (info.changed == 1 and " " or "") .. " " .. mod .. "%X"
      items[#items + 1] = { piece = piece, width = util.display_width(label) + 3, active = active, bufnr = info.bufnr }
    end
    local diag_w = 10
    local budget = cols - 16 - slash_n - diag_w
    local shown = {}
    local used = 0
    local active_i = 1
    for i, item in ipairs(items) do
      if item.active then
        active_i = i
      end
    end
    local from, to = 1, #items
    if #items > 0 then
      local acc = 0
      local lo, hi = active_i, active_i
      acc = items[active_i].width
      while (lo > 1 or hi < #items) and acc < budget do
        if hi < #items and acc + items[hi + 1].width < budget then
          hi = hi + 1
          acc = acc + items[hi].width
        elseif lo > 1 and acc + items[lo - 1].width < budget then
          lo = lo - 1
          acc = acc + items[lo].width
        else
          break
        end
      end
      from, to = lo, hi
      used = acc
    end
    local body = {}
    if from > 1 then
      body[#body + 1] = "%#CharmFaint#‹ "
    end
    for i = from, to do
      body[#body + 1] = items[i].piece
      body[#body + 1] = "%#TabLineFill# "
    end
    if to < #items then
      body[#body + 1] = "%#CharmFaint#›"
    end
    local e = #vim.diagnostic.get(nil, { severity = vim.diagnostic.severity.ERROR })
    local w = #vim.diagnostic.get(nil, { severity = vim.diagnostic.severity.WARN })
    local right = "%#TabLineFill#"
    if e > 0 then
      right = right .. "%#DiagnosticError# ◆" .. e .. " "
    end
    if w > 0 then
      right = right .. "%#DiagnosticWarn# ◆" .. w .. " "
    end
    return head .. table.concat(body) .. "%=" .. right
  end)
  if not ok then
    return "%#TabLineFill# neovim "
  end
  return line
end

function M.winbar()
  local ok, line = pcall(function()
    if zen then
      return ""
    end
    local ft = vim.bo.filetype
    if ft == "charm_dash" or ft == "charm_explorer" or ft == "charm_picker" or ft == "charm_crush" or ft == "charm_crush_input" or vim.bo.buftype == "prompt" then
      return ""
    end
    local name = vim.api.nvim_buf_get_name(0)
    local file = name == "" and "unnamed" or vim.fn.fnamemodify(name, ":t")
    local parent = ""
    if name ~= "" then
      local rel = util.relpath(name)
      parent = vim.fn.fnamemodify(rel, ":h")
      if parent == "." then
        parent = ""
      else
        parent = parent .. " / "
      end
    end
    local clients = {}
    for _, client in ipairs(vim.lsp.get_clients({ bufnr = 0 })) do
      clients[#clients + 1] = client.name
    end
    local lsp = #clients > 0 and table.concat(clients, " ") or ""
    local ic = require("charm.icons").for_buf(0)
    local rail = "%#CharmRail#▌ %#" .. ic.group .. "#" .. util.stl(ic.glyph) .. " %#WinBar#"
    local body = "%#CharmFaint#" .. util.stl(parent) .. "%#CharmDim#" .. util.stl(file)
    local tail = lsp ~= "" and ("%#CharmFaint#  " .. util.stl(lsp)) or ""
    return rail .. body .. "%=" .. tail .. " "
  end)
  if not ok then
    return ""
  end
  return line
end

function M.click_buf(minwid, _, button)
  if not vim.api.nvim_buf_is_valid(minwid) then
    return
  end
  if button == "m" then
    vim.cmd("bdelete " .. minwid)
    return
  end
  vim.api.nvim_set_current_buf(minwid)
end

function M.zen()
  zen = not zen
  if zen then
    vim.o.showtabline = 0
    vim.o.laststatus = 0
    vim.wo.number = false
    vim.wo.relativenumber = false
    vim.wo.signcolumn = "no"
    vim.wo.winbar = ""
  else
    vim.o.showtabline = 2
    vim.o.laststatus = 3
    vim.wo.number = true
    vim.wo.relativenumber = true
    vim.wo.signcolumn = "yes"
  end
  require("charm.notify").push(zen and "zen" or "chrome back", "info")
end

function M.setup()
  _G.charm_click_buf = function(minwid, clicks, button, mods)
    M.click_buf(minwid, clicks, button, mods)
  end
  vim.o.statusline = "%!v:lua.require('charm.chrome').statusline()"
  vim.o.tabline = "%!v:lua.require('charm.chrome').tabline()"
  local state = require("charm.state")
  local function redraw()
    if not util.has_ui() then
      return
    end
    pcall(vim.cmd.redrawstatus)
    pcall(vim.cmd.redrawtabline)
  end
  state.on("git", redraw)
  state.on("crush", redraw)

  local group = vim.api.nvim_create_augroup("charm_chrome", { clear = true })
  vim.api.nvim_create_autocmd({ "WinEnter", "BufWinEnter", "TermOpen" }, {
    group = group,
    callback = function()
      local ft = vim.bo.filetype
      local bt = vim.bo.buftype
      if ft == "charm_dash" or ft == "charm_explorer" or ft == "charm_picker" or ft == "charm_help" or bt == "terminal" or zen then
        vim.wo.winbar = ""
        return
      end
      if vim.wo.winbar == "" or vim.wo.winbar == nil then
        vim.wo.winbar = "%{%v:lua.require('charm.chrome').winbar()%}"
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    callback = function()
      if zen then
        return
      end
      vim.wo.winhighlight = table.concat({
        "WinSeparator:CharmBorderFocus",
        "SignColumn:Normal",
      }, ",")
    end,
  })
  vim.api.nvim_create_autocmd("WinLeave", {
    group = group,
    callback = function()
      local cur = vim.wo.winhighlight or ""
      if cur:find("CharmBorderFocus") then
        vim.wo.winhighlight = "WinSeparator:CharmBorder,SignColumn:Normal"
      end
    end,
  })
end

return M
