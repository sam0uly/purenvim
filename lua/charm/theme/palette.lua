local themes = require("charm.theme.themes")
local util = require("charm.core.util")

local M = {}

M.tone = {
  cumin = "#BF976F",
  tang = "#FF985A",
  yam = "#FFB587",
  paprika = "#D36C64",
  bengal = "#FF6E63",
  sriracha = "#EB4268",
  coral = "#FF577D",
  salmon = "#FF7F90",
  cherry = "#FF388B",
  tuna = "#FF6DAA",
  macaron = "#E940B0",
  pony = "#FF4FBF",
  cheeky = "#FF79D0",
  dolly = "#FF60FF",
  blush = "#FF84FF",
  violet = "#C259FF",
  mauve = "#D46EFF",
  orchid = "#AD6EFF",
  jelly = "#4A30D9",
  charple = "#6B50FF",
  hazy = "#8B75FF",
  darple = "#5B40EC",
  larple = "#7B62FF",
  guppy = "#7272FF",
  oceania = "#2B55B3",
  damson = "#007AB8",
  malibu = "#00A4FF",
  sardine = "#4FBEFE",
  anchovy = "#719AFC",
  zinc = "#10B1AE",
  lichen = "#5CDFEA",
  guac = "#12C78F",
  julep = "#00FFB2",
  bok = "#68FFD6",
  mustard = "#F5EF34",
  citron = "#E8FF27",
  zest = "#E8FE96",
  butter = "#FFFAF1",
  caviar = "#121117",
  pepper = "#201F26",
  bbq = "#2D2C36",
  char = "#3A3943",
  iron = "#4D4C57",
  oyster = "#605F6B",
  squid = "#858392",
  steam = "#A2A0AD",
  smoke = "#BFBCC8",
  steep = "#D6D3DC",
  sash = "#ECEBF0",
  salt = "#F7F6FB",
  soda = "#F1F0F5",
  pickle = "#00A475",
  gator = "#18463D",
  spinach = "#1C3634",
  pom = "#AB2454",
  steak = "#582238",
  toast = "#412130",
  glow_fuchsia = "#EE6FF8",
  glow_lime = "#ECFD65",
  diff_ins = "#629657",
  diff_del = "#A45C59",
}

local LIGHT_INK = "#FFFAF1"
local DARK_INK = "#121117"

local function srgb_channel(byte)
  local c = byte / 255
  if c <= 0.03928 then
    return c / 12.92
  end
  return ((c + 0.055) / 1.055) ^ 2.4
end

local function relative_luminance(hex)
  local r = tonumber(hex:sub(2, 3), 16) or 0
  local g = tonumber(hex:sub(4, 5), 16) or 0
  local b = tonumber(hex:sub(6, 7), 16) or 0
  return 0.2126 * srgb_channel(r) + 0.7152 * srgb_channel(g) + 0.0722 * srgb_channel(b)
end

local function contrast_ratio(a, b)
  local la = relative_luminance(a)
  local lb = relative_luminance(b)
  if la < lb then
    la, lb = lb, la
  end
  return (la + 0.05) / (lb + 0.05)
end

local function contrast_ink(hex)
  if contrast_ratio(hex, LIGHT_INK) >= contrast_ratio(hex, DARK_INK) then
    return LIGHT_INK
  end
  return DARK_INK
end

-- Darken overly bright accents so white pill text stays legible on notice pills
local function pill_fill(hex)
  if relative_luminance(hex) > 0.32 then
    return util.mix(hex, DARK_INK, 0.38)
  end
  return hex
end

-- Ensure notice body foreground is always readable against its soft wash
local function readable_on_wash(color, wash, light)
  if contrast_ratio(color, wash) >= 4.2 then
    return color
  end
  return util.mix(color, light and DARK_INK or LIGHT_INK, 0.35)
end

M.contrast_ink = contrast_ink
M.relative_luminance = relative_luminance

local function charmtone_light()
  local t = M.tone
  local bg = t.soda
  return {
    name = "charmtone-light",
    label = "tigra blanca",
    bg = bg,
    bg_alt = "#E6E5EE",
    bg_mid = "#D9D8E3",
    bg_hi = t.steam,
    fg = "#3A3944",
    fg_strong = t.pepper,
    fg_dim = t.iron,
    fg_muted = t.squid,
    fg_faint = t.oyster,
    ink = t.pepper,
    on = t.butter,
    primary = t.charple,
    secondary = t.dolly,
    accent = t.zinc,
    focus = t.hazy,
    darple = t.darple,
    border = "#C8C7D2",
    border_focus = t.charple,
    error = t.sriracha,
    warn = "#A16207",
    info = t.damson,
    hint = t.squid,
    success = t.pickle,
    destructive = t.pom,
    attention = t.tang,
    busy = t.citron,
    keyword = t.pony,
    type = t.guppy,
    func = t.zinc,
    string = t.pom,
    number = t.gator,
    constant = t.guac,
    comment = t.squid,
    operator = t.salmon,
    tag = t.macaron,
    punct = t.iron,
    add_bg = "#D8F3EA",
    add_gutter = "#C7EBDD",
    add_fg = t.gator,
    del_bg = "#F8D5E2",
    del_gutter = "#F2C0D3",
    del_fg = t.pom,
    search_bg = "#F5EF34",
    search_fg = t.pepper,
    visual_bg = "#F3C6F3",
    visual_fg = t.pepper,
    cursorline = "#E6E5EE",
    bar_bg = "#E6E5EE",
    bar_fg = "#4D4C57",
    bar_help_bg = "#D9D8E3",
    bar_help_fg = "#4D4C57",
    notice_ok_pill = t.guac,
    notice_ok_fg = t.gator,
    notice_ok_wash = "#D8F3EA",
    notice_info_pill = t.damson,
    notice_info_fg = t.oceania,
    notice_info_wash = "#DCEBF8",
    notice_warn_pill = t.paprika,
    notice_warn_fg = "#8A4600",
    notice_warn_wash = "#FCE8DC",
    notice_fail_pill = t.cherry,
    notice_fail_fg = t.pom,
    notice_fail_wash = "#F8D5E2",
    light = true,
  }
end

local function charmtone_dark()
  local t = M.tone
  local bg = t.pepper
  return {
    name = "charmtone",
    label = "panther",
    bg = bg,
    bg_alt = t.bbq,
    bg_mid = t.char,
    bg_hi = t.iron,
    fg = t.sash,
    fg_strong = t.salt,
    fg_dim = t.smoke,
    fg_muted = t.squid,
    fg_faint = t.oyster,
    ink = t.pepper,
    on = t.butter,
    primary = t.charple,
    secondary = t.dolly,
    accent = t.bok,
    focus = t.hazy,
    darple = t.darple,
    border = t.char,
    border_focus = t.charple,
    error = t.sriracha,
    warn = t.mustard,
    info = t.malibu,
    hint = t.squid,
    success = t.julep,
    destructive = t.coral,
    attention = t.tang,
    busy = t.citron,
    keyword = t.pony,
    type = t.guppy,
    func = t.guac,
    string = t.cumin,
    number = t.julep,
    constant = t.bok,
    comment = t.oyster,
    operator = t.salmon,
    tag = t.mauve,
    punct = t.zest,
    add_bg = util.mix(bg, t.diff_ins, 0.20),
    add_gutter = util.mix(bg, t.diff_ins, 0.13),
    add_fg = t.steep,
    del_bg = util.mix(bg, t.diff_del, 0.16),
    del_gutter = util.mix(bg, t.diff_del, 0.09),
    del_fg = t.steep,
    search_bg = t.zest,
    search_fg = t.pepper,
    visual_bg = t.dolly,
    visual_fg = t.butter,
    cursorline = t.bbq,
    bar_bg = t.bbq,
    bar_fg = t.smoke,
    bar_help_bg = t.char,
    bar_help_fg = t.sash,
    notice_ok_pill = t.guac,
    notice_ok_fg = t.julep,
    notice_ok_wash = t.spinach,
    notice_info_pill = t.sardine,
    notice_info_fg = t.lichen,
    notice_info_wash = t.oceania,
    notice_warn_pill = t.paprika,
    notice_warn_fg = t.yam,
    notice_warn_wash = t.toast,
    notice_fail_pill = t.cherry,
    notice_fail_fg = t.salmon,
    notice_fail_wash = t.steak,
    light = false,
  }
end

local function synthesize(spec)
  local bg = spec.bg
  local fg = spec.fg
  local light = spec.light == true

  -- Surface ladder derived gently from bg blended toward fg
  local bg_alt = util.mix(bg, fg, 0.06)
  local bg_mid = util.mix(bg, fg, 0.12)
  local bg_hi = util.mix(bg, fg, 0.20)
  local border = util.mix(bg, fg, 0.14)
  local cursorline = util.mix(bg, fg, 0.06)
  local bar_bg = util.mix(bg, fg, 0.06)
  local bar_help_bg = util.mix(bg, fg, 0.13)

  -- Foreground ladder derived from fg blended toward bg / extremes
  local fg_strong = util.mix(fg, light and "#000000" or "#FFFFFF", 0.15)
  local fg_dim = util.mix(bg, fg, 0.82)
  local fg_muted = util.mix(bg, fg, 0.60)
  local fg_faint = util.mix(bg, fg, 0.42)

  -- Core semantic accents with safe fallbacks for custom YAML themes
  local primary = spec.primary or spec.info or (light and "#2E7DE9" or "#7AA2F7")
  local secondary = spec.secondary or spec.keyword or primary
  local accent = spec.accent or spec.func or primary
  local error_c = spec.error or (light and "#CF222E" or "#F7768E")
  local warn_c = spec.warn or (light and "#9A6700" or "#E0AF68")
  local info_c = spec.info or primary
  local success_c = spec.success or (light and "#1A7F37" or "#9ECE6A")

  local focus = util.mix(primary, fg_strong, light and 0.10 or 0.18)
  local darple = util.mix(primary, bg, 0.18)

  local search_bg = spec.search_bg or warn_c
  local visual_bg = spec.visual_bg or util.mix(bg, primary, light and 0.22 or 0.30)

  -- Subtle, calm diff backgrounds
  local add_bg = util.mix(bg, success_c, 0.17)
  local add_gutter = util.mix(bg, success_c, 0.11)
  local del_bg = util.mix(bg, error_c, 0.16)
  local del_gutter = util.mix(bg, error_c, 0.10)

  -- Subtle, calm Twig notice washes with legible pills and body foregrounds
  local notice_ok_wash = util.mix(bg, success_c, 0.15)
  local notice_info_wash = util.mix(bg, info_c, 0.15)
  local notice_warn_wash = util.mix(bg, warn_c, 0.15)
  local notice_fail_wash = util.mix(bg, error_c, 0.15)

  return {
    name = spec.name,
    label = spec.label or spec.name,
    bg = bg,
    bg_alt = bg_alt,
    bg_mid = bg_mid,
    bg_hi = bg_hi,
    fg = fg,
    fg_strong = fg_strong,
    fg_dim = fg_dim,
    fg_muted = fg_muted,
    fg_faint = fg_faint,
    ink = DARK_INK,
    on = contrast_ink(primary),
    primary = primary,
    secondary = secondary,
    accent = accent,
    focus = focus,
    darple = darple,
    border = border,
    border_focus = primary,
    error = error_c,
    warn = warn_c,
    info = info_c,
    hint = fg_muted,
    success = success_c,
    destructive = error_c,
    attention = warn_c,
    busy = warn_c,
    keyword = spec.keyword or secondary,
    type = spec.type or warn_c,
    func = spec.func or primary,
    string = spec.string or success_c,
    number = spec.number or secondary,
    constant = spec.constant or spec.number or accent,
    comment = spec.comment or fg_faint,
    operator = spec.operator or accent,
    tag = spec.tag or error_c,
    punct = spec.punct or fg_dim,
    add_bg = add_bg,
    add_gutter = add_gutter,
    add_fg = readable_on_wash(success_c, add_bg, light),
    del_bg = del_bg,
    del_gutter = del_gutter,
    del_fg = readable_on_wash(error_c, del_bg, light),
    search_bg = search_bg,
    search_fg = contrast_ink(search_bg),
    visual_bg = visual_bg,
    visual_fg = contrast_ink(visual_bg),
    cursorline = cursorline,
    bar_bg = bar_bg,
    bar_fg = fg_dim,
    bar_help_bg = bar_help_bg,
    bar_help_fg = fg,
    notice_ok_pill = pill_fill(success_c),
    notice_ok_fg = readable_on_wash(success_c, notice_ok_wash, light),
    notice_ok_wash = notice_ok_wash,
    notice_info_pill = pill_fill(info_c),
    notice_info_fg = readable_on_wash(info_c, notice_info_wash, light),
    notice_info_wash = notice_info_wash,
    notice_warn_pill = pill_fill(warn_c),
    notice_warn_fg = readable_on_wash(warn_c, notice_warn_wash, light),
    notice_warn_wash = notice_warn_wash,
    notice_fail_pill = pill_fill(error_c),
    notice_fail_fg = readable_on_wash(error_c, notice_fail_wash, light),
    notice_fail_wash = notice_fail_wash,
    light = light,
  }
end

M.variants = themes.names()

function M.refresh_variants()
  M.variants = themes.names()
  return M.variants
end

function M.semantic(variant)
  if variant == true or variant == "charmtone-light" then
    return charmtone_light()
  end
  if variant == nil or variant == false or variant == "" or variant == "charmtone" then
    return charmtone_dark()
  end
  local spec = themes.get(variant)
  if spec then
    return synthesize(spec)
  end
  return charmtone_dark()
end

function M.current()
  local name = vim.g.charm_theme
  if type(name) == "string" and name ~= "" then
    if name == "charmtone" or name == "charmtone-light" or themes.get(name) then
      return M.semantic(name)
    end
  end
  if vim.g.charm_light == true then
    return M.semantic("charmtone-light")
  end
  return M.semantic("charmtone")
end

return M
