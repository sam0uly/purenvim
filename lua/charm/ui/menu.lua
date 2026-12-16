local float = require("charm.ui.float")
local state = require("charm.core.state")
local util = require("charm.core.util")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_context_menu")
local augroup = vim.api.nvim_create_augroup("charm_context_menu", { clear = true })

local active = nil
local closing = false

local function safe_require(name)
  local ok, mod = pcall(require, name)
  if ok then
    return mod
  end
  return nil
end

local function notify_warn(msg)
  local notify = safe_require("charm.ui.notify")
  if notify and notify.warn then
    notify.warn(msg)
  else
    vim.notify(msg, vim.log.levels.WARN)
  end
end

local function badge_bool(val)
  return val and "[ON]" or "[OFF]"
end

local function is_visual_mode(mode)
  if not mode or mode == "" then
    return false
  end
  local ch = mode:sub(1, 1)
  return ch == "v" or ch == "V" or ch == "\22"
end

local function capture_visual_selection(buf, mode)
  local p1 = vim.fn.getpos("v")
  local p2 = vim.fn.getpos(".")
  if not p1 or not p2 or p1[2] == 0 or p2[2] == 0 then
    return nil
  end

  local sline, scol = p1[2], p1[3]
  local eline, ecol = p2[2], p2[3]
  if sline > eline or (sline == eline and scol > ecol) then
    sline, scol, eline, ecol = eline, ecol, sline, scol
  end

  local lines = vim.api.nvim_buf_get_lines(buf, sline - 1, eline, false)
  local text = ""
  if #lines > 0 then
    if mode == "V" then
      text = table.concat(lines, "\n")
    elseif #lines == 1 then
      text = lines[1]:sub(scol, ecol)
    else
      local copy = vim.deepcopy(lines)
      copy[1] = copy[1]:sub(scol)
      copy[#copy] = copy[#copy]:sub(1, ecol)
      text = table.concat(copy, "\n")
    end
  end

  return {
    mode = mode,
    start_pos = { 0, sline, scol, 0 },
    end_pos = { 0, eline, ecol, 0 },
    sline = sline,
    scol = math.max(0, scol - 1),
    eline = eline,
    ecol = math.max(0, ecol - 1),
    text = text,
  }
end

local function restore_visual_marks(sel)
  if not sel then
    return
  end
  pcall(vim.fn.setpos, "'<", sel.start_pos)
  pcall(vim.fn.setpos, "'>", sel.end_pos)
end

local function feed_normal(keys, mode)
  local tc = vim.api.nvim_replace_termcodes(keys, true, false, true)
  vim.api.nvim_feedkeys(tc, mode or "m", false)
end

local function explorer_action(ctx, key)
  return function()
    if ctx.win and vim.api.nvim_win_is_valid(ctx.win) then
      pcall(vim.api.nvim_set_current_win, ctx.win)
      if ctx.lnum and ctx.lnum > 0 then
        local lc = vim.api.nvim_buf_line_count(ctx.buf)
        pcall(vim.api.nvim_win_set_cursor, ctx.win, { math.min(ctx.lnum, lc), 0 })
      end
      feed_normal(key, "m")
    end
  end
end

local function build_explorer_items(ctx)
  local hidden = state.get("explorer.show_hidden") == true
  return "Explorer", {
    { kind = "section", label = "Open" },
    { kind = "item", label = "Open", badge = "enter", run = explorer_action(ctx, "<CR>") },
    { kind = "item", label = "Open Vertical Split", badge = "v", run = explorer_action(ctx, "v") },
    { kind = "item", label = "Open Horizontal Split", badge = "s", run = explorer_action(ctx, "s") },
    { kind = "section", label = "File Operations" },
    { kind = "item", label = "New File / Folder", badge = "a", run = explorer_action(ctx, "a") },
    { kind = "item", label = "Rename", badge = "r", run = explorer_action(ctx, "r") },
    { kind = "item", label = "Delete", badge = "d", run = explorer_action(ctx, "d") },
    { kind = "item", label = "Copy Path", badge = "c", run = explorer_action(ctx, "c") },
    { kind = "section", label = "Tree" },
    { kind = "item", label = "Toggle Hidden Files", badge = badge_bool(hidden), toggle = hidden, run = explorer_action(ctx, "H") },
    { kind = "item", label = "Refresh Tree", badge = "R", run = explorer_action(ctx, "R") },
  }
end

local function build_visual_items(ctx)
  local sel = ctx.selection
  return "Selection", {
    { kind = "section", label = "Crush AI" },
    {
      kind = "item",
      label = "Send Selection to Crush",
      badge = "<leader>as",
      run = function()
        restore_visual_marks(sel)
        local crush = safe_require("charm.tools.crush")
        if crush and crush.send_selection then
          crush.send_selection()
        else
          notify_warn("Crush module unavailable")
        end
      end,
    },
    { kind = "section", label = "Edit" },
    {
      kind = "item",
      label = "Comment Selection",
      badge = "gc",
      run = function()
        restore_visual_marks(sel)
        feed_normal("gvgc", "m")
      end,
    },
    {
      kind = "item",
      label = "Format Selection",
      badge = "<leader>cf",
      run = function()
        restore_visual_marks(sel)
        local clients = vim.lsp.get_clients({ bufnr = ctx.buf })
        local has_range_fmt = false
        for _, client in ipairs(clients) do
          if client.supports_method and client:supports_method("textDocument/rangeFormatting") then
            has_range_fmt = true
            break
          end
        end
        if has_range_fmt and sel then
          vim.lsp.buf.format({
            bufnr = ctx.buf,
            async = true,
            range = {
              start = { sel.sline, sel.scol },
              ["end"] = { sel.eline, sel.ecol },
            },
          })
        else
          local edit = safe_require("charm.core.edit")
          if edit and edit.format then
            edit.format(ctx.buf)
          end
        end
      end,
    },
    {
      kind = "item",
      label = "Grep Selection",
      badge = "<leader>sg",
      run = function()
        local picker = safe_require("charm.ui.picker")
        if not picker or not picker.grep then
          return
        end
        local query = ""
        if sel and sel.text and sel.text ~= "" then
          query = vim.trim((sel.text:gsub("[\r\n]+.*", "")))
        end
        picker.grep(query)
      end,
    },
    { kind = "section", label = "Clipboard" },
    {
      kind = "item",
      label = "Yank to Clipboard",
      badge = '"+y',
      run = function()
        restore_visual_marks(sel)
        feed_normal('gv"+y', "n")
      end,
    },
    {
      kind = "item",
      label = "Cut",
      badge = '"+d',
      run = function()
        restore_visual_marks(sel)
        feed_normal('gv"+d', "n")
      end,
    },
  }
end

local function build_dashboard_items()
  return "Dashboard", {
    { kind = "section", label = "Navigate" },
    {
      kind = "item",
      label = "Find Files",
      badge = "<leader>ff",
      run = function()
        local picker = safe_require("charm.ui.picker")
        if picker and picker.files then
          picker.files()
        end
      end,
    },
    {
      kind = "item",
      label = "Live Grep",
      badge = "<leader>fg",
      run = function()
        local picker = safe_require("charm.ui.picker")
        if picker and picker.grep then
          picker.grep()
        end
      end,
    },
    {
      kind = "item",
      label = "Recent Files",
      badge = "<leader>fr",
      run = function()
        local picker = safe_require("charm.ui.picker")
        if picker and picker.recent then
          picker.recent()
        end
      end,
    },
    {
      kind = "item",
      label = "Restore Session",
      badge = "<leader>qs",
      run = function()
        local session = safe_require("charm.core.session")
        if session and session.restore then
          session.restore()
        end
      end,
    },
    {
      kind = "item",
      label = "Projects",
      badge = "<leader>fp",
      run = function()
        local picker = safe_require("charm.ui.picker")
        if picker and picker.projects then
          picker.projects()
        end
      end,
    },
    { kind = "section", label = "Workspace" },
    {
      kind = "item",
      label = "Toggle File Tree",
      badge = "<leader>e",
      run = function()
        local explorer = safe_require("charm.ui.explorer")
        if explorer and explorer.toggle then
          explorer.toggle()
        end
      end,
    },
    {
      kind = "item",
      label = "Git",
      badge = "<leader>gg",
      run = function()
        local forge = safe_require("charm.tools.forge")
        if forge and forge.open then
          forge.open()
        end
      end,
    },
    {
      kind = "item",
      label = "Toggle Theme",
      badge = "<leader>ut",
      run = function()
        local theme = safe_require("charm.theme.theme")
        if theme and theme.toggle then
          theme.toggle()
        end
      end,
    },
  }
end

local function build_code_items(ctx)
  local items = {}
  local function add(entry)
    items[#items + 1] = entry
  end

  -- 1. LSP section (only when buffer has attached LSP clients)
  local lsp_clients = vim.lsp.get_clients({ bufnr = ctx.buf })
  if #lsp_clients > 0 then
    add({ kind = "section", label = "LSP" })
    add({
      kind = "item",
      label = "Go to Definition",
      badge = "gd",
      run = function()
        vim.lsp.buf.definition()
      end,
    })
    add({
      kind = "item",
      label = "References",
      badge = "gr",
      run = function()
        local lsp = safe_require("charm.lang.lsp")
        if lsp and lsp.references then
          lsp.references()
        else
          vim.lsp.buf.references()
        end
      end,
    })
    add({
      kind = "item",
      label = "Hover Documentation",
      badge = "K",
      run = function()
        vim.lsp.buf.hover()
      end,
    })
    add({
      kind = "item",
      label = "Code Action",
      badge = "<leader>ca",
      run = function()
        vim.lsp.buf.code_action()
      end,
    })
    add({
      kind = "item",
      label = "Rename Symbol",
      badge = "<leader>cr",
      run = function()
        vim.lsp.buf.rename()
      end,
    })
    add({
      kind = "item",
      label = "Format Buffer",
      badge = "<leader>cf",
      run = function()
        local edit = safe_require("charm.core.edit")
        if edit and edit.format then
          edit.format(ctx.buf)
        else
          vim.lsp.buf.format({ bufnr = ctx.buf, async = true })
        end
      end,
    })
  end

  -- 2. Debug section
  local dap = safe_require("charm.lang.dap")
  local has_bp = false
  if dap and type(dap.has_breakpoint) == "function" then
    local ok, res = pcall(dap.has_breakpoint, ctx.buf, ctx.lnum)
    has_bp = ok and res == true
  end

  add({ kind = "section", label = "Debug" })
  add({
    kind = "item",
    label = "Toggle Breakpoint",
    badge = has_bp and "● [SET]" or "F9",
    toggle = has_bp or nil,
    run = function()
      local mod = safe_require("charm.lang.dap")
      if mod and mod.toggle_breakpoint then
        mod.toggle_breakpoint()
      else
        notify_warn("Debug module (charm.dap) unavailable")
      end
    end,
  })
  add({
    kind = "item",
    label = "Conditional Breakpoint",
    badge = "<leader>dB",
    run = function()
      local mod = safe_require("charm.lang.dap")
      if mod and mod.conditional_breakpoint then
        mod.conditional_breakpoint()
      elseif mod and mod.set_conditional_breakpoint then
        mod.set_conditional_breakpoint()
      else
        notify_warn("Debug module (charm.dap) unavailable")
      end
    end,
  })
  add({
    kind = "item",
    label = "Start / Continue Debug",
    badge = "F5",
    run = function()
      local mod = safe_require("charm.lang.dap")
      if mod and mod.continue then
        mod.continue()
      else
        notify_warn("Debug module (charm.dap) unavailable")
      end
    end,
  })
  add({
    kind = "item",
    label = "Toggle Debug UI",
    badge = "<leader>du",
    run = function()
      local mod = safe_require("charm.lang.dap")
      if mod and mod.toggle_ui then
        mod.toggle_ui()
      elseif mod and mod.ui_toggle then
        mod.ui_toggle()
      else
        notify_warn("Debug module (charm.dap) unavailable")
      end
    end,
  })

  -- 3. Git section (only when inside a git repo)
  local git = safe_require("charm.tools.git")
  if git and git.root and git.root() ~= nil then
    add({ kind = "section", label = "Git" })
    add({
      kind = "item",
      label = "Preview Hunk",
      badge = "<leader>gp",
      run = function()
        git.preview_hunk()
      end,
    })
    add({
      kind = "item",
      label = "Stage Hunk",
      badge = "<leader>gs",
      run = function()
        git.stage_hunk()
      end,
    })
    add({
      kind = "item",
      label = "Reset Hunk",
      badge = "<leader>gr",
      run = function()
        git.reset_hunk()
      end,
    })
    add({
      kind = "item",
      label = "Blame Line",
      badge = "<leader>gb",
      run = function()
        git.blame_line()
      end,
    })
    add({
      kind = "item",
      label = "Git",
      badge = "<leader>gg",
      run = function()
        local forge = safe_require("charm.tools.forge")
        if forge and forge.open then
          forge.open()
        end
      end,
    })
  end

  -- 4. Crush AI section
  add({ kind = "section", label = "Crush AI" })
  add({
    kind = "item",
    label = "Send File to Crush",
    badge = "<leader>af",
    run = function()
      local crush = safe_require("charm.tools.crush")
      if crush and crush.send_file then
        crush.send_file()
      end
    end,
  })
  add({
    kind = "item",
    label = "Ask Crush Prompt",
    badge = "<leader>ap",
    run = function()
      local crush = safe_require("charm.tools.crush")
      if crush and crush.prompt then
        crush.prompt()
      end
    end,
  })
  add({
    kind = "item",
    label = "Toggle Crush Panel",
    badge = "<leader>aa",
    run = function()
      local crush = safe_require("charm.tools.crush")
      if crush and crush.toggle then
        crush.toggle()
      end
    end,
  })

  -- 5. Markdown section (only when filetype == "markdown")
  if ctx.ft == "markdown" then
    local glamour_on = state.get("ui.glamour") == true
    add({ kind = "section", label = "Markdown" })
    add({
      kind = "item",
      label = "Read in Glow",
      badge = "<leader>mr",
      run = function()
        local glow = safe_require("charm.tools.glow")
        if glow and glow.read then
          glow.read(ctx.buf)
        end
      end,
    })
    add({
      kind = "item",
      label = "Toggle Inline Glamour",
      badge = badge_bool(glamour_on),
      toggle = glamour_on,
      run = function()
        local glow = safe_require("charm.tools.glow")
        if glow and glow.toggle then
          glow.toggle()
        end
      end,
    })
  end

  -- 6. Stateful Toggles section
  local fmt_on = state.get("edit.format_on_save") == true
  local inlay_on = state.get("lsp.inlay_hints") == true
  local blame_on = state.get("ui.blame") == true
  local diag_on = state.get("lsp.diagnostics") ~= false
  local wrap_on = state.get("ui.wrap") == true

  add({ kind = "section", label = "Toggles" })
  add({
    kind = "item",
    label = "Format on Save",
    badge = badge_bool(fmt_on),
    toggle = fmt_on,
    run = function()
      local edit = safe_require("charm.core.edit")
      if edit and edit.toggle_format then
        edit.toggle_format()
      else
        state.toggle("edit.format_on_save")
      end
    end,
  })
  add({
    kind = "item",
    label = "Inlay Hints",
    badge = badge_bool(inlay_on),
    toggle = inlay_on,
    run = function()
      local lsp = safe_require("charm.lang.lsp")
      if lsp and lsp.toggle_inlay_hints then
        lsp.toggle_inlay_hints()
      else
        state.toggle("lsp.inlay_hints")
      end
    end,
  })
  add({
    kind = "item",
    label = "Inline Blame",
    badge = badge_bool(blame_on),
    toggle = blame_on,
    run = function()
      local g = safe_require("charm.tools.git")
      if g and g.toggle_blame then
        g.toggle_blame()
      else
        state.toggle("ui.blame")
      end
    end,
  })
  add({
    kind = "item",
    label = "Diagnostics",
    badge = badge_bool(diag_on),
    toggle = diag_on,
    run = function()
      local lsp = safe_require("charm.lang.lsp")
      if lsp and lsp.toggle_diagnostics then
        lsp.toggle_diagnostics()
      else
        state.toggle("lsp.diagnostics")
      end
    end,
  })
  add({
    kind = "item",
    label = "Line Wrap",
    badge = badge_bool(wrap_on),
    toggle = wrap_on,
    run = function()
      local next_val = state.toggle("ui.wrap")
      if ctx.win and vim.api.nvim_win_is_valid(ctx.win) then
        vim.wo[ctx.win].wrap = next_val
      end
    end,
  })

  -- 7. Window / Buffer section
  add({ kind = "section", label = "Window / Buffer" })
  add({
    kind = "item",
    label = "Split Vertical",
    badge = "<C-w>v",
    run = function()
      vim.cmd("vsplit")
    end,
  })
  add({
    kind = "item",
    label = "Split Horizontal",
    badge = "<C-w>s",
    run = function()
      vim.cmd("split")
    end,
  })
  add({
    kind = "item",
    label = "Close Buffer",
    badge = "<leader>bd",
    run = function()
      local edit = safe_require("charm.core.edit")
      if edit and edit.close then
        edit.close()
      else
        pcall(vim.cmd, "bdelete")
      end
    end,
  })

  return "Context", items
end

local function build_menu(ctx)
  if ctx.ft == "charm_explorer" then
    return build_explorer_items(ctx)
  end
  if ctx.visual then
    return build_visual_items(ctx)
  end
  if ctx.ft == "charm_dash" then
    return build_dashboard_items()
  end
  return build_code_items(ctx)
end

local function compute_width(title, items)
  local min_w = math.max(38, util.display_width(title) + 12)
  local w = min_w
  for _, item in ipairs(items) do
    if item.kind == "section" then
      w = math.max(w, util.display_width(item.label) + 8)
    elseif item.kind == "item" then
      local lw = util.display_width(item.label)
      local bw = item.badge and util.display_width(item.badge) or 0
      local row_w = 1 + lw + (bw > 0 and (3 + bw) or 0) + 1
      w = math.max(w, row_w)
    end
  end
  return math.min(w, math.max(30, vim.o.columns - 6))
end

local function format_row(label, badge, width)
  local b = badge or ""
  local bw = util.display_width(b)
  local max_label = math.max(4, width - 2 - (bw > 0 and (bw + 2) or 0))
  local lbl = util.truncate(label, max_label)
  local lw = util.display_width(lbl)
  local gap = math.max(1, width - 2 - lw - bw)
  return " " .. lbl .. string.rep(" ", gap) .. b .. " ", lw, bw, gap
end

local function paint(st)
  if not st or not st.buf or not vim.api.nvim_buf_is_valid(st.buf) then
    return
  end

  vim.api.nvim_buf_clear_namespace(st.buf, ns, 0, -1)

  -- Real line 0: Crush gradient title
  vim.api.nvim_buf_set_extmark(st.buf, ns, 0, 0, {
    virt_text = float.title(st.title, st.width),
    virt_text_pos = "overlay",
    priority = 120,
  })

  -- Rows (1-based buffer lines 2 .. #st.items + 1)
  for idx, item in ipairs(st.items) do
    local lnum0 = idx -- 0-based line index (line 0 is title, so item 1 is line 1)
    if item.kind == "section" then
      local prefix = " " .. item.label .. " "
      local prefix_bytes = #prefix
      local line_text = vim.api.nvim_buf_get_lines(st.buf, lnum0, lnum0 + 1, false)[1] or ""
      vim.api.nvim_buf_set_extmark(st.buf, ns, lnum0, 0, {
        end_col = math.min(prefix_bytes, #line_text),
        hl_group = "CharmSection",
        priority = 110,
      })
      if prefix_bytes < #line_text then
        vim.api.nvim_buf_set_extmark(st.buf, ns, lnum0, prefix_bytes, {
          end_col = #line_text,
          hl_group = "CharmSep",
          priority = 110,
        })
      end
    elseif item.kind == "item" then
      local line_text = vim.api.nvim_buf_get_lines(st.buf, lnum0, lnum0 + 1, false)[1] or ""
      if idx == st.selected then
        vim.api.nvim_buf_set_extmark(st.buf, ns, lnum0, 0, {
          end_row = lnum0 + 1,
          end_col = 0,
          hl_group = "CharmSelect",
          hl_eol = true,
          priority = 130,
        })
      else
        local b = item.badge or ""
        local b_bytes = #b
        local badge_start = b_bytes > 0 and (#line_text - b_bytes - 1) or #line_text
        vim.api.nvim_buf_set_extmark(st.buf, ns, lnum0, 0, {
          end_col = math.max(0, math.min(badge_start, #line_text)),
          hl_group = "CharmFile",
          priority = 110,
        })
        if b_bytes > 0 and badge_start >= 0 and badge_start < #line_text then
          local badge_hl = "CharmDim"
          if item.toggle == true then
            badge_hl = "CharmOk"
          elseif item.toggle == false then
            badge_hl = "CharmDim"
          end
          vim.api.nvim_buf_set_extmark(st.buf, ns, lnum0, badge_start, {
            end_col = math.min(badge_start + b_bytes, #line_text),
            hl_group = badge_hl,
            priority = 115,
          })
        end
      end
    end
  end

  -- Real last line: Crush bottom hints
  local last_lnum0 = #st.items + 1
  vim.api.nvim_buf_set_extmark(st.buf, ns, last_lnum0, 0, {
    virt_text = float.hints({
      { "enter", "run" },
      { "esc", "close" },
      { "click", "select" },
    }, st.width),
    virt_text_pos = "overlay",
    priority = 120,
  })
end

local function select_index(st, idx)
  if not st or not idx or not st.items[idx] or st.items[idx].kind ~= "item" then
    return
  end
  st.selected = idx
  if st.win and vim.api.nvim_win_is_valid(st.win) then
    pcall(vim.api.nvim_win_set_cursor, st.win, { idx + 1, 0 })
  end
  paint(st)
end

local function move_selection(st, delta)
  if not st or #st.selectable == 0 then
    return
  end
  local pos = 1
  for i, idx in ipairs(st.selectable) do
    if idx == st.selected then
      pos = i
      break
    end
  end
  local next_pos = ((pos - 1 + delta) % #st.selectable) + 1
  select_index(st, st.selectable[next_pos])
end

local function nearest_selectable(st, lnum1)
  if not st or #st.selectable == 0 then
    return nil
  end
  local target_idx = lnum1 - 1
  if st.items[target_idx] and st.items[target_idx].kind == "item" then
    return target_idx
  end
  local best = st.selectable[1]
  local best_dist = math.abs(best - target_idx)
  for _, idx in ipairs(st.selectable) do
    local d = math.abs(idx - target_idx)
    if d < best_dist then
      best = idx
      best_dist = d
    end
  end
  return best
end

function M.close(opts)
  opts = opts or {}
  if closing or not active then
    return
  end
  closing = true
  local st = active
  active = nil

  pcall(vim.api.nvim_clear_autocmds, { group = augroup })
  float.close(st.win)
  if st.buf and vim.api.nvim_buf_is_valid(st.buf) then
    pcall(vim.api.nvim_buf_delete, st.buf, { force = true })
  end

  if opts.restore_focus ~= false and st.ctx and st.ctx.win and vim.api.nvim_win_is_valid(st.ctx.win) then
    pcall(vim.api.nvim_set_current_win, st.ctx.win)
  end
  closing = false
end

local function run_selected(st, idx)
  if not st then
    return
  end
  local target_idx = idx or st.selected
  local item = target_idx and st.items[target_idx]
  if not item or item.kind ~= "item" or type(item.run) ~= "function" then
    return
  end

  local target_win = st.ctx and st.ctx.win
  M.close({ restore_focus = true })

  vim.schedule(function()
    if target_win and vim.api.nvim_win_is_valid(target_win) then
      pcall(vim.api.nvim_set_current_win, target_win)
    end
    local ok, err = pcall(item.run)
    if not ok and err then
      notify_warn("Menu action failed: " .. tostring(err))
    end
  end)
end

local function compute_anchor(width, height, mouse_pos)
  local outer_w = width + 2
  local outer_h = height + 2
  local usable_h = math.max(4, vim.o.lines - vim.o.cmdheight - 1)
  local max_row = math.max(0, usable_h - outer_h)
  local max_col = math.max(0, vim.o.columns - outer_w)

  if not mouse_pos then
    local row, col = float.place(width, height)
    return math.max(0, math.min(row, max_row)), math.max(0, math.min(col, max_col))
  end

  -- mouse_pos.screenrow / screencol are 1-based; nvim_open_win expects 0-based
  local row = mouse_pos.screenrow
  local col = math.max(0, mouse_pos.screencol - 1)

  if row + outer_h > usable_h then
    local flipped = mouse_pos.screenrow - outer_h - 1
    if flipped >= 0 then
      row = flipped
    else
      row = max_row
    end
  end

  row = math.max(0, math.min(row, max_row))
  col = math.max(0, math.min(col, max_col))
  return row, col
end

function M.open(opts)
  opts = opts or {}

  local prev_menu_win = active and active.win or nil
  local cur_mode = vim.api.nvim_get_mode().mode
  local visual = is_visual_mode(cur_mode)

  local mouse_pos = nil
  local target_win = vim.api.nvim_get_current_win()
  local target_buf = vim.api.nvim_get_current_buf()

  if opts.mouse then
    mouse_pos = vim.fn.getmousepos()
    -- Ignore tabline clicks
    if mouse_pos.screenrow == 1 and vim.o.showtabline > 0 then
      return
    end
    -- Ignore invalid windows
    if not mouse_pos.winid or mouse_pos.winid == 0 or not vim.api.nvim_win_is_valid(mouse_pos.winid) then
      return
    end
    -- Clicking inside an already-open menu closes it
    if prev_menu_win and mouse_pos.winid == prev_menu_win then
      M.close()
      return
    end

    if active then
      M.close({ restore_focus = false })
    end

    if not visual then
      target_win = mouse_pos.winid
      target_buf = vim.api.nvim_win_get_buf(target_win)
      pcall(vim.api.nvim_set_current_win, target_win)
      if mouse_pos.line and mouse_pos.line > 0 then
        local lc = math.max(1, vim.api.nvim_buf_line_count(target_buf))
        local lnum = math.max(1, math.min(mouse_pos.line, lc))
        local line_str = vim.api.nvim_buf_get_lines(target_buf, lnum - 1, lnum, false)[1] or ""
        local col = math.max(0, math.min((mouse_pos.column or 1) - 1, math.max(0, #line_str)))
        pcall(vim.api.nvim_win_set_cursor, target_win, { lnum, col })
      end
    else
      target_win = vim.api.nvim_get_current_win()
      target_buf = vim.api.nvim_get_current_buf()
    end
  else
    if active then
      M.close()
    end
  end

  if not vim.api.nvim_win_is_valid(target_win) or not vim.api.nvim_buf_is_valid(target_buf) then
    return
  end

  local selection = visual and capture_visual_selection(target_buf, cur_mode) or nil
  if visual then
    restore_visual_marks(selection)
    -- Leave visual mode cleanly before entering menu float so marks & state are settled
    pcall(vim.cmd, "normal! \27")
  elseif cur_mode:sub(1, 1) == "i" then
    pcall(vim.cmd, "stopinsert")
  end

  local cursor = vim.api.nvim_win_get_cursor(target_win)
  local ctx = {
    win = target_win,
    buf = target_buf,
    ft = vim.bo[target_buf].filetype or "",
    lnum = cursor[1],
    col = cursor[2],
    visual = visual,
    selection = selection,
  }

  local title, items = build_menu(ctx)
  local selectable = {}
  for idx, item in ipairs(items) do
    if item.kind == "item" then
      selectable[#selectable + 1] = idx
    end
  end
  if #selectable == 0 then
    return
  end

  local width = compute_width(title, items)
  local lines = {}
  -- Line 0: real title line (rendered via float.title overlay extmark)
  lines[1] = string.rep(" ", width)

  for _, item in ipairs(items) do
    if item.kind == "section" then
      local prefix = " " .. item.label .. " "
      local rule_len = math.max(2, width - util.display_width(prefix) - 1)
      lines[#lines + 1] = prefix .. string.rep("─", rule_len) .. " "
    else
      local text = format_row(item.label, item.badge, width)
      lines[#lines + 1] = text
    end
  end

  -- Bottom line: real hints line (rendered via float.hints overlay extmark)
  lines[#lines + 1] = string.rep(" ", width)

  local max_height = math.max(6, vim.o.lines - vim.o.cmdheight - 5)
  local height = math.min(#lines, max_height)
  local row, col = compute_anchor(width, height, mouse_pos)

  local buf, win = float.open({
    lines = lines,
    width = width,
    height = height,
    row = row,
    col = col,
    chrome = false,
    border = "rounded",
    zindex = 90,
    cursorline = false,
    wrap = false,
    modifiable = false,
    filetype = "charm_menu",
  })

  if not buf or not win then
    return
  end

  vim.wo[win].scrolloff = 2

  local st = {
    buf = buf,
    win = win,
    ctx = ctx,
    title = title,
    items = items,
    selectable = selectable,
    selected = selectable[1],
    width = width,
  }
  active = st

  select_index(st, st.selected)

  local kopts = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set("n", "j", function()
    move_selection(st, 1)
  end, kopts)
  vim.keymap.set("n", "<Down>", function()
    move_selection(st, 1)
  end, kopts)
  vim.keymap.set("n", "<C-n>", function()
    move_selection(st, 1)
  end, kopts)
  vim.keymap.set("n", "<Tab>", function()
    move_selection(st, 1)
  end, kopts)

  vim.keymap.set("n", "k", function()
    move_selection(st, -1)
  end, kopts)
  vim.keymap.set("n", "<Up>", function()
    move_selection(st, -1)
  end, kopts)
  vim.keymap.set("n", "<C-p>", function()
    move_selection(st, -1)
  end, kopts)
  vim.keymap.set("n", "<S-Tab>", function()
    move_selection(st, -1)
  end, kopts)

  vim.keymap.set("n", "<CR>", function()
    run_selected(st)
  end, kopts)
  vim.keymap.set("n", "<Space>", function()
    run_selected(st)
  end, kopts)

  vim.keymap.set("n", "<Esc>", function()
    M.close()
  end, kopts)
  vim.keymap.set("n", "q", function()
    M.close()
  end, kopts)
  vim.keymap.set("n", "<C-c>", function()
    M.close()
  end, kopts)

  vim.keymap.set("n", "<LeftMouse>", function()
    local mp = vim.fn.getmousepos()
    if not mp or mp.winid ~= st.win then
      M.close({ restore_focus = false })
      if mp and mp.winid and mp.winid ~= 0 and vim.api.nvim_win_is_valid(mp.winid) then
        pcall(vim.api.nvim_set_current_win, mp.winid)
        if mp.line and mp.line > 0 then
          local mbuf = vim.api.nvim_win_get_buf(mp.winid)
          local lc = math.max(1, vim.api.nvim_buf_line_count(mbuf))
          local lnum = math.max(1, math.min(mp.line, lc))
          local lstr = vim.api.nvim_buf_get_lines(mbuf, lnum - 1, lnum, false)[1] or ""
          local mcol = math.max(0, math.min((mp.column or 1) - 1, math.max(0, #lstr)))
          pcall(vim.api.nvim_win_set_cursor, mp.winid, { lnum, mcol })
        end
      end
      return
    end
    local clicked_idx = (mp.line or 0) - 1
    if st.items[clicked_idx] and st.items[clicked_idx].kind == "item" then
      select_index(st, clicked_idx)
      run_selected(st, clicked_idx)
    end
  end, kopts)

  vim.keymap.set("n", "<RightMouse>", function()
    local mp = vim.fn.getmousepos()
    if not mp or mp.winid == st.win then
      M.close()
      return
    end
    M.open({ mouse = true })
  end, kopts)

  vim.api.nvim_create_autocmd("CursorMoved", {
    group = augroup,
    buffer = buf,
    callback = function()
      if closing or not active or active.buf ~= buf or not vim.api.nvim_win_is_valid(win) then
        return
      end
      local lnum = vim.api.nvim_win_get_cursor(win)[1]
      local idx = nearest_selectable(st, lnum)
      if idx and idx ~= st.selected then
        select_index(st, idx)
      elseif idx and lnum ~= idx + 1 then
        pcall(vim.api.nvim_win_set_cursor, win, { idx + 1, 0 })
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "BufLeave", "WinLeave" }, {
    group = augroup,
    buffer = buf,
    once = true,
    callback = function()
      if not closing and active and active.buf == buf then
        M.close({ restore_focus = false })
      end
    end,
  })
end

function M.setup()
  local map_opts = { silent = true, desc = "Charm: Context Menu" }
  vim.keymap.set({ "n", "v", "i" }, "<RightMouse>", function()
    M.open({ mouse = true })
  end, map_opts)
end

return M
