local float = require("charm.ui.float")
local state = require("charm.core.state")
local util = require("charm.core.util")

local M = {}

local left_ns = vim.api.nvim_create_namespace("charm_settings_left")
local right_ns = vim.api.nvim_create_namespace("charm_settings_right")
local augroup = vim.api.nvim_create_augroup("charm_settings", { clear = true })

local ui = {
  open = false,
  scrim_active = false,
  prev_win = nil,
  left_buf = nil,
  left_win = nil,
  right_buf = nil,
  right_win = nil,
  left_w = 28,
  right_w = 64,
  inner_h = 22,
  pane = "right", -- "left" | "right"
  cat_idx = 1,
  item_idx = 1,
  scroll = 1,
  unsub = nil,
  closing = false,
}

local function notify(msg, kind)
  local ok, n = pcall(require, "charm.ui.notify")
  if ok and type(n.push) == "function" then
    n.push(msg, kind or "info")
  else
    vim.notify(msg, vim.log.levels.INFO)
  end
end

local function cycle_value(current, values)
  for i, v in ipairs(values) do
    if v == current then
      return values[(i % #values) + 1]
    end
  end
  return values[1]
end

local function apply_editor_win_opt(opt, val)
  vim.o[opt] = val
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win) then
      local cfg = vim.api.nvim_win_get_config(win)
      if cfg.relative == "" then
        local buf = vim.api.nvim_win_get_buf(win)
        local bt = vim.bo[buf].buftype
        if bt == "" then
          pcall(function()
            vim.wo[win][opt] = val
          end)
        end
      end
    end
  end
end

local function safe_req(mod)
  local ok, m = pcall(require, mod)
  return ok and m or nil
end

local function get_theme_info()
  local palette = safe_req("charm.theme.palette")
  local cur = palette and type(palette.current) == "function" and palette.current() or nil
  local name = vim.g.charm_variant or (cur and cur.name) or "charmtone"
  local mode = (cur and cur.light) and "light" or (vim.o.background == "light" and "light" or "dark")
  return name, mode
end

local function crayon_ready()
  local crayon = safe_req("charm.lang.crayon")
  if crayon and type(crayon.available) == "function" then
    return crayon.available() == true
  end
  return vim.fn.executable("crayon-nvim") == 1
end

local function refresh_syntax_engines()
  local crayon = safe_req("charm.lang.crayon")
  if crayon then
    if type(crayon.refresh_all) == "function" then
      pcall(crayon.refresh_all)
    elseif type(crayon.highlight_buf) == "function" then
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
          pcall(crayon.highlight_buf, buf)
        end
      end
    end
  end
  local ts = safe_req("charm.lang.treesitter")
  if ts and type(ts.refresh_all) == "function" then
    pcall(ts.refresh_all)
  end
end

local function health_bin_item(bin, desc)
  return {
    label = bin,
    desc = desc,
    pill = function()
      if vim.fn.executable(bin) == 1 then
        return "[OK]", "CharmSuccess"
      end
      return "[MISSING]", "CharmFaint"
    end,
    run = function()
      if vim.fn.executable(bin) == 1 then
        local path = vim.fn.exepath(bin)
        notify(bin .. " -> " .. path, "okay")
      else
        notify(bin .. " not found in $PATH", "warn")
      end
    end,
  }
end

local function build_categories()
  return {
    {
      id = "appearance",
      name = "Appearance",
      icon = "󰏘",
      sub = "theme, layout & visual chrome",
      items = {
        {
          label = "Theme",
          desc = "open live hot-preview theme picker",
          pill = function()
            local name = get_theme_info()
            return "[" .. name .. "]", "CharmPrimary"
          end,
          run = function()
            M.close()
            vim.schedule(function()
              local theme = safe_req("charm.theme.theme")
              if theme and type(theme.pick) == "function" then
                theme.pick()
              end
            end)
          end,
        },
        {
          label = "Dark / Light Mode",
          desc = "toggle active colorscheme polarity",
          pill = function()
            local _, mode = get_theme_info()
            return "[" .. mode .. "]", "CharmAccent"
          end,
          run = function()
            local theme = safe_req("charm.theme.theme")
            if theme and type(theme.toggle) == "function" then
              theme.toggle()
            end
          end,
        },
        {
          label = "Zen Mode",
          desc = "distraction-free centered editor chrome",
          pill = function()
            local on = state.get("ui.zen") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local chrome = safe_req("charm.ui.chrome")
            if chrome and type(chrome.zen) == "function" then
              chrome.zen()
            else
              state.toggle("ui.zen")
            end
          end,
        },
        {
          label = "Inline Markdown (Glamour)",
          desc = "render headings, tables & code blocks inline",
          pill = function()
            local on = state.get("ui.glamour") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local glow = safe_req("charm.tools.glow")
            if glow and type(glow.toggle) == "function" then
              glow.toggle()
            else
              local val = state.toggle("ui.glamour")
              notify(val and "glamour ON" or "glamour OFF", "info")
            end
          end,
        },
        {
          label = "Relative Line Numbers",
          desc = "show relative jump distances in gutter",
          pill = function()
            local on = state.get("ui.relativenumber") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local val = state.toggle("ui.relativenumber")
            apply_editor_win_opt("relativenumber", val)
            notify(val and "relativenumber ON" or "relativenumber OFF", "info")
          end,
        },
        {
          label = "Line Wrap",
          desc = "soft-wrap long lines inside editor windows",
          pill = function()
            local on = state.get("ui.wrap") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local val = state.toggle("ui.wrap")
            apply_editor_win_opt("wrap", val)
            notify(val and "wrap ON" or "wrap OFF", "info")
          end,
        },
        {
          label = "CharmTone Swatches",
          desc = "inspect full active palette & semantic tokens",
          pill = function()
            return "[open]", "CharmPrimary"
          end,
          run = function()
            M.close()
            vim.schedule(function()
              local theme = safe_req("charm.theme.theme")
              if theme and type(theme.swatches) == "function" then
                theme.swatches()
              end
            end)
          end,
        },
      },
    },
    {
      id = "syntax",
      name = "Syntax & AST",
      icon = "󰅩",
      sub = "crayon daemon & treesitter",
      items = {
        {
          label = "Syntax Engine",
          desc = "cycle auto → crayon → treesitter → builtin",
          pill = function()
            local eng = state.get("lang.syntax_engine") or "auto"
            return "[" .. eng .. "]", "CharmAccent"
          end,
          run = function()
            local cur = state.get("lang.syntax_engine") or "auto"
            local next_eng = cycle_value(cur, { "auto", "crayon", "treesitter", "builtin" })
            state.set("lang.syntax_engine", next_eng)
            refresh_syntax_engines()
            notify("syntax engine: " .. next_eng, "okay")
          end,
        },
        {
          label = "Treesitter Structural AST",
          desc = "folding, textobjects (af/if/ac/ic) & incremental select",
          pill = function()
            local on = state.get("lang.treesitter_ast") ~= false
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local val = state.toggle("lang.treesitter_ast")
            local ts = safe_req("charm.lang.treesitter")
            if ts and type(ts.refresh_all) == "function" then
              pcall(ts.refresh_all)
            end
            notify(val and "treesitter AST ON" or "treesitter AST OFF", "info")
          end,
        },
        {
          label = "Crayon Daemon Status",
          desc = "live status — press enter to refresh / restart",
          pill = function()
            local ok = crayon_ready()
            return ok and "[READY]" or "[MISSING]", ok and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            if not crayon_ready() then
              notify("crayon-nvim binary not found in $PATH", "warn")
              return
            end
            refresh_syntax_engines()
            notify("crayon highlights refreshed", "okay")
          end,
        },
        {
          label = "Treesitter Parsers Info",
          desc = "inspect installed parsers & active buffer tree",
          pill = function()
            return "[info]", "CharmPrimary"
          end,
          run = function()
            M.close()
            vim.schedule(function()
              local ts = safe_req("charm.lang.treesitter")
              if ts and type(ts.info) == "function" then
                ts.info()
              else
                notify("treesitter info unavailable", "warn")
              end
            end)
          end,
        },
      },
    },
    {
      id = "lsp",
      name = "LSP & Editing",
      icon = "󰒋",
      sub = "formatting, hints & diagnostics",
      items = {
        {
          label = "Format on Save",
          desc = "auto-format buffers via LSP or external formatter",
          pill = function()
            local on = state.get("edit.format_on_save") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local edit = safe_req("charm.core.edit")
            if edit and type(edit.toggle_format) == "function" then
              edit.toggle_format()
            else
              state.toggle("edit.format_on_save")
            end
          end,
        },
        {
          label = "LSP Inlay Hints",
          desc = "inline parameter & type annotations from LSP",
          pill = function()
            local on = state.get("lsp.inlay_hints") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local lsp = safe_req("charm.lang.lsp")
            if lsp and type(lsp.toggle_inlay_hints) == "function" then
              lsp.toggle_inlay_hints()
            else
              state.toggle("lsp.inlay_hints")
            end
          end,
        },
        {
          label = "LSP Diagnostics",
          desc = "show inline warnings, errors & sign indicators",
          pill = function()
            local on = state.get("lsp.diagnostics") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local lsp = safe_req("charm.lang.lsp")
            if lsp and type(lsp.toggle_diagnostics) == "function" then
              lsp.toggle_diagnostics()
            else
              state.toggle("lsp.diagnostics")
            end
          end,
        },
        {
          label = "LSP Clients Info",
          desc = "inspect attached language servers & capabilities",
          pill = function()
            local count = #vim.lsp.get_clients()
            return "[" .. count .. " active]", count > 0 and "CharmPrimary" or "CharmFaint"
          end,
          run = function()
            M.close()
            vim.schedule(function()
              local lsp = safe_req("charm.lang.lsp")
              if lsp and type(lsp.info) == "function" then
                lsp.info()
              end
            end)
          end,
        },
      },
    },
    {
      id = "git",
      name = "Git & Files",
      icon = "󰊢",
      sub = "blame, diffs & explorer",
      items = {
        {
          label = "Inline Git Blame (+ Hover)",
          desc = "show commit author & summary on current line",
          pill = function()
            local on = state.get("ui.blame") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local git = safe_req("charm.tools.git")
            if git and type(git.toggle_blame) == "function" then
              git.toggle_blame()
            else
              state.toggle("ui.blame")
            end
          end,
        },
        {
          label = "Diff Backend",
          desc = "cycle syntax-highlighted diff viewer engine",
          pill = function()
            local backend = state.get("git.diff_backend") or "crayon"
            return "[" .. backend .. "]", "CharmAccent"
          end,
          run = function()
            local cur = state.get("git.diff_backend") or "crayon"
            local next_val = cycle_value(cur, { "crayon", "twig" })
            state.set("git.diff_backend", next_val)
            notify("git diff backend: " .. next_val, "info")
          end,
        },
        {
          label = "Explorer Hidden Files",
          desc = "show dotfiles & ignored items in file tree",
          pill = function()
            local on = state.get("explorer.show_hidden") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local val = state.toggle("explorer.show_hidden")
            notify(val and "explorer hidden files ON" or "explorer hidden files OFF", "info")
          end,
        },
        {
          label = "Explorer Sidebar Width",
          desc = "cycle tree panel columns (28 → 34 → 42)",
          pill = function()
            local w = state.get("explorer.width") or 34
            return "[" .. tostring(w) .. " cols]", "CharmAccent"
          end,
          run = function()
            local cur = state.get("explorer.width") or 34
            local next_w = cycle_value(cur, { 28, 34, 42 })
            state.set("explorer.width", next_w)
            notify("explorer width: " .. next_w, "info")
          end,
        },
      },
    },
    {
      id = "ai",
      name = "AI & Tools",
      icon = "󰚩",
      sub = "crush, kitty graphics & terminal",
      items = {
        {
          label = "Crush Server / TUI",
          desc = "live status — press enter to toggle Crush panel",
          pill = function()
            local st = state.get("crush.status") or "off"
            local hl = st == "ready" and "CharmSuccess" or (st == "starting" and "CharmWarn" or "CharmFaint")
            return "[" .. st .. "]", hl
          end,
          run = function()
            M.close()
            vim.schedule(function()
              local crush = safe_req("charm.tools.crush")
              if crush and type(crush.toggle) == "function" then
                crush.toggle()
              end
            end)
          end,
        },
        {
          label = "Kitty Graphics Icons",
          desc = "high-DPI inline SVG/PNG protocol support",
          pill = function()
            local kitty = safe_req("charm.theme.kitty")
            local ok = kitty and type(kitty.supported) == "function" and kitty.supported() == true
            return ok and "[ON]" or "[FALLBACK]", ok and "CharmSuccess" or "CharmWarn"
          end,
          run = function()
            local kitty = safe_req("charm.theme.kitty")
            local ok = kitty and type(kitty.supported) == "function" and kitty.supported() == true
            notify(ok and "Kitty graphics protocol active" or "Using Nerd Font / Unicode fallback", "info")
          end,
        },
        {
          label = "Default Terminal Layout",
          desc = "cycle float → bottom → vertical",
          pill = function()
            local layout = state.get("terminal.default_layout") or "float"
            return "[" .. layout .. "]", "CharmAccent"
          end,
          run = function()
            local cur = state.get("terminal.default_layout") or "float"
            local next_val = cycle_value(cur, { "float", "bottom", "vertical" })
            state.set("terminal.default_layout", next_val)
            notify("default terminal layout: " .. next_val, "info")
          end,
        },
        {
          label = "Built-in Web Browser",
          desc = "open interactive headless browser panel",
          pill = function()
            return "[open]", "CharmPrimary"
          end,
          run = function()
            M.close()
            vim.schedule(function()
              local browser = safe_req("charm.tools.browser")
              if browser and type(browser.open) == "function" then
                browser.open()
              else
                notify("browser tool unavailable", "warn")
              end
            end)
          end,
        },
        {
          label = "Discord Rich Presence",
          desc = "native pure-Lua Discord IPC status broadcasting",
          pill = function()
            local on = state.get("presence.enabled") == true
            if not on then
              return "[OFF]", "CharmFaint"
            end
            local presence = safe_req("charm.tools.presence")
            if presence and type(presence.status) == "function" then
              local st = presence.status()
              if st.connected and st.username and st.username ~= "" then
                return "[ON · " .. st.username .. "]", "CharmSuccess"
              end
            end
            return "[ON]", "CharmSuccess"
          end,
          run = function()
            local presence = safe_req("charm.tools.presence")
            if presence and type(presence.toggle) == "function" then
              presence.toggle()
            else
              local val = state.toggle("presence.enabled")
              notify(val and "Discord presence ON" or "Discord presence OFF", "info")
            end
          end,
        },
        {
          label = "Presence Privacy Mode",
          desc = "hide filenames, workspace, branch & repo button",
          pill = function()
            local on = state.get("presence.privacy") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local presence = safe_req("charm.tools.presence")
            if presence and type(presence.toggle_privacy) == "function" then
              presence.toggle_privacy()
            else
              local val = state.toggle("presence.privacy")
              notify(val and "Presence privacy ON" or "Presence privacy OFF", "info")
            end
          end,
        },
        {
          label = "Presence Repo Button",
          desc = "attach clickable View Repository button from git origin",
          pill = function()
            local on = state.get("presence.show_repo") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local val = state.toggle("presence.show_repo")
            local presence = safe_req("charm.tools.presence")
            if presence and type(presence.update) == "function" then
              presence.update(true)
            end
            notify(val and "Presence repo button ON" or "Presence repo button OFF", "info")
          end,
        },
        {
          label = "Presence Cursor Position",
          desc = "show live line and column numbers in activity details",
          pill = function()
            local on = state.get("presence.show_line") == true
            return on and "[ON]" or "[OFF]", on and "CharmSuccess" or "CharmFaint"
          end,
          run = function()
            local val = state.toggle("presence.show_line")
            local presence = safe_req("charm.tools.presence")
            if presence and type(presence.update) == "function" then
              presence.update(true)
            end
            notify(val and "Presence cursor position ON" or "Presence cursor position OFF", "info")
          end,
        },
      },
    },
    {
      id = "system",
      name = "System & Health",
      icon = "󰓙",
      sub = "binaries, diagnostics & prefs",
      items = {
        health_bin_item("crayon-nvim", "ultra-fast syntax highlight daemon"),
        health_bin_item("twig", "terminal git diff & worktree TUI"),
        health_bin_item("crush", "Charm AI coding agent & server"),
        health_bin_item("rg", "ripgrep live search backend"),
        health_bin_item("fd", "fast file finder backend"),
        health_bin_item("dlv", "Go DAP debugger (Delve)"),
        health_bin_item("codelldb", "Rust / C / C++ DAP debugger"),
        health_bin_item("magick", "ImageMagick media preview converter"),
        health_bin_item("ffmpeg", "video thumbnail & media inspector"),
        health_bin_item("google-chrome", "headless browser rendering engine"),
        health_bin_item("bun", "JavaScript / TypeScript runtime"),
        {
          label = "Open Full Checkhealth",
          desc = "run :checkhealth charm in a split",
          pill = function()
            return "[run]", "CharmPrimary"
          end,
          run = function()
            M.close()
            vim.schedule(function()
              vim.cmd("checkhealth charm")
            end)
          end,
        },
        {
          label = "Reset Preferences to Defaults",
          desc = "restore prefs.json to factory defaults",
          pill = function()
            return "[reset]", "CharmWarn"
          end,
          run = function()
            local modal = safe_req("charm.ui.modal")
            if modal and type(modal.confirm) == "function" then
              modal.confirm({
                title = "Reset Preferences",
                message = "Reset all persisted Charm preferences in prefs.json to defaults?",
                yes = "Reset",
                no = "Cancel",
                danger = true,
                default = "no",
              }, function(yes)
                if yes then
                  if type(state.reset_prefs) == "function" then
                    state.reset_prefs()
                  end
                  apply_editor_win_opt("wrap", state.get("ui.wrap") == true)
                  apply_editor_win_opt("relativenumber", state.get("ui.relativenumber") == true)
                  refresh_syntax_engines()
                  notify("preferences reset to defaults", "okay")
                  if ui.open then
                    M._render()
                  end
                end
              end)
            else
              if type(state.reset_prefs) == "function" then
                state.reset_prefs()
              end
              notify("preferences reset to defaults", "okay")
            end
          end,
        },
      },
    },
  }
end

local categories = nil

local function active_cat()
  categories = categories or build_categories()
  ui.cat_idx = math.max(1, math.min(ui.cat_idx, #categories))
  return categories[ui.cat_idx]
end

local function visible_rows()
  -- Line 0: title, Line 1: spacer, Lines 2..(inner_h-3): rows, Line inner_h-2: spacer, Line inner_h-1: hints
  return math.max(1, ui.inner_h - 4)
end

local function clamp_right_cursor()
  local cat = active_cat()
  local n = #cat.items
  if n == 0 then
    ui.item_idx = 1
    ui.scroll = 1
    return
  end
  ui.item_idx = math.max(1, math.min(ui.item_idx, n))
  local vis = visible_rows()
  if ui.item_idx < ui.scroll then
    ui.scroll = ui.item_idx
  elseif ui.item_idx > ui.scroll + vis - 1 then
    ui.scroll = ui.item_idx - vis + 1
  end
  local max_scroll = math.max(1, n - vis + 1)
  ui.scroll = math.max(1, math.min(ui.scroll, max_scroll))
end

local function pane_winhl(focused)
  local base = float.winhl()
  if focused then
    return (base:gsub("FloatBorder:FloatBorder", "FloatBorder:CharmPrimary"))
  end
  return base
end

local function update_focus_styles()
  if ui.left_win and vim.api.nvim_win_is_valid(ui.left_win) then
    vim.wo[ui.left_win].winhighlight = pane_winhl(ui.pane == "left")
  end
  if ui.right_win and vim.api.nvim_win_is_valid(ui.right_win) then
    vim.wo[ui.right_win].winhighlight = pane_winhl(ui.pane == "right")
  end
end

local function ensure_blank_lines(buf, count)
  local lines = {}
  for i = 1, count do
    lines[i] = ""
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
end

local function render_left()
  if not ui.left_buf or not vim.api.nvim_buf_is_valid(ui.left_buf) then
    return
  end
  categories = categories or build_categories()
  ensure_blank_lines(ui.left_buf, ui.inner_h)
  vim.api.nvim_buf_clear_namespace(ui.left_buf, left_ns, 0, -1)

  local w = ui.left_w
  float.render_line_chunks(ui.left_buf, left_ns, 0, float.title("Settings", w), { priority = 100 })

  for i, cat in ipairs(categories) do
    local row0 = 1 + i -- row0 = 2..7
    if row0 >= ui.inner_h - 2 then
      break
    end
    local is_active = (i == ui.cat_idx)
    local count_str = tostring(#cat.items)
    local count_w = util.display_width(count_str)
    local icon = cat.icon or "•"
    local icon_w = util.display_width(icon)
    local rail = is_active and "▌" or " "

    -- Layout: rail(1) + sp(1) + icon + sp(1) + name + gap + count + sp(1)
    local max_name = math.max(4, w - 1 - 1 - icon_w - 1 - 1 - count_w - 1)
    local name = util.truncate(cat.name, max_name)
    local used = 1 + 1 + icon_w + 1 + util.display_width(name) + count_w + 1
    local gap = math.max(1, w - used)

    local chunks
    local line_hl = nil
    if is_active then
      line_hl = "CharmSelect"
      chunks = {
        { rail, "CharmPrimary" },
        { " " .. icon .. " ", "CharmSelect" },
        { name, "CharmSelect" },
        { string.rep(" ", gap), "CharmSelect" },
        { count_str .. " ", "CharmSelectMuted" },
      }
    else
      chunks = {
        { rail, "CharmFloat" },
        { " " .. icon .. " ", "CharmDim" },
        { name, "CharmFile" },
        { string.rep(" ", gap), "CharmFloat" },
        { count_str .. " ", "CharmFaint" },
      }
    end

    float.render_line_chunks(ui.left_buf, left_ns, row0, chunks, {
      priority = 110,
      line_hl_group = line_hl,
      hl_eol = true,
    })
  end

  local hint_chunks = float.hints({ { "tab", "pane" }, { "q", "close" } }, w)
  float.render_line_chunks(ui.left_buf, left_ns, ui.inner_h - 1, hint_chunks, { priority = 100 })
end

local function render_right()
  if not ui.right_buf or not vim.api.nvim_buf_is_valid(ui.right_buf) then
    return
  end
  local cat = active_cat()
  clamp_right_cursor()

  ensure_blank_lines(ui.right_buf, ui.inner_h)
  vim.api.nvim_buf_clear_namespace(ui.right_buf, right_ns, 0, -1)

  local w = ui.right_w
  float.render_line_chunks(ui.right_buf, right_ns, 0, float.title(cat.name, w, cat.sub), { priority = 100 })

  local vis = visible_rows()
  local total = #cat.items
  local has_sb = total > vis
  local sb_start, sb_end = float.scrollbar_thumb(total, vis, ui.scroll)
  local content_w = has_sb and (w - 1) or w

  for slot = 1, vis do
    local idx = ui.scroll + slot - 1
    local row0 = 1 + slot -- row0 = 2..(inner_h-3)
    local item = cat.items[idx]
    local sb_char = nil
    local sb_hl = "CharmSep"
    if has_sb then
      if sb_start and slot >= sb_start and slot <= sb_end then
        sb_char = "┃"
        sb_hl = "CharmPrimary"
      else
        sb_char = "│"
        sb_hl = "CharmSep"
      end
    end

    if item then
      local is_sel = (idx == ui.item_idx) and (ui.pane == "right")
      local pill_text, pill_hl = "", "CharmFaint"
      if type(item.pill) == "function" then
        local ok, t, h = pcall(item.pill)
        if ok and t then
          pill_text = tostring(t)
          pill_hl = h or "CharmAccent"
        end
      end

      local pill_w = util.display_width(pill_text)
      local rail = is_sel and "▌" or " "

      -- Layout: rail(1) + sp(1) + label + "  " + desc + gap + pill + sp(1) [+ sb(1)]
      local right_reserve = pill_w + 2
      local avail_left = math.max(8, content_w - 2 - right_reserve)

      local label = item.label or ""
      local desc = item.desc or ""
      local label_w = util.display_width(label)
      if label_w > avail_left then
        label = util.truncate(label, avail_left)
        label_w = util.display_width(label)
        desc = ""
      else
        local rem = avail_left - label_w - 2
        if rem >= 6 and desc ~= "" then
          desc = util.truncate(desc, rem)
        else
          desc = ""
        end
      end

      local desc_part = desc ~= "" and ("  " .. desc) or ""
      local used = 2 + label_w + util.display_width(desc_part) + pill_w + 1
      local gap = math.max(1, content_w - used)

      local chunks
      local line_hl = nil
      if is_sel then
        line_hl = "CharmSelect"
        chunks = {
          { rail, "CharmPrimary" },
          { " " .. label, "CharmSelect" },
          { desc_part, "CharmSelectMuted" },
          { string.rep(" ", gap), "CharmSelect" },
          { pill_text .. " ", "CharmSelect" },
        }
      else
        chunks = {
          { rail, "CharmFloat" },
          { " " .. label, "CharmFile" },
          { desc_part, "CharmFaint" },
          { string.rep(" ", gap), "CharmFloat" },
          { pill_text, pill_hl },
          { " ", "CharmFloat" },
        }
      end

      if sb_char then
        chunks[#chunks + 1] = { sb_char, sb_hl }
      end

      float.render_line_chunks(ui.right_buf, right_ns, row0, chunks, {
        priority = 110,
        line_hl_group = line_hl,
        hl_eol = true,
      })
    elseif sb_char then
      float.render_line_chunks(ui.right_buf, right_ns, row0, {
        { string.rep(" ", content_w), "CharmFloat" },
        { sb_char, sb_hl },
      }, { priority = 100 })
    end
  end

  local hint_chunks = float.hints({
    { "enter/spc", "toggle" },
    { "j/k", "move" },
    { "c-h/l", "pane" },
    { "q", "close" },
  }, w)
  float.render_line_chunks(ui.right_buf, right_ns, ui.inner_h - 1, hint_chunks, { priority = 100 })
end

function M._render()
  if not ui.open then
    return
  end
  update_focus_styles()
  render_left()
  render_right()
end

local function compute_geometry()
  local total_w = math.max(76, math.min(vim.o.columns - 4, math.floor(vim.o.columns * 0.86)))
  local total_h = math.max(18, math.min(vim.o.lines - 4, math.floor(vim.o.lines * 0.80)))
  -- Account for 2 border cols per pane (4 total) + 1 col gap between panes = 5
  local usable_w = math.max(66, total_w - 5)
  local left_w = math.max(22, math.min(34, math.floor(usable_w * 0.28)))
  local right_w = math.max(40, usable_w - left_w)
  local inner_h = math.max(14, total_h - 2)

  local full_w = left_w + right_w + 5
  local top_row = math.max(0, math.floor((vim.o.lines - (inner_h + 2)) / 2))
  local left_col = math.max(0, math.floor((vim.o.columns - full_w) / 2))
  local right_col = left_col + left_w + 3

  return {
    top_row = top_row,
    left_col = left_col,
    right_col = right_col,
    left_w = left_w,
    right_w = right_w,
    inner_h = inner_h,
  }
end

local function focus_pane(pane)
  ui.pane = pane
  local target = pane == "left" and ui.left_win or ui.right_win
  if target and vim.api.nvim_win_is_valid(target) then
    pcall(vim.api.nvim_set_current_win, target)
  end
  M._render()
end

local function select_category(idx)
  categories = categories or build_categories()
  if idx < 1 or idx > #categories then
    return
  end
  if ui.cat_idx ~= idx then
    ui.cat_idx = idx
    ui.item_idx = 1
    ui.scroll = 1
  end
  M._render()
end

local function move(delta)
  if ui.pane == "left" then
    categories = categories or build_categories()
    local next_idx = ui.cat_idx + delta
    if next_idx < 1 then
      next_idx = #categories
    elseif next_idx > #categories then
      next_idx = 1
    end
    select_category(next_idx)
  else
    local cat = active_cat()
    local n = #cat.items
    if n == 0 then
      return
    end
    local next_idx = ui.item_idx + delta
    if next_idx < 1 then
      next_idx = n
    elseif next_idx > n then
      next_idx = 1
    end
    ui.item_idx = next_idx
    M._render()
  end
end

local function activate()
  if ui.pane == "left" then
    focus_pane("right")
    return
  end
  local cat = active_cat()
  local item = cat.items[ui.item_idx]
  if item and type(item.run) == "function" then
    pcall(item.run)
    if ui.open then
      M._render()
    end
  end
end

local function handle_mouse(click)
  local pos = vim.fn.getmousepos()
  if not pos or not pos.winid or pos.winid == 0 then
    return
  end
  local line = pos.line or 0
  if pos.winid == ui.left_win then
    local idx = line - 2 -- line 3 (1-based) => row0=2 => cat 1
    categories = categories or build_categories()
    if idx >= 1 and idx <= #categories then
      if click then
        ui.pane = "left"
        select_category(idx)
        focus_pane("right")
      else
        if ui.pane ~= "left" or ui.cat_idx ~= idx then
          ui.pane = "left"
          select_category(idx)
        end
      end
    elseif click then
      focus_pane("left")
    end
  elseif pos.winid == ui.right_win then
    local slot = line - 2 -- line 3 (1-based) => row0=2 => slot 1
    local vis = visible_rows()
    local cat = active_cat()
    if slot >= 1 and slot <= vis then
      local idx = ui.scroll + slot - 1
      if idx >= 1 and idx <= #cat.items then
        if click then
          ui.pane = "right"
          ui.item_idx = idx
          if ui.right_win and vim.api.nvim_win_is_valid(ui.right_win) then
            pcall(vim.api.nvim_set_current_win, ui.right_win)
          end
          M._render()
          activate()
        else
          if ui.pane ~= "right" or ui.item_idx ~= idx then
            ui.pane = "right"
            ui.item_idx = idx
            M._render()
          end
        end
      end
    elseif click then
      focus_pane("right")
    end
  end
end

local function bind_keys(buf)
  local map = function(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true })
  end

  map("q", M.close)
  map("<Esc>", M.close)

  map("j", function()
    move(1)
  end)
  map("<Down>", function()
    move(1)
  end)
  map("k", function()
    move(-1)
  end)
  map("<Up>", function()
    move(-1)
  end)

  map("gg", function()
    if ui.pane == "left" then
      select_category(1)
    else
      ui.item_idx = 1
      ui.scroll = 1
      M._render()
    end
  end)
  map("G", function()
    if ui.pane == "left" then
      categories = categories or build_categories()
      select_category(#categories)
    else
      local cat = active_cat()
      ui.item_idx = math.max(1, #cat.items)
      M._render()
    end
  end)

  map("<CR>", activate)
  map("<Space>", activate)

  local function toggle_pane()
    focus_pane(ui.pane == "left" and "right" or "left")
  end
  map("<Tab>", toggle_pane)
  map("<S-Tab>", toggle_pane)
  map("<C-h>", function()
    focus_pane("left")
  end)
  map("h", function()
    focus_pane("left")
  end)
  map("<C-l>", function()
    focus_pane("right")
  end)
  map("l", function()
    focus_pane("right")
  end)

  -- Prevent escaping modal via vertical window navigation
  map("<C-j>", "<Nop>")
  map("<C-k>", "<Nop>")

  -- Quick category jumps 1..6
  for i = 1, 6 do
    map(tostring(i), function()
      select_category(i)
      focus_pane("right")
    end)
  end

  local function scroll_pane(pane, delta)
    if pane == "left" then
      categories = categories or build_categories()
      local n = #categories
      if n == 0 then
        return
      end
      local next_idx = math.max(1, math.min(n, ui.cat_idx + delta))
      if next_idx ~= ui.cat_idx then
        select_category(next_idx)
      end
    else
      local cat = active_cat()
      local n = #cat.items
      if n == 0 then
        return
      end
      local vis = visible_rows()
      local max_scroll = math.max(1, n - vis + 1)
      ui.item_idx = math.max(1, math.min(n, ui.item_idx + delta))
      ui.scroll = math.max(1, math.min(max_scroll, ui.scroll + delta))
      M._render()
    end
  end

  local function target_wheel_pane()
    local pos = vim.fn.getmousepos()
    if pos and pos.winid == ui.left_win then
      return "left"
    elseif pos and pos.winid == ui.right_win then
      return "right"
    end
    return ui.pane
  end

  -- Fast paging & wheel scroll across both panes
  map("<PageDown>", function()
    local step = ui.pane == "left" and 3 or math.max(1, visible_rows() - 1)
    scroll_pane(ui.pane, step)
  end)
  map("<PageUp>", function()
    local step = ui.pane == "left" and 3 or math.max(1, visible_rows() - 1)
    scroll_pane(ui.pane, -step)
  end)
  map("<ScrollWheelDown>", function()
    local pane = target_wheel_pane()
    scroll_pane(pane, pane == "left" and 1 or 3)
  end)
  map("<ScrollWheelUp>", function()
    local pane = target_wheel_pane()
    scroll_pane(pane, pane == "left" and -1 or -3)
  end)

  -- Mouse hover + click across both panes
  map("<MouseMove>", function()
    handle_mouse(false)
  end)
  map("<LeftMouse>", function()
    handle_mouse(true)
  end)
end

local function create_pane_buf(ft)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = ft
  vim.bo[buf].modifiable = false
  return buf
end

local function configure_pane_win(win, focused)
  vim.wo[win].winhighlight = pane_winhl(focused)
  vim.wo[win].wrap = false
  vim.wo[win].cursorline = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].sidescrolloff = 0
  vim.wo[win].scrolloff = 0
end

function M.close()
  if ui.closing then
    return
  end
  ui.closing = true
  ui.open = false

  vim.api.nvim_clear_autocmds({ group = augroup })

  if ui.unsub then
    pcall(ui.unsub)
    ui.unsub = nil
  end

  local lwin, rwin, prev = ui.left_win, ui.right_win, ui.prev_win
  ui.left_win = nil
  ui.right_win = nil
  ui.left_buf = nil
  ui.right_buf = nil
  ui.prev_win = nil

  if rwin and vim.api.nvim_win_is_valid(rwin) then
    pcall(vim.api.nvim_win_close, rwin, true)
  end
  if lwin and vim.api.nvim_win_is_valid(lwin) then
    pcall(vim.api.nvim_win_close, lwin, true)
  end

  if ui.scrim_active then
    ui.scrim_active = false
    float.scrim_pop()
  end

  if prev and vim.api.nvim_win_is_valid(prev) then
    pcall(vim.api.nvim_set_current_win, prev)
  end

  ui.closing = false
end

function M.open(category)
  if not util.has_ui() then
    return
  end

  if ui.open then
    M.close()
  end

  categories = build_categories()
  ui.cat_idx = 1
  if type(category) == "string" and category ~= "" then
    local needle = category:lower()
    for i, cat in ipairs(categories) do
      if cat.id == needle or cat.name:lower():find(needle, 1, true) then
        ui.cat_idx = i
        break
      end
    end
  elseif type(category) == "number" and category >= 1 and category <= #categories then
    ui.cat_idx = category
  end

  ui.item_idx = 1
  ui.scroll = 1
  ui.pane = "right"
  ui.prev_win = vim.api.nvim_get_current_win()

  local g = compute_geometry()
  ui.left_w = g.left_w
  ui.right_w = g.right_w
  ui.inner_h = g.inner_h

  float.scrim_push()
  ui.scrim_active = true

  ui.left_buf = create_pane_buf("charm_settings_left")
  ui.right_buf = create_pane_buf("charm_settings_right")

  local ok_l, lwin = pcall(vim.api.nvim_open_win, ui.left_buf, false, {
    relative = "editor",
    row = g.top_row,
    col = g.left_col,
    width = g.left_w,
    height = g.inner_h,
    style = "minimal",
    border = "rounded",
    zindex = 60,
    focusable = true,
  })
  if not ok_l then
    M.close()
    return
  end
  ui.left_win = lwin
  configure_pane_win(lwin, false)

  local ok_r, rwin = pcall(vim.api.nvim_open_win, ui.right_buf, true, {
    relative = "editor",
    row = g.top_row,
    col = g.right_col,
    width = g.right_w,
    height = g.inner_h,
    style = "minimal",
    border = "rounded",
    zindex = 60,
    focusable = true,
  })
  if not ok_r then
    M.close()
    return
  end
  ui.right_win = rwin
  configure_pane_win(rwin, true)

  ui.open = true

  bind_keys(ui.left_buf)
  bind_keys(ui.right_buf)

  vim.api.nvim_clear_autocmds({ group = augroup })

  vim.api.nvim_create_autocmd("WinClosed", {
    group = augroup,
    pattern = { tostring(lwin), tostring(rwin) },
    callback = function()
      if ui.open and not ui.closing then
        vim.schedule(M.close)
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinEnter", {
    group = augroup,
    callback = function()
      if not ui.open or ui.closing then
        return
      end
      local cur = vim.api.nvim_get_current_win()
      if cur == ui.left_win then
        ui.pane = "left"
        M._render()
      elseif cur == ui.right_win then
        ui.pane = "right"
        M._render()
      end
    end,
  })

  vim.api.nvim_create_autocmd("ColorScheme", {
    group = augroup,
    callback = function()
      if ui.open then
        M._render()
      end
    end,
  })

  vim.api.nvim_create_autocmd("VimResized", {
    group = augroup,
    callback = function()
      if not ui.open then
        return
      end
      local ng = compute_geometry()
      ui.left_w = ng.left_w
      ui.right_w = ng.right_w
      ui.inner_h = ng.inner_h
      if ui.left_win and vim.api.nvim_win_is_valid(ui.left_win) then
        pcall(vim.api.nvim_win_set_config, ui.left_win, {
          relative = "editor",
          row = ng.top_row,
          col = ng.left_col,
          width = ng.left_w,
          height = ng.inner_h,
        })
      end
      if ui.right_win and vim.api.nvim_win_is_valid(ui.right_win) then
        pcall(vim.api.nvim_win_set_config, ui.right_win, {
          relative = "editor",
          row = ng.top_row,
          col = ng.right_col,
          width = ng.right_w,
          height = ng.inner_h,
        })
      end
      M._render()
    end,
  })

  ui.unsub = state.on("*", function()
    if ui.open then
      vim.schedule(M._render)
    end
  end)

  M._render()
end

return M
