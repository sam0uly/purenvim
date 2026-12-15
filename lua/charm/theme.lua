local palette = require("charm.palette")
local util = require("charm.util")

local M = {}

local function hl(name, spec)
  vim.api.nvim_set_hl(0, name, spec)
end

local function link(from, to)
  vim.api.nvim_set_hl(0, from, { link = to })
end

function M.apply()
  local s = palette.current()
  local t = palette.tone
  local bg = s.bg

  hl("Normal", { fg = s.fg, bg = bg })
  hl("NormalFloat", { fg = s.fg, bg = bg })
  hl("NormalNC", { fg = s.fg_dim, bg = bg })
  hl("CharmFloat", { fg = s.fg, bg = bg })
  hl("CharmScrim", { fg = s.fg_faint, bg = bg })

  hl("Cursor", { fg = s.ink, bg = s.secondary })
  hl("CharmCursor", { fg = s.ink, bg = s.secondary })
  hl("CharmInsertCursor", { fg = s.ink, bg = s.success })
  hl("CharmReplaceCursor", { fg = s.on, bg = s.destructive })
  hl("TermCursor", { fg = s.ink, bg = s.secondary })
  hl("lCursor", { fg = s.ink, bg = s.accent })

  hl("ColorColumn", { bg = s.bg_alt })
  hl("CursorLine", { bg = s.cursorline })
  hl("CursorColumn", { bg = s.cursorline })
  hl("CursorLineNr", { fg = s.secondary, bg = s.cursorline, bold = true })
  hl("LineNr", { fg = s.fg_faint, bg = bg })
  hl("SignColumn", { fg = s.fg_faint, bg = bg })
  hl("FoldColumn", { fg = s.fg_faint, bg = bg })
  hl("Folded", { fg = s.fg_muted, bg = s.bg_alt, italic = true })
  hl("WinSeparator", { fg = s.border, bg = bg })
  hl("CharmBorder", { fg = s.border, bg = bg })
  hl("CharmBorderFocus", { fg = s.border_focus, bg = bg })
  hl("VertSplit", { fg = s.border, bg = bg })

  hl("Visual", { fg = s.visual_fg, bg = s.visual_bg })
  hl("VisualNOS", { fg = s.visual_fg, bg = s.visual_bg })
  hl("Search", { fg = s.search_fg, bg = s.search_bg })
  hl("IncSearch", { fg = s.ink, bg = t.bok, bold = true })
  hl("CurSearch", { fg = s.ink, bg = t.bok, bold = true })
  hl("Substitute", { fg = s.ink, bg = t.zest, bold = true })
  hl("MatchParen", { fg = s.on, bg = s.primary, bold = true })

  hl("StatusLine", { fg = s.fg_dim, bg = bg })
  hl("StatusLineNC", { fg = s.fg_faint, bg = bg })
  hl("TabLine", { fg = s.fg_muted, bg = s.bg_mid })
  hl("TabLineSel", { fg = s.on, bg = s.primary, bold = true })
  hl("TabLineFill", { fg = s.fg_faint, bg = bg })
  hl("WinBar", { fg = s.fg_dim, bg = bg })
  hl("WinBarNC", { fg = s.fg_faint, bg = bg })
  hl("MsgArea", { fg = s.fg_dim, bg = bg })
  hl("MsgSeparator", { fg = s.border, bg = bg })

  hl("Pmenu", { fg = s.fg, bg = s.bg_alt })
  hl("PmenuSel", { fg = s.on, bg = s.primary, bold = true })
  hl("PmenuMatch", { fg = t.zest, bold = true })
  hl("PmenuMatchSel", { fg = t.zest, bg = s.primary, bold = true })
  hl("PmenuSbar", { bg = s.bg_mid })
  hl("PmenuThumb", { bg = s.focus })
  hl("PmenuKind", { fg = s.focus, bg = s.bg_alt })
  hl("PmenuKindSel", { fg = s.on, bg = s.primary })
  hl("PmenuExtra", { fg = s.fg_muted, bg = s.bg_alt })
  hl("PmenuExtraSel", { fg = s.on, bg = s.primary })
  hl("WildMenu", { fg = s.on, bg = s.primary })

  hl("FloatBorder", { fg = s.primary, bg = bg })
  hl("FloatTitle", { fg = s.on, bg = s.primary, bold = true })
  hl("FloatFooter", { fg = s.fg_faint, bg = bg })
  hl("CharmTitle", { fg = s.on, bg = s.primary, bold = true })
  hl("CharmFooter", { fg = s.fg_faint, bg = bg })
  hl("CharmHintKey", { fg = s.fg_muted, bg = bg })
  hl("CharmHintDesc", { fg = s.fg_faint, bg = bg })
  hl("CharmSep", { fg = s.border, bg = bg })
  hl("CharmPrompt", { fg = s.success, bold = true })
  hl("CharmRail", { fg = s.secondary, bold = true })
  hl("CharmSelect", { fg = s.on, bg = s.primary })
  hl("CharmSelectMuted", { fg = s.on, bg = s.primary })
  hl("CharmMatch", { fg = t.zest, bold = true })
  hl("CharmMatchSel", { fg = t.zest, bg = s.primary, bold = true, underline = true })
  hl("CharmMuted", { fg = s.fg_muted })
  hl("CharmFaint", { fg = s.fg_faint })
  hl("CharmDim", { fg = s.fg_dim })
  hl("CharmAccent", { fg = s.accent })
  hl("CharmPrimary", { fg = s.primary, bold = true })
  hl("CharmSecondary", { fg = s.secondary, bold = true })
  hl("CharmSuccess", { fg = s.success })
  hl("CharmInfo", { fg = s.info })
  hl("CharmWarn", { fg = s.warn })
  hl("CharmError", { fg = s.error })
  hl("CharmMark", { fg = s.secondary, bold = true })

  hl("CharmModeNormal", { fg = s.ink, bg = s.success, bold = true })
  hl("CharmModeInsert", { fg = s.ink, bg = s.accent, bold = true })
  hl("CharmModeVisual", { fg = s.ink, bg = s.secondary, bold = true })
  hl("CharmModeCommand", { fg = s.on, bg = s.info, bold = true })
  hl("CharmModeReplace", { fg = s.on, bg = s.destructive, bold = true })
  hl("CharmModeTerm", { fg = s.on, bg = s.primary, bold = true })
  hl("CharmModeSelect", { fg = s.on, bg = t.hazy, bold = true })

  hl("CharmTab", { fg = s.fg_dim, bg = s.bg_mid })
  hl("CharmTabSel", { fg = s.on, bg = s.primary, bold = true })
  hl("CharmTabMod", { fg = t.zest, bg = s.bg_mid, bold = true })
  hl("CharmTabModSel", { fg = t.zest, bg = s.primary, bold = true })

  hl("CharmOkay", { fg = s.ink, bg = s.success, bold = true })
  hl("CharmOkayText", { fg = s.success, bold = true })
  hl("CharmHey", { fg = s.on, bg = s.info, bold = true })
  hl("CharmHeyText", { fg = s.info })
  hl("CharmHmm", { fg = s.ink, bg = s.warn, bold = true })
  hl("CharmHmmText", { fg = s.warn })
  hl("CharmOops", { fg = s.on, bg = s.destructive, bold = true })
  hl("CharmOopsText", { fg = s.destructive })

  hl("CharmGitAdd", { fg = s.success, bold = true })
  hl("CharmGitDel", { fg = s.operator or t.salmon, bold = true })
  hl("CharmGitMod", { fg = t.yam, bold = true })
  hl("CharmGitBranch", { fg = s.fg_muted })

  hl("CharmDir", { fg = s.primary, bold = true })
  hl("CharmFile", { fg = s.fg })
  hl("CharmSection", { fg = s.fg_faint, bold = true })

  hl("Directory", { fg = s.primary, bold = true })
  hl("Title", { fg = s.secondary, bold = true })
  hl("Question", { fg = s.accent, bold = true })
  hl("MoreMsg", { fg = s.success })
  hl("ModeMsg", { fg = s.fg_dim })
  hl("NonText", { fg = s.bg_mid })
  hl("Whitespace", { fg = s.bg_mid })
  hl("EndOfBuffer", { fg = bg })
  hl("SpecialKey", { fg = s.bg_hi })
  hl("Conceal", { fg = s.fg_muted })

  hl("Comment", { fg = s.comment, italic = true })
  hl("Constant", { fg = s.constant })
  hl("String", { fg = s.string })
  hl("Character", { fg = s.string })
  hl("Number", { fg = s.number })
  hl("Boolean", { fg = s.keyword })
  hl("Float", { fg = s.number })
  hl("Identifier", { fg = s.fg })
  hl("Function", { fg = s.func })
  hl("Statement", { fg = s.keyword, bold = true })
  hl("Conditional", { fg = s.keyword, bold = true })
  hl("Repeat", { fg = s.keyword, bold = true })
  hl("Label", { fg = s.tag })
  hl("Operator", { fg = s.operator })
  hl("Keyword", { fg = s.keyword, bold = true })
  hl("Exception", { fg = s.destructive, bold = true })
  hl("PreProc", { fg = t.bengal })
  hl("Include", { fg = s.keyword })
  hl("Define", { fg = s.keyword })
  hl("Macro", { fg = t.bengal })
  hl("PreCondit", { fg = t.bengal })
  hl("Type", { fg = s.type })
  hl("StorageClass", { fg = s.keyword })
  hl("Structure", { fg = s.type })
  hl("Typedef", { fg = s.type })
  hl("Special", { fg = s.accent })
  hl("SpecialChar", { fg = s.accent })
  hl("Tag", { fg = s.tag })
  hl("Delimiter", { fg = s.punct })
  hl("SpecialComment", { fg = s.focus, italic = true })
  hl("Debug", { fg = s.warn })
  hl("Todo", { fg = s.ink, bg = t.zest, bold = true })
  hl("Error", { fg = s.error, bold = true })
  hl("WarningMsg", { fg = s.warn, bold = true })
  hl("ErrorMsg", { fg = s.error, bold = true })
  hl("Underlined", { fg = t.zinc, underline = true })
  hl("CharmKey", { fg = s.focus })
  hl("CharmTag", { fg = s.tag })

  hl("DiffAdd", { fg = s.add_fg, bg = s.add_bg })
  hl("DiffChange", { fg = s.fg, bg = s.bg_alt })
  hl("DiffDelete", { fg = s.del_fg, bg = s.del_bg })
  hl("DiffText", { fg = s.on, bg = t.gator, bold = true })
  hl("diffAdded", { fg = s.success })
  hl("diffRemoved", { fg = t.salmon })
  hl("diffChanged", { fg = t.zest })
  hl("diffFile", { fg = s.focus, bold = true })
  hl("diffLine", { fg = s.info })
  hl("diffIndexLine", { fg = s.fg_muted })

  hl("DiagnosticError", { fg = s.error })
  hl("DiagnosticWarn", { fg = s.warn })
  hl("DiagnosticInfo", { fg = s.info })
  hl("DiagnosticHint", { fg = s.hint })
  hl("DiagnosticOk", { fg = s.success })
  hl("DiagnosticUnderlineError", { undercurl = true, sp = s.error })
  hl("DiagnosticUnderlineWarn", { undercurl = true, sp = s.warn })
  hl("DiagnosticUnderlineInfo", { undercurl = true, sp = s.info })
  hl("DiagnosticUnderlineHint", { undercurl = true, sp = s.hint })
  hl("DiagnosticVirtualTextError", { fg = s.error, bg = s.bg_alt, italic = true })
  hl("DiagnosticVirtualTextWarn", { fg = s.warn, bg = s.bg_alt, italic = true })
  hl("DiagnosticVirtualTextInfo", { fg = s.info, bg = s.bg_alt, italic = true })
  hl("DiagnosticVirtualTextHint", { fg = s.hint, bg = s.bg_alt, italic = true })
  hl("DiagnosticSignError", { fg = s.error, bg = bg })
  hl("DiagnosticSignWarn", { fg = s.warn, bg = bg })
  hl("DiagnosticSignInfo", { fg = s.info, bg = bg })
  hl("DiagnosticSignHint", { fg = s.hint, bg = bg })

  hl("SpellBad", { undercurl = true, sp = s.error })
  hl("SpellCap", { undercurl = true, sp = s.warn })
  hl("SpellRare", { undercurl = true, sp = s.secondary })
  hl("SpellLocal", { undercurl = true, sp = s.info })

  hl("QuickFixLine", { fg = s.on, bg = s.primary })
  hl("@markup.heading", { fg = s.info, bold = true })
  hl("@markup.raw", { fg = s.destructive, bg = s.bg_mid })
  hl("@markup.link", { fg = t.zinc, underline = true })
  hl("@markup.link.url", { fg = t.zinc, underline = true })
  hl("@markup.list", { fg = s.secondary })
  hl("@markup.strong", { fg = s.fg_strong, bold = true })
  hl("@markup.italic", { fg = s.fg, italic = true })

  local links = {
    ["@keyword"] = "Keyword",
    ["@keyword.function"] = "Keyword",
    ["@keyword.return"] = "Keyword",
    ["@keyword.operator"] = "Operator",
    ["@type"] = "Type",
    ["@type.builtin"] = "Type",
    ["@function"] = "Function",
    ["@function.call"] = "Function",
    ["@function.method"] = "Function",
    ["@method"] = "Function",
    ["@string"] = "String",
    ["@string.escape"] = "CharmAccent",
    ["@number"] = "Number",
    ["@boolean"] = "Boolean",
    ["@constant"] = "Constant",
    ["@constant.builtin"] = "Constant",
    ["@comment"] = "Comment",
    ["@operator"] = "Operator",
    ["@punctuation"] = "Delimiter",
    ["@punctuation.bracket"] = "Delimiter",
    ["@punctuation.delimiter"] = "Delimiter",
    ["@punctuation.special"] = "Special",
    ["@variable"] = "Identifier",
    ["@variable.builtin"] = "CharmSecondary",
    ["@property"] = "CharmKey",
    ["@field"] = "CharmKey",
    ["@tag"] = "CharmTag",
    ["@tag.attribute"] = "CharmKey",
    ["@attribute"] = "CharmKey",
    ["@namespace"] = "Keyword",
    ["@label"] = "Label",
    ["@text"] = "Normal",
    ["@lsp.type.keyword"] = "Keyword",
    ["@lsp.type.type"] = "Type",
    ["@lsp.type.function"] = "Function",
    ["@lsp.type.method"] = "Function",
    ["@lsp.type.string"] = "String",
    ["@lsp.type.number"] = "Number",
    ["@lsp.type.comment"] = "Comment",
    ["@lsp.type.parameter"] = "Identifier",
    ["@lsp.type.property"] = "CharmKey",
    ["@lsp.type.variable"] = "Identifier",
  }
  for from, to in pairs(links) do
    link(from, to)
  end

  local from, to = t.dolly, t.charple
  for i = 0, 23 do
    local c = util.mix(from, to, i / 23)
    hl("CharmChip" .. i, { fg = s.on, bg = c, bold = true })
    hl("CharmWord" .. i, { fg = c, bg = bg, bold = true })
  end
  for i = 0, 11 do
    local c = util.mix(t.charple, t.dolly, i / 11)
    hl("CharmSlash" .. i, { fg = c, bg = bg })
  end

  local ansi = {
    t.bbq,
    t.coral,
    t.guac,
    t.mustard,
    t.charple,
    t.dolly,
    t.malibu,
    t.smoke,
    t.iron,
    t.tuna,
    t.julep,
    t.zest,
    t.guppy,
    t.blush,
    t.sardine,
    t.salt,
  }
  for i, color in ipairs(ansi) do
    vim.g["terminal_color_" .. (i - 1)] = color
  end

  vim.g.colors_name = s.light and "charmtone-light" or "charmtone"
  require("charm.icons").apply()
end

function M.setup()
  local saved = util.read_json(util.data_dir() .. "/theme.json")
  if type(saved) == "table" and saved.light ~= nil then
    vim.g.charm_light = saved.light and true or false
  end
  M.apply()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("charm_theme", { clear = true }),
    callback = function()
      if vim.g.colors_name == "charmtone" or vim.g.colors_name == "charmtone-light" then
        return
      end
    end,
  })
end

function M.toggle()
  vim.g.charm_light = not vim.g.charm_light
  M.apply()
  util.write_json(util.data_dir() .. "/theme.json", { light = vim.g.charm_light == true })
  require("charm.notify").push(vim.g.charm_light and "tigra blanca" or "panther", "okay")
  pcall(function()
    require("charm.crush").push_theme()
  end)
  vim.cmd("redraw!")
end

function M.swatches()
  local float = require("charm.float")
  local names = {
    "pepper", "bbq", "char", "iron", "oyster", "squid", "steam", "smoke", "steep", "sash", "salt",
    "charple", "hazy", "dolly", "mauve", "malibu", "sardine", "guac", "julep", "bok", "zest",
    "cumin", "salmon", "coral", "sriracha", "mustard", "butter",
  }
  local lines = {}
  for _, name in ipairs(names) do
    lines[#lines + 1] = string.format("  %-10s  %s", name, palette.tone[name] or "")
  end
  local buf, win = float.open({
    title = "charmtone",
    lines = lines,
    width = 28,
    height = math.min(#lines, 22),
    enter = true,
  })
  local ns = vim.api.nvim_create_namespace("charm_swatch")
  for i, name in ipairs(names) do
    local hex = palette.tone[name]
    if hex then
      local group = "CharmSwatch" .. i
      hl(group, { fg = hex, bg = palette.current().bg, bold = true })
      vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, {
        end_col = 2,
        hl_group = group,
        virt_text = { { "●", group } },
        virt_text_pos = "overlay",
      })
    end
  end
  vim.keymap.set("n", "q", function()
    float.close(win)
  end, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<esc>", function()
    float.close(win)
  end, { buffer = buf, nowait = true })
  return win
end

return M
