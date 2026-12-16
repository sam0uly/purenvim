local palette = require("charm.theme.palette")
local util = require("charm.core.util")

local M = {}

local swatch_ns = vim.api.nvim_create_namespace("charm_inline_swatches")
local swatch_cache = {}
local swatch_timer = nil

local function hl(name, spec)
  vim.api.nvim_set_hl(0, name, spec)
end

local function link(from, to)
  vim.api.nvim_set_hl(0, from, { link = to })
end

local function stop_swatch_timer()
  if swatch_timer then
    if not swatch_timer:is_closing() then
      pcall(function()
        swatch_timer:stop()
        swatch_timer:close()
      end)
    end
    swatch_timer = nil
  end
end

local function swatch_hl(hex)
  local key = hex:upper()
  local name = swatch_cache[key]
  if not name then
    name = "CharmHex" .. key:sub(2)
    swatch_cache[key] = name
    local r = tonumber(key:sub(2, 3), 16) or 0
    local g = tonumber(key:sub(4, 5), 16) or 0
    local b = tonumber(key:sub(6, 7), 16) or 0
    local lum = (0.299 * r + 0.587 * g + 0.114 * b)
    hl(name, { fg = lum > 145 and "#121117" or "#FFFAF1", bg = key, bold = true })
    hl(name .. "Dot", { fg = key })
  end
  return name
end

local function refresh_swatches(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if vim.bo[buf].buftype ~= "" then
    return
  end
  local ft = vim.bo[buf].filetype
  if ft == "charm_dash" or ft == "charm_explorer" or ft == "charm_forge" or ft == "charm_glow" then
    return
  end
  local count = vim.api.nvim_buf_line_count(buf)
  if count > 2500 then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, swatch_ns, 0, -1)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, count, false)
  for row, line in ipairs(lines) do
    local pos = 1
    while true do
      local s, e, hex = line:find("(#%x%x%x%x%x%x)", pos)
      if not s then
        break
      end
      local after = line:sub(e + 1, e + 1)
      if not after:match("%x") then
        local group = swatch_hl(hex)
        vim.api.nvim_buf_set_extmark(buf, swatch_ns, row - 1, s - 1, {
          virt_text = { { "■ ", group .. "Dot" } },
          virt_text_pos = "inline",
          priority = 40,
        })
      end
      pos = e + 1
    end
  end
end

function M.apply()
  local s = palette.current()
  local t = palette.tone
  local bg = s.bg

  vim.o.background = s.light and "light" or "dark"
  swatch_cache = {}

  hl("Normal", { fg = s.fg, bg = bg })
  hl("NormalFloat", { fg = s.fg, bg = bg })
  hl("NormalNC", { fg = s.fg_dim, bg = bg })
  hl("CharmFloat", { fg = s.fg, bg = bg })
  hl("CharmScrim", { fg = s.fg_faint, bg = s.light and "#121117" or "#09080D" })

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

  -- Soft-Forge + Glow segmented statusbar & tabline
  hl("StatusLine", { fg = s.bar_fg, bg = s.bar_bg })
  hl("StatusLineNC", { fg = s.fg_faint, bg = s.bar_bg })
  hl("CharmBarValue", { fg = s.bar_fg, bg = s.bar_bg })
  hl("CharmBarValueDim", { fg = s.fg_muted, bg = s.bar_bg })
  hl("CharmBarInfo", { fg = s.on, bg = s.focus, bold = true })
  hl("CharmBarBranch", { fg = s.on, bg = s.primary, bold = true })
  hl("CharmBarBranchAdd", { fg = t.julep, bg = s.primary, bold = true })
  hl("CharmBarBranchDel", { fg = t.salmon, bg = s.primary, bold = true })
  hl("CharmBarHelp", { fg = s.bar_help_fg, bg = s.bar_help_bg })
  hl("CharmBarDiagErr", { fg = s.error, bg = s.bar_bg, bold = true })
  hl("CharmBarDiagWarn", { fg = s.warn, bg = s.bar_bg, bold = true })
  hl("CharmBarDiagInfo", { fg = s.info, bg = s.bar_bg, bold = true })
  hl("CharmBarRec", { fg = t.salt, bg = t.cherry, bold = true })
  hl("CharmBarSearch", { fg = s.ink, bg = t.zest, bold = true })
  hl("CharmBarCrushBusy", { fg = s.ink, bg = t.julep, bold = true })
  hl("CharmBarCrushReady", { fg = s.fg_muted, bg = s.bar_bg })
  hl("CharmBarCrushPend", { fg = s.ink, bg = t.mustard, bold = true })

  -- Twig footer notice pills + semantic washes + 8-step scramble shimmer ramps
  hl("CharmNoticeOkayPill", { fg = t.salt, bg = s.notice_ok_pill, bold = true })
  hl("CharmNoticeOkayBody", { fg = s.notice_ok_fg, bg = s.notice_ok_wash })
  hl("CharmNoticeInfoPill", { fg = t.salt, bg = s.notice_info_pill, bold = true })
  hl("CharmNoticeInfoBody", { fg = s.notice_info_fg, bg = s.notice_info_wash })
  hl("CharmNoticeWarnPill", { fg = t.salt, bg = s.notice_warn_pill, bold = true })
  hl("CharmNoticeWarnBody", { fg = s.notice_warn_fg, bg = s.notice_warn_wash })
  hl("CharmNoticeFailPill", { fg = t.salt, bg = s.notice_fail_pill, bold = true })
  hl("CharmNoticeFailBody", { fg = s.notice_fail_fg, bg = s.notice_fail_wash })

  local ramps = {
    Okay = { s.notice_ok_pill, s.notice_ok_fg, s.notice_ok_wash },
    Info = { s.notice_info_pill, s.notice_info_fg, s.notice_info_wash },
    Warn = { s.notice_warn_pill, s.notice_warn_fg, s.notice_warn_wash },
    Fail = { s.notice_fail_pill, s.notice_fail_fg, s.notice_fail_wash },
  }
  for kind, spec in pairs(ramps) do
    for i = 0, 7 do
      local fg = util.mix(spec[1], spec[2], i / 7)
      hl("CharmNotice" .. kind .. "Noise" .. i, { fg = fg, bg = spec[3] })
    end
  end

  -- Soft-Forge tabline
  hl("TabLine", { fg = s.fg_muted, bg = bg })
  hl("TabLineSel", { fg = s.accent, bg = bg, bold = true, underline = true })
  hl("TabLineFill", { fg = s.fg_faint, bg = bg })
  hl("CharmTab", { fg = s.fg_muted, bg = bg })
  hl("CharmTabSel", { fg = s.accent, bg = bg, bold = true, underline = true })
  hl("CharmTabDot", { fg = s.accent, bg = bg, bold = true })
  hl("CharmTabSep", { fg = s.border, bg = bg })
  hl("CharmTabMod", { fg = t.yam, bg = bg, bold = true })
  hl("CharmTabModSel", { fg = t.zest, bg = bg, bold = true })
  hl("CharmTabActive", { fg = s.accent, bold = true, underline = true })

  hl("WinBar", { fg = s.fg_dim, bg = bg })
  hl("WinBarNC", { fg = s.fg_faint, bg = bg })
  hl("MsgArea", { fg = s.fg_dim, bg = bg })
  hl("MsgSeparator", { fg = s.border, bg = bg })

  hl("Pmenu", { fg = s.fg, bg = s.bg_alt })
  hl("PmenuSel", { fg = s.on, bg = s.primary, bold = true })
  hl("PmenuMatch", { fg = t.zest, bold = true })
  hl("PmenuMatchSel", { fg = t.zest, bg = s.primary, bold = true })
  hl("PmenuSbar", { bg = s.bg_mid })
  hl("PmenuThumb", { bg = s.secondary })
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
  hl("CharmRailMuted", { fg = s.border })
  hl("CharmSelect", { fg = s.on, bg = s.primary })
  hl("CharmSelectMuted", { fg = s.on, bg = s.primary })
  hl("CharmMatch", { fg = t.zest, bold = true, underline = true })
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
  hl("CharmAttention", { fg = s.attention })
  hl("CharmMark", { fg = s.secondary, bold = true })
  hl("CharmBadge", { fg = s.on, bg = s.darple, bold = true })
  hl("CharmPill", { fg = s.fg_dim, bg = s.bg_alt })
  hl("CharmScrollThumb", { fg = s.secondary })
  hl("CharmScrollTrack", { fg = s.border })

  hl("CharmModeNormal", { fg = t.salt, bg = s.focus, bold = true })
  hl("CharmModeInsert", { fg = s.ink, bg = s.success, bold = true })
  hl("CharmModeVisual", { fg = s.ink, bg = s.secondary, bold = true })
  hl("CharmModeCommand", { fg = t.salt, bg = s.info, bold = true })
  hl("CharmModeReplace", { fg = t.salt, bg = t.cherry, bold = true })
  hl("CharmModeTerm", { fg = t.salt, bg = s.primary, bold = true })
  hl("CharmModeSelect", { fg = t.salt, bg = t.hazy, bold = true })

  hl("CharmOkay", { fg = t.salt, bg = s.notice_ok_pill, bold = true })
  hl("CharmOkayText", { fg = s.success, bold = true })
  hl("CharmHey", { fg = t.salt, bg = s.notice_info_pill, bold = true })
  hl("CharmHeyText", { fg = s.info })
  hl("CharmHmm", { fg = t.salt, bg = s.notice_warn_pill, bold = true })
  hl("CharmHmmText", { fg = s.warn })
  hl("CharmOops", { fg = t.salt, bg = s.notice_fail_pill, bold = true })
  hl("CharmOopsText", { fg = s.destructive })

  hl("CharmGitAdd", { fg = s.success, bold = true })
  hl("CharmGitDel", { fg = s.operator or t.salmon, bold = true })
  hl("CharmGitMod", { fg = t.yam, bold = true })
  hl("CharmGitBranch", { fg = s.fg_muted })
  hl("CharmGitHash", { fg = t.zest, bold = true })
  hl("CharmGitBlame", { fg = s.fg_faint, italic = true })

  hl("CharmDir", { fg = s.primary, bold = true })
  hl("CharmFile", { fg = s.fg })
  hl("CharmSection", { fg = s.fg_faint, bold = true })
  hl("CharmGlowBadge", { fg = t.glow_lime, bg = t.glow_fuchsia, bold = true })
  hl("CharmGlowH1", { fg = s.secondary, bold = true })
  hl("CharmGlowH2", { fg = s.info, bold = true })
  hl("CharmGlowH3", { fg = s.focus, bold = true })
  hl("CharmGlowH4", { fg = s.secondary, bold = true })
  hl("CharmGlowH5", { fg = s.accent, bold = true })
  hl("CharmGlowH6", { fg = s.func })
  hl("CharmGlowQuote", { fg = s.fg_muted, italic = true })
  hl("CharmGlowCode", { fg = s.destructive, bg = s.bg_mid })
  hl("CharmGlowCodeBlock", { bg = s.bg_alt })
  hl("CharmGlowRule", { fg = s.border })
  hl("CharmGlowLink", { fg = t.zinc, underline = true })
  hl("CharmGlowCheck", { fg = s.success, bold = true })

  hl("LspReferenceText", { bg = s.bg_mid })
  hl("LspReferenceRead", { bg = s.bg_mid })
  hl("LspReferenceWrite", { bg = s.bg_hi, underline = true })
  hl("LspInlayHint", { fg = s.fg_faint, bg = s.bg_alt, italic = true })
  hl("LspCodeLens", { fg = s.fg_faint, italic = true })
  hl("LspSignatureActiveParameter", { fg = t.zest, bg = s.bg_mid, bold = true })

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
  hl("CharmParam", { fg = t.yam, italic = true })
  hl("CharmModule", { fg = t.salmon })

  hl("DiffAdd", { fg = s.add_fg, bg = s.add_bg })
  hl("DiffChange", { fg = s.fg, bg = s.bg_alt })
  hl("DiffDelete", { fg = s.del_fg, bg = s.del_bg })
  hl("DiffText", { fg = s.on, bg = t.gator, bold = true })
  hl("CharmDiffAddGutter", { fg = s.success, bg = s.add_gutter })
  hl("CharmDiffDelGutter", { fg = s.destructive, bg = s.del_gutter })
  hl("diffAdded", { fg = s.success, bg = s.add_bg })
  hl("diffRemoved", { fg = t.salmon, bg = s.del_bg })
  hl("diffChanged", { fg = t.zest })
  hl("diffFile", { fg = s.focus, bold = true, bg = s.bg_alt })
  hl("diffLine", { fg = s.info, bg = s.bg_alt })
  hl("diffIndexLine", { fg = s.fg_muted })

  -- Crayon syntax & diff highlight groups (exact CharmTone Panther / Tigra Blanca mapping)
  if s.light then
    hl("CrayonKeyword", { fg = t.sardine })
    hl("CrayonKeywordControl", { fg = t.sardine })
    hl("CrayonType", { fg = t.anchovy })
    hl("CrayonFunction", { fg = t.zinc })
    hl("CrayonMethod", { fg = t.zinc })
    hl("CrayonString", { fg = t.pom })
    hl("CrayonEscape", { fg = t.guac })
    hl("CrayonNumber", { fg = t.gator })
    hl("CrayonConstant", { fg = t.zinc })
    hl("CrayonBoolean", { fg = t.sardine })
    hl("CrayonKey", { fg = t.anchovy })
    hl("CrayonTag", { fg = t.macaron })
    hl("CrayonComment", { fg = t.iron, italic = true })
    hl("CrayonDoc", { fg = t.iron, italic = true })
    hl("CrayonOperator", { fg = t.oyster })
    hl("CrayonPunct", { fg = t.oyster })
    hl("CrayonDirective", { fg = t.sardine })
    hl("CrayonPreproc", { fg = t.sardine })
    hl("CrayonAttribute", { fg = t.macaron })
    hl("CrayonBuiltin", { fg = t.zinc })
    hl("CrayonHeading", { fg = t.sardine, bold = true })
    hl("CrayonMacro", { fg = t.zinc })
    hl("CrayonLabel", { fg = t.macaron })
    hl("CrayonRegex", { fg = t.pom })
    hl("CrayonProperty", { fg = t.anchovy })
    hl("CrayonVariable", { fg = s.fg })
    hl("CrayonNamespace", { fg = t.anchovy })
    hl("CrayonLink", { fg = t.zinc, underline = true })
  else
    hl("CrayonKeyword", { fg = t.malibu })
    hl("CrayonKeywordControl", { fg = t.malibu })
    hl("CrayonType", { fg = t.guppy })
    hl("CrayonFunction", { fg = t.guac })
    hl("CrayonMethod", { fg = t.guac })
    hl("CrayonString", { fg = t.cumin })
    hl("CrayonEscape", { fg = t.bok })
    hl("CrayonNumber", { fg = t.julep })
    hl("CrayonConstant", { fg = t.bok })
    hl("CrayonBoolean", { fg = t.malibu })
    hl("CrayonKey", { fg = t.hazy })
    hl("CrayonTag", { fg = t.mauve })
    hl("CrayonComment", { fg = t.oyster, italic = true })
    hl("CrayonDoc", { fg = t.oyster, italic = true })
    hl("CrayonOperator", { fg = t.salmon })
    hl("CrayonPunct", { fg = t.zest })
    hl("CrayonDirective", { fg = t.malibu })
    hl("CrayonPreproc", { fg = t.malibu })
    hl("CrayonAttribute", { fg = t.mauve })
    hl("CrayonBuiltin", { fg = t.guac })
    hl("CrayonHeading", { fg = t.malibu, bold = true })
    hl("CrayonMacro", { fg = t.guac })
    hl("CrayonLabel", { fg = t.mauve })
    hl("CrayonRegex", { fg = t.cumin })
    hl("CrayonProperty", { fg = t.hazy })
    hl("CrayonVariable", { fg = s.fg })
    hl("CrayonNamespace", { fg = t.hazy })
    hl("CrayonLink", { fg = t.zinc, underline = true })
  end
  hl("CrayonDiffAdd", { fg = s.success, bg = s.add_bg })
  hl("CrayonDiffDel", { fg = s.light and t.pom or t.salmon, bg = s.del_bg })
  hl("CrayonDiffHunk", { fg = s.info, bg = s.bg_alt })
  hl("CrayonDiffHeader", { fg = s.focus, bold = true, bg = s.bg_alt })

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
  hl("@markup.heading.1", { fg = s.secondary, bold = true })
  hl("@markup.heading.2", { fg = s.info, bold = true })
  hl("@markup.heading.3", { fg = s.focus, bold = true })
  hl("@markup.heading.4", { fg = s.secondary, bold = true })
  hl("@markup.heading.5", { fg = s.accent, bold = true })
  hl("@markup.heading.6", { fg = s.func })
  hl("@markup.raw", { fg = s.destructive, bg = s.bg_mid })
  hl("@markup.raw.block", { fg = s.fg_dim, bg = s.bg_alt })
  hl("@markup.quote", { fg = s.fg_muted, italic = true })
  hl("@markup.link", { fg = t.zinc, underline = true })
  hl("@markup.link.url", { fg = t.zinc, underline = true })
  hl("@markup.link.label", { fg = s.func, bold = true })
  hl("@markup.list", { fg = s.secondary })
  hl("@markup.list.checked", { fg = s.success, bold = true })
  hl("@markup.list.unchecked", { fg = s.fg_muted })
  hl("@markup.strong", { fg = s.fg_strong, bold = true })
  hl("@markup.italic", { fg = s.fg, italic = true })
  hl("@markup.strikethrough", { fg = s.fg_muted, strikethrough = true })

  local links = {
    ["@keyword"] = "Keyword",
    ["@keyword.function"] = "Keyword",
    ["@keyword.return"] = "Keyword",
    ["@keyword.conditional"] = "Conditional",
    ["@keyword.repeat"] = "Repeat",
    ["@keyword.import"] = "Include",
    ["@keyword.operator"] = "Operator",
    ["@type"] = "Type",
    ["@type.builtin"] = "Type",
    ["@type.definition"] = "Type",
    ["@function"] = "Function",
    ["@function.builtin"] = "CharmAccent",
    ["@function.call"] = "Function",
    ["@function.method"] = "Function",
    ["@function.method.call"] = "Function",
    ["@function.macro"] = "Macro",
    ["@constructor"] = "Type",
    ["@method"] = "Function",
    ["@string"] = "String",
    ["@string.escape"] = "CharmAccent",
    ["@string.regexp"] = "Special",
    ["@number"] = "Number",
    ["@number.float"] = "Float",
    ["@boolean"] = "Boolean",
    ["@constant"] = "Constant",
    ["@constant.builtin"] = "Constant",
    ["@constant.macro"] = "Macro",
    ["@comment"] = "Comment",
    ["@comment.todo"] = "Todo",
    ["@comment.warning"] = "CharmWarn",
    ["@comment.error"] = "CharmError",
    ["@operator"] = "Operator",
    ["@punctuation"] = "Delimiter",
    ["@punctuation.bracket"] = "Delimiter",
    ["@punctuation.delimiter"] = "Delimiter",
    ["@punctuation.special"] = "Special",
    ["@variable"] = "Identifier",
    ["@variable.builtin"] = "CharmSecondary",
    ["@variable.parameter"] = "CharmParam",
    ["@variable.member"] = "CharmKey",
    ["@property"] = "CharmKey",
    ["@field"] = "CharmKey",
    ["@tag"] = "CharmTag",
    ["@tag.attribute"] = "CharmKey",
    ["@tag.delimiter"] = "Delimiter",
    ["@attribute"] = "CharmAttention",
    ["@module"] = "CharmModule",
    ["@namespace"] = "CharmModule",
    ["@label"] = "Label",
    ["@text"] = "Normal",
    ["@lsp.type.keyword"] = "Keyword",
    ["@lsp.type.type"] = "Type",
    ["@lsp.type.class"] = "Type",
    ["@lsp.type.struct"] = "Type",
    ["@lsp.type.interface"] = "Type",
    ["@lsp.type.enum"] = "Type",
    ["@lsp.type.enumMember"] = "Constant",
    ["@lsp.type.function"] = "Function",
    ["@lsp.type.method"] = "Function",
    ["@lsp.type.macro"] = "Macro",
    ["@lsp.type.namespace"] = "CharmModule",
    ["@lsp.type.string"] = "String",
    ["@lsp.type.number"] = "Number",
    ["@lsp.type.comment"] = "Comment",
    ["@lsp.type.parameter"] = "CharmParam",
    ["@lsp.type.property"] = "CharmKey",
    ["@lsp.type.variable"] = "Identifier",
    ["@lsp.mod.deprecated"] = "Comment",
    ["@lsp.mod.readonly"] = "Constant",
  }
  for from, to in pairs(links) do
    link(from, to)
  end

  local from, to = t.dolly, s.primary
  for i = 0, 23 do
    local c = util.mix(from, to, i / 23)
    hl("CharmChip" .. i, { fg = s.on, bg = c, bold = true })
    hl("CharmWord" .. i, { fg = c, bg = bg, bold = true })
  end
  for i = 0, 11 do
    local c = util.mix(s.primary, t.dolly, i / 11)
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

  vim.g.colors_name = s.name
  require("charm.theme.icons").apply()
end

function M.set(variant)
  local themes = require("charm.theme.themes")
  if type(variant) ~= "string" or not themes.get(variant) then
    variant = "charmtone"
  end
  local s = palette.semantic(variant)
  vim.g.charm_theme = s.name
  vim.g.charm_light = s.light == true
  M.apply()
  util.write_json(util.data_dir() .. "/theme.json", {
    theme = s.name,
    light = s.light == true,
  })
  require("charm.ui.notify").push("theme " .. s.label, "okay")
  pcall(function()
    require("charm.tools.crush").push_theme()
  end)
  vim.cmd("redraw!")
end

function M.toggle()
  local cur = palette.current()
  M.set(cur.light and "charmtone" or "charmtone-light")
end

function M.pick()
  local themes = require("charm.theme.themes")
  local items = {}
  local cur = palette.current().name
  for _, entry in ipairs(themes.list()) do
    local mode_tag = entry.light and "light" or "dark"
    local active_tag = entry.name == cur and " · active" or ""
    items[#items + 1] = {
      text = entry.name,
      sub = entry.label .. " · " .. mode_tag .. active_tag,
      variant = entry.name,
    }
  end
  require("charm.ui.picker").open({
    title = "Themes",
    items = items,
    preview = false,
    on_select = function(item)
      M.set(item.variant)
    end,
  })
end

function M.setup()
  local themes = require("charm.theme.themes")
  local saved = util.read_json(util.data_dir() .. "/theme.json")
  if type(saved) == "table" then
    if type(saved.theme) == "string" and themes.get(saved.theme) then
      local sem = palette.semantic(saved.theme)
      vim.g.charm_theme = sem.name
      vim.g.charm_light = sem.light == true
    elseif saved.light == true then
      vim.g.charm_theme = "charmtone-light"
      vim.g.charm_light = true
    else
      vim.g.charm_theme = "charmtone"
      vim.g.charm_light = false
    end
  end
  M.apply()

  local group = vim.api.nvim_create_augroup("charm_theme", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "TextChanged", "InsertLeave" }, {
    group = group,
    callback = function(ev)
      stop_swatch_timer()
      local buf = ev.buf
      swatch_timer = vim.uv.new_timer()
      swatch_timer:start(80, 0, vim.schedule_wrap(function()
        stop_swatch_timer()
        refresh_swatches(buf)
      end))
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = stop_swatch_timer,
  })
end

function M.swatches()
  local float = require("charm.ui.float")
  local names = {
    "caviar", "pepper", "bbq", "char", "iron", "oyster", "squid", "steam", "smoke", "steep", "sash", "salt",
    "darple", "charple", "hazy", "dolly", "mauve", "malibu", "sardine", "guac", "julep", "bok", "zest",
    "cumin", "yam", "tang", "salmon", "coral", "sriracha", "mustard", "butter",
  }
  local lines = {}
  for _, name in ipairs(names) do
    lines[#lines + 1] = string.format("  %-10s  %s", name, palette.tone[name] or "")
  end
  local buf, win = float.open({
    title = "charmtone",
    lines = lines,
    width = 30,
    height = math.min(#lines, 24),
    enter = true,
    scrim = true,
    hints = { { "q", "close" }, { "T", "toggle dark/light" } },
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
  vim.keymap.set("n", "T", function()
    float.close(win)
    M.toggle()
    M.swatches()
  end, { buffer = buf, nowait = true })
  return win
end

return M
