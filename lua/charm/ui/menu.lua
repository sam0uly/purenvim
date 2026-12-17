local util = require("charm.core.util")
local float = require("charm.ui.float")
local state = require("charm.core.state")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_context_menu")
local menu = {
  buf = nil,
  win = nil,
  items = {},
  sel = 1,
  width = 30,
  target_win = nil,
}

local function req(name)
  local ok, m = pcall(require, name)
  return ok and m or nil
end

function M.close()
  if menu.win and vim.api.nvim_win_is_valid(menu.win) then
    pcall(vim.api.nvim_win_close, menu.win, true)
  end
  menu.win = nil
  menu.buf = nil
  menu.items = {}
  menu.sel = 1
end

local function is_open()
  return menu.win ~= nil and vim.api.nvim_win_is_valid(menu.win)
end

local function url_at_cursor()
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1
  local pos = 1
  while true do
    local s, e = line:find("https?://[%w%-%._~:/%?#%[%]@!$&'()*+,;=%%]+", pos)
    if not s then
      break
    end
    if col >= s and col <= e then
      return line:sub(s, e)
    end
    pos = e + 1
  end
  return nil
end

local function has_git_hunk(buf, lnum)
  local git = req("charm.tools.git")
  if not git or not git.root or not git.root() then
    return false
  end
  local signs = vim.api.nvim_buf_get_extmarks(buf, -1, { lnum - 1, 0 }, { lnum - 1, -1 }, { details = true })
  for _, s in ipairs(signs) do
    local hl = s[4] and s[4].sign_hl_group
    if hl == "CharmGitAdd" or hl == "CharmGitMod" or hl == "CharmGitDel" then
      return true
    end
  end
  return false
end

local function build_items(ctx)
  local title = "Menu"
  local items = {}
  local function add(label, run, hint)
    items[#items + 1] = { label = label, run = run, hint = hint or "" }
  end

  if ctx.area == "project_root" then
    local exp = req("charm.ui.explorer")
    local git = req("charm.tools.git")
    local root = (exp and type(exp.root) == "function" and exp.root())
      or (git and type(git.root) == "function" and git.root())
      or vim.fn.getcwd()
    local project_name = vim.fn.fnamemodify(root, ":t")
    if project_name == "" then
      project_name = root
    end
    title = project_name .. "/"
    add("New File in Root", function()
      if exp and exp.create_in then
        exp.create_in(root, false)
      end
    end, "A")
    add("New Folder in Root", function()
      if exp and exp.create_in then
        exp.create_in(root, true)
      end
    end)
    add("Search in Project", function()
      local p = req("charm.ui.picker")
      if p and p.grep then
        p.grep("", { cwd = root })
      end
    end, "/")
    add("Find Files", function()
      local p = req("charm.ui.picker")
      if p and p.files then
        p.files({ cwd = root })
      end
    end, "f")
    add("Collapse All", function()
      if exp and exp.collapse_all then
        exp.collapse_all()
      end
    end)
    add("Hidden Files", function()
      if exp and exp.toggle_hidden then
        exp.toggle_hidden()
      else
        state.toggle("explorer.show_hidden")
      end
    end, state.get("explorer.show_hidden") and "[ON]" or "[OFF]")
    add("Refresh Tree", function()
      if exp and exp.refresh then
        exp.refresh()
      end
    end, "R")
    return title, items
  end

  if ctx.area == "tabline" then
    title = "Tab"
    add("Close Buffer", function() local e = req("charm.core.edit"); if e then e.close() end end, "bd")
    add("Close Others", function() local e = req("charm.core.edit"); if e then e.close_others() end end, "bo")
    add("New File", function() local l = req("charm.core.layout"); if l then l.new_file() end end, "fn")
    add("Split Vertical", function() local l = req("charm.core.layout"); if l then l.split_v() end end, "|")
    add("Split Horizontal", function() local l = req("charm.core.layout"); if l then l.split_h() end end, "-")
    add("Buffers", function() local p = req("charm.ui.picker"); if p then p.buffers() end end, "bb")
    return title, items
  end

  if ctx.area == "statusbar" then
    title = "Bar"
    add("Toggle Help", function() local h = req("charm.ui.help"); if h then h.open() end end, "?")
    add("Themes", function() local t = req("charm.theme.theme"); if t then t.pick() end end, "uT")
    add("Cmdline Style", function() local c = req("charm.ui.cmdline"); if c then c.cycle_style() end end, state.get("ui.cmdline_style") or "flat")
    add("Notifications", function() local n = req("charm.ui.notify"); if n then n.view_history() end end, "sn")
    add("Git", function() local f = req("charm.tools.forge"); if f then f.open() end end, "G")
    add("Crush", function() local c = req("charm.tools.crush"); if c then c.toggle() end end, "k")
    return title, items
  end

  if ctx.ft == "charm_explorer" then
    local exp = req("charm.ui.explorer")
    local row = exp and exp.row_at and exp.row_at(ctx.line) or nil
    if row and row.dir then
      title = row.name .. "/"
      add(row.open and "Collapse" or "Expand", function() vim.api.nvim_feedkeys("\r", "n", false) end, "cr")
      add("New File Here", function() if exp and exp.create_in then exp.create_in(row.path, false) end end, "a")
      add("New Folder Here", function() if exp and exp.create_in then exp.create_in(row.path, true) end end, "A")
      add("Search Here", function() local p = req("charm.ui.picker"); if p then p.grep("", { cwd = row.path }) end end, "/")
      add("Rename", function() vim.api.nvim_feedkeys("r", "n", false) end, "r")
      add("Delete", function() vim.api.nvim_feedkeys("d", "n", false) end, "d")
      add("Copy Path", function() vim.fn.setreg("+", row.path); require("charm.ui.notify").ok("copied path") end, "c")
    elseif row then
      title = row.name
      add("Open", function() local l = req("charm.core.layout"); if l then l.open_file(row.path, "edit") end end, "cr")
      add("Open Vsplit", function() local l = req("charm.core.layout"); if l then l.open_file(row.path, "vsplit") end end, "v")
      add("Open Split", function() local l = req("charm.core.layout"); if l then l.open_file(row.path, "split") end end, "s")
      add("Rename", function() vim.api.nvim_feedkeys("r", "n", false) end, "r")
      add("Delete", function() vim.api.nvim_feedkeys("d", "n", false) end, "d")
      add("Copy Path", function() vim.fn.setreg("+", row.path); require("charm.ui.notify").ok("copied path") end, "c")
    else
      title = "Explorer"
      add("New File", function() vim.api.nvim_feedkeys("a", "n", false) end, "a")
      add("Collapse All", function() if exp and exp.collapse_all then exp.collapse_all() end end)
      add("Hidden Files", function() vim.api.nvim_feedkeys("H", "n", false) end, state.get("explorer.show_hidden") and "ON" or "OFF")
      add("Refresh", function() vim.api.nvim_feedkeys("R", "n", false) end, "R")
    end
    return title, items
  end

  if ctx.visual then
    title = "Selection"
    add("Send to Crush", function() local c = req("charm.tools.crush"); if c then c.send_selection() end end, "av")
    add("Comment", function() vim.cmd("normal! gvgc") end, "gc")
    add("Grep Selection", function()
      vim.cmd('normal! gv"zy')
      local q = vim.fn.getreg("z")
      local p = req("charm.ui.picker")
      if p and q ~= "" then p.grep(q) end
    end, "/")
    add("Send to Terminal", function() local t = req("charm.tools.terminal"); if t then t.send_selection() end end, "tS")
    add("Yank", function() vim.cmd('normal! gv"+y') end, "y")
    add("Cut", function() vim.cmd('normal! gv"+d') end, "d")
    return title, items
  end

  if ctx.bt == "terminal" or ctx.ft == "charm_crush" then
    title = ctx.ft == "charm_crush" and "Crush" or "Terminal"
    if ctx.ft == "charm_crush" then
      add("Toggle Float", function() local c = req("charm.tools.crush"); if c then c.toggle_float() end end, "aF")
      add("New Session", function() local c = req("charm.tools.crush"); if c then c.new_session() end end, "an")
      add("Cancel Run", function() local c = req("charm.tools.crush"); if c then c.cancel() end end, "ax")
      add("Hide", function() local c = req("charm.tools.crush"); if c then c.close() end end, "q")
    else
      add("New Terminal", function() local t = req("charm.tools.terminal"); if t then t.new() end end, "tn")
      add("Switch Layout", function() local t = req("charm.tools.terminal"); if t then t.cycle_layout() end end, "tl")
      add("Zoom", function() local t = req("charm.tools.terminal"); if t then t.zoom() end end, "tz")
      add("Rename", function() local t = req("charm.tools.terminal"); if t then t.rename() end end, "tr")
      add("Kill", function() local t = req("charm.tools.terminal"); if t then t.kill() end end, "tk")
    end
    return title, items
  end

  if ctx.ft == "charm_dash" then
    title = "Welcome"
    add("Find Files", function() local p = req("charm.ui.picker"); if p then p.files() end end, "f")
    add("Live Grep", function() local p = req("charm.ui.picker"); if p then p.grep() end end, "/")
    add("Recent Files", function() local p = req("charm.ui.picker"); if p then p.recent() end end, "r")
    add("Restore Session", function() local s = req("charm.core.session"); if s then s.restore() end end, "s")
    add("Projects", function() local p = req("charm.ui.picker"); if p then p.projects() end end, "p")
    add("Themes", function() local t = req("charm.theme.theme"); if t then t.pick() end end, "uT")
    return title, items
  end

  local buf = ctx.buf
  local lnum = ctx.line
  local has_lsp = #vim.lsp.get_clients({ bufnr = buf }) > 0
  local diags = vim.diagnostic.get(buf, { lnum = lnum - 1 })
  local url = url_at_cursor()
  local word = vim.fn.expand("<cword>")
  local on_symbol = word ~= "" and word:match("^[%a_][%w_]*$") ~= nil
  local on_hunk = has_git_hunk(buf, lnum)
  local dap = req("charm.lang.dap")
  local has_bp = dap and dap.has_breakpoint and dap.has_breakpoint(buf, lnum)

  if url then
    title = "Link"
    add("Open in Browser", function() local b = req("charm.tools.browser"); if b then b.open(url) end end)
    add("Open External", function() pcall(vim.ui.open, url) end)
    add("Copy URL", function() vim.fn.setreg("+", url); require("charm.ui.notify").ok("copied url") end)
    return title, items
  end

  if #diags > 0 then
    title = "Diagnostic"
    add("Show Diagnostic", function() vim.diagnostic.open_float() end, "cd")
    if has_lsp then
      add("Code Action", function() vim.lsp.buf.code_action() end, "ca")
    end
    add("Fix with Crush", function() local c = req("charm.tools.crush"); if c then c.send_diagnostics() end end, "ad")
    add("Next Diagnostic", function() vim.diagnostic.jump({ count = 1, float = true }) end, "]d")
    return title, items
  end

  if on_hunk then
    title = "Git Hunk"
    add("Preview Hunk", function() local g = req("charm.tools.git"); if g then g.preview_hunk() end end, "gp")
    add("Stage Hunk", function() local g = req("charm.tools.git"); if g then g.stage_hunk() end end, "gS")
    add("Reset Hunk", function() local g = req("charm.tools.git"); if g then g.reset_hunk() end end, "gr")
    add("Blame Line", function() local g = req("charm.tools.git"); if g then g.blame_line() end end, "gb")
    add("Open Git", function() local f = req("charm.tools.forge"); if f then f.open() end end, "G")
    return title, items
  end

  if on_symbol and has_lsp then
    title = util.truncate(word, 22)
    add("Definition", function() vim.lsp.buf.definition() end, "gd")
    add("References", function() local l = req("charm.lang.lsp"); if l then l.references() end end, "gr")
    add("Hover Docs", function() local l = req("charm.lang.lsp"); if l then l.hover() end end, "K")
    add("Rename", function() vim.lsp.buf.rename() end, "cr")
    add("Code Action", function() vim.lsp.buf.code_action() end, "ca")
    add("Find & Replace", function() local r = req("charm.ui.replace"); if r then r.open_word() end end, "sW")
    add(has_bp and "Remove Breakpoint" or "Toggle Breakpoint", function() if dap then dap.toggle_breakpoint() end end, "db")
    return title, items
  end

  title = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t")
  if title == "" then
    title = "Buffer"
  end
  add("Format", function() local e = req("charm.core.edit"); if e then e.format() end end, "cf")
  add("Find & Replace", function() local r = req("charm.ui.replace"); if r then r.open_buffer() end end, "sb")
  add(has_bp and "Remove Breakpoint" or "Toggle Breakpoint", function() if dap then dap.toggle_breakpoint() end end, "db")
  add("Send File to Crush", function() local c = req("charm.tools.crush"); if c then c.send_file() end end, "af")
  add("Run File", function() local r = req("charm.lang.runner"); if r then r.run_file() end end, "cx")
  add("Split Vertical", function() local l = req("charm.core.layout"); if l then l.split_v() end end, "|")
  add("Split Horizontal", function() local l = req("charm.core.layout"); if l then l.split_h() end end, "-")
  return title, items
end

local function render()
  if not is_open() or not menu.buf or not vim.api.nvim_buf_is_valid(menu.buf) then
    return
  end
  local w = menu.width
  local lines = { "", "" }
  for _, it in ipairs(menu.items) do
    local hint = it.hint or ""
    local gap = math.max(1, w - util.display_width(it.label) - util.display_width(hint) - 2)
    lines[#lines + 1] = " " .. it.label .. string.rep(" ", gap) .. hint .. " "
  end

  vim.bo[menu.buf].modifiable = true
  vim.api.nvim_buf_set_lines(menu.buf, 0, -1, false, lines)
  vim.bo[menu.buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(menu.buf, ns, 0, -1)
  float.render_line_chunks(menu.buf, ns, 0, float.title(menu.title, w))

  for i, it in ipairs(menu.items) do
    local l0 = i + 1
    local is_sel = i == menu.sel
    local row_hl = is_sel and "CharmSelect" or "CharmFile"
    local hint_hl = is_sel and "CharmSelectMuted" or "CharmFaint"
    vim.api.nvim_buf_set_extmark(menu.buf, ns, l0, 0, {
      line_hl_group = row_hl,
      hl_eol = true,
      priority = 40,
    })
    if it.hint ~= "" then
      local s = lines[l0 + 1]
      local h_end = #s - 1
      local h_start = h_end - #it.hint
      if h_start > 1 then
        pcall(vim.api.nvim_buf_set_extmark, menu.buf, ns, l0, h_start, {
          end_col = h_end,
          hl_group = hint_hl,
          priority = 60,
        })
      end
    end
  end
end

local function execute()
  local it = menu.items[menu.sel]
  local win = menu.target_win
  M.close()
  if win and vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_set_current_win, win)
  end
  if it and type(it.run) == "function" then
    vim.schedule(function()
      pcall(it.run)
    end)
  end
end

function M.open(opts)
  opts = opts or {}
  M.close()
  if not util.has_ui() then
    return
  end

  local mode = vim.fn.mode()
  local visual = mode == "v" or mode == "V" or mode == "\22"
  local mpos = opts.mouse and vim.fn.getmousepos() or nil
  local area = opts.area or "win"
  local target_win = vim.api.nvim_get_current_win()
  local line = vim.api.nvim_win_get_cursor(target_win)[1]

  if not opts.area and mpos and mpos.screenrow > 0 then
    if mpos.screenrow == 1 and vim.o.showtabline > 0 then
      local exp = req("charm.ui.explorer")
      local exp_w = (exp and type(exp.win_width) == "function" and exp.win_width()) or 0
      if exp_w > 0 and mpos.screencol and mpos.screencol <= exp_w then
        area = "project_root"
      else
        area = "tabline"
      end
    elseif mpos.screenrow >= vim.o.lines then
      area = "statusbar"
    elseif mpos.winid and mpos.winid > 0 and vim.api.nvim_win_is_valid(mpos.winid) then
      target_win = mpos.winid
      if not visual then
        if mode == "i" or mode == "t" then
          vim.cmd("stopinsert")
        end
        pcall(vim.api.nvim_set_current_win, target_win)
        local b = vim.api.nvim_win_get_buf(target_win)
        local max_l = vim.api.nvim_buf_line_count(b)
        line = math.max(1, math.min(mpos.line > 0 and mpos.line or 1, max_l))
        local col = math.max(0, (mpos.column or 1) - 1)
        pcall(vim.api.nvim_win_set_cursor, target_win, { line, col })
      end
    end
  end

  local target_buf = vim.api.nvim_win_get_buf(target_win)
  local title, items = build_items({
    area = area,
    win = target_win,
    buf = target_buf,
    ft = vim.bo[target_buf].filetype,
    bt = vim.bo[target_buf].buftype,
    line = line,
    visual = visual,
  })
  if #items == 0 then
    return
  end

  local max_w = math.max(22, util.display_width(title) + 10)
  for _, it in ipairs(items) do
    max_w = math.max(max_w, util.display_width(it.label) + util.display_width(it.hint or "") + 6)
  end
  local w = math.min(max_w, math.max(24, vim.o.columns - 6))
  local h = #items + 2

  local row, col
  if mpos and mpos.screenrow > 0 then
    row = mpos.screenrow
    col = mpos.screencol
    if row + h + 2 > vim.o.lines then
      row = math.max(1, mpos.screenrow - h - 2)
    end
    if col + w + 2 > vim.o.columns then
      col = math.max(0, vim.o.columns - w - 2)
    end
  else
    row, col = float.place(w, h)
  end

  local buf, win = float.open({
    lines = { "" },
    width = w,
    height = h,
    row = row,
    col = col,
    chrome = false,
    scrim = false,
    border = "rounded",
    enter = true,
    modifiable = false,
    filetype = "charm_menu",
    zindex = 90,
  })
  if not buf or not win then
    return
  end

  menu.buf = buf
  menu.win = win
  menu.title = title
  menu.items = items
  menu.sel = 1
  menu.width = w
  menu.target_win = target_win
  render()

  local kopts = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set("n", "j", function()
    menu.sel = (menu.sel % #menu.items) + 1
    render()
  end, kopts)
  vim.keymap.set("n", "<Down>", function()
    menu.sel = (menu.sel % #menu.items) + 1
    render()
  end, kopts)
  vim.keymap.set("n", "k", function()
    menu.sel = ((menu.sel - 2) % #menu.items) + 1
    render()
  end, kopts)
  vim.keymap.set("n", "<Up>", function()
    menu.sel = ((menu.sel - 2) % #menu.items) + 1
    render()
  end, kopts)
  vim.keymap.set("n", "<CR>", execute, kopts)
  vim.keymap.set("n", "<Esc>", M.close, kopts)
  vim.keymap.set("n", "q", M.close, kopts)
  vim.keymap.set("n", "<C-c>", M.close, kopts)

  vim.keymap.set("n", "<MouseMove>", function()
    if not is_open() then
      return
    end
    local p = vim.fn.getmousepos()
    if p.winid == menu.win then
      local idx = p.line - 2
      if idx >= 1 and idx <= #menu.items and idx ~= menu.sel then
        menu.sel = idx
        render()
      end
    end
  end, kopts)

  vim.keymap.set("n", "<LeftMouse>", function()
    if not is_open() then
      return
    end
    local p = vim.fn.getmousepos()
    if p.winid ~= menu.win then
      M.close()
      return
    end
    local idx = p.line - 2
    if idx >= 1 and idx <= #menu.items then
      menu.sel = idx
      execute()
    end
  end, kopts)

  vim.api.nvim_create_autocmd({ "BufLeave", "WinLeave" }, {
    buffer = buf,
    once = true,
    callback = M.close,
  })
end

function M.setup()
  vim.keymap.set({ "n", "v", "i", "t" }, "<RightMouse>", function()
    M.open({ mouse = true })
  end, { silent = true, desc = "context menu" })
end

return M
