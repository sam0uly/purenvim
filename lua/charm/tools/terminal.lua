local float = require("charm.ui.float")
local util = require("charm.core.util")

local M = {}

local frame_ns = vim.api.nvim_create_namespace("charm_terminal_frame")
local augroup = vim.api.nvim_create_augroup("charm_terminal", { clear = true })

local instances = {}
local named = {}
local next_id = 0
local active_id = nil

local DEFAULT_BOTTOM_H = 16
local DEFAULT_VERTICAL_W = 60

local function shell_name()
  local sh = vim.o.shell or "sh"
  return vim.fn.fnamemodify(sh, ":t")
end

local function project_cwd()
  local ok, git = pcall(require, "charm.tools.git")
  if ok and git and type(git.root) == "function" then
    local root = git.root()
    if root and root ~= "" then
      return root
    end
  end
  return vim.fn.getcwd()
end

local function short_cwd(dir)
  dir = dir or vim.fn.getcwd()
  local short = vim.fn.fnamemodify(dir, ":~")
  if #short > 32 then
    short = vim.fn.pathshorten(short)
  end
  return short
end

local function normalize_kind(kind)
  if kind == "horizontal" or kind == "split" then
    return "bottom"
  end
  if kind == "float" or kind == "vertical" or kind == "bottom" then
    return kind
  end
  return "bottom"
end

local function buf_valid(inst)
  return inst and inst.buf and vim.api.nvim_buf_is_valid(inst.buf)
end

local function win_valid(inst)
  return inst and inst.win and vim.api.nvim_win_is_valid(inst.win)
end

local function frame_valid(inst)
  return inst and inst.frame_win and vim.api.nvim_win_is_valid(inst.frame_win)
end

local function job_running(inst)
  if not inst or not inst.job or inst.job <= 0 then
    return false
  end
  local ok, res = pcall(vim.fn.jobwait, { inst.job }, 0)
  return ok and res and res[1] == -1
end

local function cleanup_dead()
  for i = #instances, 1, -1 do
    local inst = instances[i]
    if not buf_valid(inst) then
      if inst.named_key and named[inst.named_key] == inst then
        named[inst.named_key] = nil
      end
      table.remove(instances, i)
    end
  end
  if active_id then
    local found = false
    for _, inst in ipairs(instances) do
      if inst.id == active_id then
        found = true
        break
      end
    end
    if not found then
      active_id = instances[#instances] and instances[#instances].id or nil
    end
  end
end

local function shell_instances()
  cleanup_dead()
  local out = {}
  for _, inst in ipairs(instances) do
    if not inst.named_key and buf_valid(inst) then
      out[#out + 1] = inst
    end
  end
  return out
end

local function find_by_buf(buf)
  for _, inst in ipairs(instances) do
    if inst.buf == buf then
      return inst
    end
  end
  return nil
end

local function find_by_win(win)
  for _, inst in ipairs(instances) do
    if inst.win == win then
      return inst
    end
  end
  return nil
end

local function find_by_frame_win(fwin)
  for _, inst in ipairs(instances) do
    if inst.frame_win == fwin then
      return inst
    end
  end
  return nil
end

local function find_by_id(id)
  if not id then
    return nil
  end
  for _, inst in ipairs(instances) do
    if inst.id == id and buf_valid(inst) then
      return inst
    end
  end
  return nil
end

local function find_by_kind(kind)
  cleanup_dead()
  if active_id then
    local cur = find_by_id(active_id)
    if cur and cur.kind == kind and not cur.named_key then
      return cur
    end
  end
  for i = #instances, 1, -1 do
    local inst = instances[i]
    if inst.kind == kind and not inst.named_key and buf_valid(inst) then
      return inst
    end
  end
  return nil
end

local function current_or_active()
  cleanup_dead()
  local cur = find_by_buf(vim.api.nvim_get_current_buf())
  if cur then
    return cur
  end
  local act = find_by_id(active_id)
  if act and not act.named_key then
    return act
  end
  local shells = shell_instances()
  return shells[#shells]
end

local function shell_index(inst)
  local list = shell_instances()
  for i, item in ipairs(list) do
    if item == inst then
      return i, #list
    end
  end
  return 1, math.max(1, #list)
end

local function format_float_title(inst)
  if inst.named_key and inst.title and inst.title ~= "" then
    return inst.title
  end
  local name = inst.name or ""
  return "Terminal #" .. inst.id .. (name ~= "" and (" · " .. name) or "")
end

local function float_hints(inst)
  if inst.named_key then
    return {
      { "c-t", "hide" },
      { "esc esc", "normal" },
    }
  end
  return {
    { "c-t", "hide" },
    { "c-n", "new" },
    { "c-]", "next" },
    { "esc esc", "normal" },
  }
end

local function float_geometry()
  local width = math.max(44, math.floor(vim.o.columns * 0.88))
  local height = math.max(12, math.floor(vim.o.lines * 0.82))
  local row, col, w, h = float.place(width, height)
  return row, col, w, h
end

local function render_float_frame(inst)
  if not inst or not frame_valid(inst) then
    return
  end
  local fbuf = inst.frame_buf
  if not fbuf or not vim.api.nvim_buf_is_valid(fbuf) then
    return
  end
  local w = vim.api.nvim_win_get_width(inst.frame_win)
  local h = vim.api.nvim_win_get_height(inst.frame_win)

  local cur_lines = vim.api.nvim_buf_line_count(fbuf)
  if cur_lines ~= h then
    local blank = {}
    for i = 1, h do
      blank[i] = ""
    end
    vim.bo[fbuf].modifiable = true
    vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, blank)
    vim.bo[fbuf].modifiable = false
  end

  vim.api.nvim_buf_clear_namespace(fbuf, frame_ns, 0, -1)
  local right_info = inst.named_key and (inst.subtitle or "") or short_cwd(inst.cwd)
  float.render_line_chunks(fbuf, frame_ns, 0, float.title(format_float_title(inst), w, right_info), {
    priority = 100,
  })
  if h >= 2 then
    float.render_line_chunks(fbuf, frame_ns, h - 1, float.hints(float_hints(inst), w), {
      priority = 100,
    })
  end
end

local function build_winbar(inst)
  local idx, total = shell_index(inst)
  local name = (inst.name and inst.name ~= "") and (" · " .. util.stl(inst.name)) or ""
  local cwd = util.stl(short_cwd(inst.cwd))
  local sh = util.stl(inst.subtitle or shell_name())
  return " %#CharmRail#▌ %#CharmDim#term #"
    .. inst.id
    .. "%#CharmFaint#"
    .. name
    .. " · "
    .. cwd
    .. " %=%#CharmFaint#["
    .. idx
    .. "/"
    .. total
    .. "] "
    .. sh
    .. " "
end

local function refresh_chrome(inst)
  if not inst or not win_valid(inst) then
    return
  end
  if inst.kind == "float" then
    vim.wo[inst.win].winbar = ""
    render_float_frame(inst)
  else
    vim.wo[inst.win].winbar = build_winbar(inst)
  end
end

local function refresh_all_chrome()
  for _, inst in ipairs(instances) do
    if win_valid(inst) then
      refresh_chrome(inst)
    end
  end
end

local function cleanup_float_resources(inst)
  if not inst then
    return
  end
  if inst.resize_au then
    pcall(vim.api.nvim_del_autocmd, inst.resize_au)
    inst.resize_au = nil
  end
  if inst.scrim_active then
    inst.scrim_active = false
    float.scrim_pop()
  end
  local fwin = inst.frame_win
  inst.frame_win = nil
  inst.frame_buf = nil
  if fwin and vim.api.nvim_win_is_valid(fwin) then
    pcall(vim.api.nvim_win_close, fwin, true)
  end
end

local function close_win(inst)
  if not inst then
    return
  end
  inst._closing = true
  local win = inst.win
  local had_own_frame = inst.frame_win ~= nil
  inst.win = nil
  inst.zoomed = false
  cleanup_float_resources(inst)
  if win and vim.api.nvim_win_is_valid(win) then
    if not had_own_frame and inst.kind == "float" then
      float.close(win)
    else
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  inst._closing = false
end

local function configure_win(win, inst)
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].cursorline = false
  vim.wo[win].list = false
  vim.wo[win].wrap = false
  vim.wo[win].statuscolumn = ""
  if inst.kind == "float" then
    vim.wo[win].winbar = ""
    vim.wo[win].winhighlight = "Normal:CharmFloat,NormalFloat:CharmFloat,EndOfBuffer:CharmFloat"
  else
    if inst.kind == "vertical" then
      vim.wo[win].winfixwidth = true
      vim.wo[win].winfixheight = false
    else
      vim.wo[win].winfixheight = true
      vim.wo[win].winfixwidth = false
    end
    vim.wo[win].winbar = build_winbar(inst)
    vim.wo[win].winhighlight = "WinSeparator:CharmBorderFocus,Normal:Normal"
  end
end

local function apply_split_size(inst)
  if not inst or not win_valid(inst) or inst.kind == "float" then
    return
  end
  if inst.kind == "vertical" then
    local w = inst.zoomed and math.max(40, math.floor(vim.o.columns * 0.75))
      or math.min(DEFAULT_VERTICAL_W, math.max(30, math.floor(vim.o.columns * 0.45)))
    pcall(vim.api.nvim_win_set_width, inst.win, w)
  else
    local h = inst.zoomed and math.max(12, math.floor(vim.o.lines * 0.75))
      or math.min(DEFAULT_BOTTOM_H, math.max(8, math.floor(vim.o.lines * 0.35)))
    pcall(vim.api.nvim_win_set_height, inst.win, h)
  end
end

local function open_float_window(inst, opts)
  opts = opts or {}
  local row, col, w, h = float_geometry()

  local fbuf = vim.api.nvim_create_buf(false, true)
  vim.bo[fbuf].buftype = "nofile"
  vim.bo[fbuf].bufhidden = "wipe"
  vim.bo[fbuf].swapfile = false
  vim.bo[fbuf].filetype = "charm_terminal_frame"

  local frame_lines = {}
  for i = 1, h do
    frame_lines[i] = ""
  end
  vim.bo[fbuf].modifiable = true
  vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, frame_lines)
  vim.bo[fbuf].modifiable = false

  local ok_f, fwin = pcall(vim.api.nvim_open_win, fbuf, false, {
    relative = "editor",
    row = row,
    col = col,
    width = w,
    height = h,
    style = "minimal",
    border = "rounded",
    zindex = 55,
    focusable = false,
  })
  if not ok_f then
    pcall(vim.api.nvim_buf_delete, fbuf, { force = true })
    return nil
  end

  vim.wo[fwin].winhighlight = float.winhl()
  vim.wo[fwin].wrap = false
  vim.wo[fwin].cursorline = false
  vim.wo[fwin].sidescrolloff = 0

  local top_chrome = 2
  local bot_chrome = 2
  local inner_h = math.max(1, h - top_chrome - bot_chrome)
  local enter = opts.enter ~= false

  local ok_w, win = pcall(vim.api.nvim_open_win, inst.buf, enter, {
    relative = "editor",
    row = row + 1 + top_chrome,
    col = col + 1,
    width = w,
    height = inner_h,
    style = "minimal",
    border = "none",
    zindex = 56,
    focusable = true,
  })
  if not ok_w then
    pcall(vim.api.nvim_win_close, fwin, true)
    return nil
  end

  inst.frame_buf = fbuf
  inst.frame_win = fwin
  inst.win = win

  float.scrim_push()
  inst.scrim_active = true

  render_float_frame(inst)
  configure_win(win, inst)

  inst.resize_au = vim.api.nvim_create_autocmd("VimResized", {
    group = augroup,
    callback = function()
      if not win_valid(inst) or not frame_valid(inst) then
        return
      end
      local nr, nc, nw, nh = float_geometry()
      local nih = math.max(1, nh - 4)
      pcall(vim.api.nvim_win_set_config, inst.frame_win, {
        relative = "editor",
        row = nr,
        col = nc,
        width = nw,
        height = nh,
      })
      pcall(vim.api.nvim_win_set_config, inst.win, {
        relative = "editor",
        row = nr + 3,
        col = nc + 1,
        width = nw,
        height = nih,
      })
      render_float_frame(inst)
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      local owner = find_by_win(win)
      if not owner or owner._closing then
        return
      end
      owner.win = nil
      cleanup_float_resources(owner)
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(fwin),
    once = true,
    callback = function()
      local owner = find_by_frame_win(fwin)
      if not owner or owner._closing then
        return
      end
      owner.frame_win = nil
      owner.frame_buf = nil
      cleanup_float_resources(owner)
      if win_valid(owner) then
        local w_to_close = owner.win
        owner.win = nil
        pcall(vim.api.nvim_win_close, w_to_close, true)
      end
    end,
  })

  return win
end

local function close_other_floats(except)
  for _, other in ipairs(instances) do
    if other ~= except and other.kind == "float" and win_valid(other) then
      close_win(other)
    end
  end
end

local function open_window(inst, opts)
  opts = opts or {}
  if not buf_valid(inst) then
    return nil
  end
  local enter = opts.enter ~= false
  local prev_win = vim.api.nvim_get_current_win()

  if win_valid(inst) then
    active_id = inst.id
    refresh_chrome(inst)
    if enter then
      vim.api.nvim_set_current_win(inst.win)
      if opts.insert ~= false and job_running(inst) then
        vim.cmd("startinsert")
      end
    end
    return inst.win
  end

  local kind = inst.kind
  local win

  if kind == "float" then
    close_other_floats(inst)
    win = open_float_window(inst, { enter = enter })
  elseif kind == "vertical" then
    local w = math.min(DEFAULT_VERTICAL_W, math.max(30, math.floor(vim.o.columns * 0.45)))
    vim.cmd("botright " .. w .. "vsplit")
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, inst.buf)
    inst.win = win
    configure_win(win, inst)
    apply_split_size(inst)
  else
    local h = math.min(DEFAULT_BOTTOM_H, math.max(8, math.floor(vim.o.lines * 0.35)))
    vim.cmd("botright " .. h .. "split")
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, inst.buf)
    inst.win = win
    configure_win(win, inst)
    apply_split_size(inst)
  end

  if not win then
    return nil
  end

  active_id = inst.id
  refresh_all_chrome()

  if not enter and prev_win and vim.api.nvim_win_is_valid(prev_win) then
    pcall(vim.api.nvim_set_current_win, prev_win)
  elseif enter and opts.insert ~= false and job_running(inst) then
    vim.cmd("startinsert")
  end

  return win
end

local function remove_instance(inst)
  if not inst then
    return
  end
  close_win(inst)
  if inst.job and job_running(inst) then
    pcall(vim.fn.jobstop, inst.job)
  end
  inst.job = nil
  if buf_valid(inst) then
    pcall(vim.api.nvim_buf_delete, inst.buf, { force = true })
  end
  inst.buf = nil
  if inst.named_key and named[inst.named_key] == inst then
    named[inst.named_key] = nil
  end
  for i, item in ipairs(instances) do
    if item == inst then
      table.remove(instances, i)
      break
    end
  end
  if active_id == inst.id then
    local shells = shell_instances()
    active_id = shells[#shells] and shells[#shells].id or nil
  end
  refresh_all_chrome()
end

local function bind_term_keymaps(inst)
  local buf = inst.buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local map = function(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { buffer = buf, nowait = true, silent = true, desc = desc })
  end

  map("n", "q", function()
    close_win(inst)
  end, "hide terminal")

  map("n", "X", function()
    M.kill(inst)
  end, "kill terminal")

  if inst.named_key then
    return
  end

  map("n", "<C-n>", function()
    M.new(inst.kind)
  end, "new terminal")

  map("t", "<M-n>", function()
    vim.cmd("stopinsert")
    M.new(inst.kind)
  end, "new terminal")

  map("n", "]t", function()
    M.next()
  end, "next terminal")

  map("n", "[t", function()
    M.prev()
  end, "previous terminal")

  map({ "n", "t" }, "<C-]>", function()
    if vim.fn.mode():sub(1, 1) == "t" then
      vim.cmd("stopinsert")
    end
    M.next()
  end, "next terminal")

  map("n", "R", function()
    M.rename(inst)
  end, "rename terminal")

  map("n", "L", function()
    M.cycle_layout(inst)
  end, "cycle terminal layout")

  map("n", "Z", function()
    M.zoom(inst)
  end, "zoom terminal")
end

local function create_instance(opts)
  opts = opts or {}
  next_id = next_id + 1
  local kind = normalize_kind(opts.kind)
  local cwd = opts.cwd or project_cwd()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false

  local cmd = opts.cmd or vim.o.shell
  local sub = opts.subtitle
  if not sub then
    if type(cmd) == "table" and cmd[1] then
      sub = vim.fn.fnamemodify(cmd[1], ":t")
    elseif type(cmd) == "string" then
      sub = vim.fn.fnamemodify(cmd:match("^%S+") or cmd, ":t")
    else
      sub = shell_name()
    end
  end

  local inst = {
    id = next_id,
    kind = kind,
    name = opts.name or "",
    title = opts.title,
    subtitle = sub,
    cwd = cwd,
    named_key = opts.named_key,
    buf = buf,
    win = nil,
    frame_win = nil,
    frame_buf = nil,
    resize_au = nil,
    scrim_active = false,
    zoomed = false,
    job = nil,
    cmd = cmd,
    close_on_exit = opts.close_on_exit == true,
  }
  instances[#instances + 1] = inst
  if inst.named_key then
    named[inst.named_key] = inst
  end

  -- Reuse existing visible split of same kind so new terminals swap cleanly
  local reused_split = false
  if not inst.named_key and kind ~= "float" then
    for _, other in ipairs(instances) do
      if other ~= inst and not other.named_key and other.kind == kind and win_valid(other) then
        local target_win = other.win
        other.win = nil
        inst.win = target_win
        vim.api.nvim_win_set_buf(target_win, buf)
        configure_win(target_win, inst)
        active_id = inst.id
        if opts.enter ~= false then
          vim.api.nvim_set_current_win(target_win)
        end
        reused_split = true
        break
      end
    end
  end

  if not reused_split then
    open_window(inst, { enter = opts.enter, insert = false })
  end

  vim.api.nvim_buf_call(buf, function()
    inst.job = vim.fn.jobstart(cmd, {
      term = true,
      cwd = cwd,
      on_exit = function(_, code)
        vim.schedule(function()
          inst.job = nil
          if inst.close_on_exit and code == 0 then
            remove_instance(inst)
          elseif inst.close_on_exit and buf_valid(inst) then
            vim.keymap.set("n", "q", function()
              remove_instance(inst)
            end, { buffer = inst.buf, nowait = true, silent = true })
            vim.keymap.set("n", "<Esc>", function()
              remove_instance(inst)
            end, { buffer = inst.buf, nowait = true, silent = true })
          else
            refresh_all_chrome()
          end
        end)
      end,
    })
  end)

  bind_term_keymaps(inst)
  refresh_all_chrome()

  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      cleanup_float_resources(inst)
      inst.win = nil
      inst.buf = nil
      if inst.named_key and named[inst.named_key] == inst then
        named[inst.named_key] = nil
      end
      for i, item in ipairs(instances) do
        if item == inst then
          table.remove(instances, i)
          break
        end
      end
      if active_id == inst.id then
        local shells = shell_instances()
        active_id = shells[#shells] and shells[#shells].id or nil
      end
      refresh_all_chrome()
    end,
  })

  if opts.enter ~= false and win_valid(inst) then
    vim.api.nvim_set_current_win(inst.win)
    vim.cmd("startinsert")
  end
  return inst
end

local function toggle_kind(kind)
  kind = normalize_kind(kind)
  cleanup_dead()

  local cur_inst = find_by_buf(vim.api.nvim_get_current_buf())
  if cur_inst and cur_inst.kind == kind then
    close_win(cur_inst)
    return
  end

  local inst = find_by_kind(kind)
  if inst then
    if win_valid(inst) then
      close_win(inst)
    else
      open_window(inst)
    end
    return
  end

  create_instance({ kind = kind })
end

function M.toggle()
  cleanup_dead()
  local cur_inst = find_by_buf(vim.api.nvim_get_current_buf())
  if cur_inst then
    close_win(cur_inst)
    return
  end
  local act = find_by_id(active_id)
  if act and not act.named_key then
    if win_valid(act) then
      close_win(act)
    else
      open_window(act)
    end
    return
  end
  toggle_kind("bottom")
end

function M.new_horizontal()
  cleanup_dead()
  return create_instance({ kind = "bottom" })
end

function M.new_vertical()
  cleanup_dead()
  return create_instance({ kind = "vertical" })
end

function M.hide_all()
  cleanup_dead()
  local hid = 0
  for _, inst in ipairs(instances) do
    if win_valid(inst) then
      close_win(inst)
      hid = hid + 1
    end
  end
  if hid == 0 then
    local act = find_by_id(active_id)
    if act and not act.named_key then
      open_window(act)
    end
  end
end

function M.toggle_horizontal()
  toggle_kind("bottom")
end

function M.toggle_float()
  cleanup_dead()
  -- Enforce at most 1 floating terminal at any time: toggle/hide it if open
  local cur_inst = find_by_buf(vim.api.nvim_get_current_buf())
  if cur_inst and cur_inst.kind == "float" then
    close_win(cur_inst)
    return
  end
  local existing = find_by_kind("float")
  if existing then
    if win_valid(existing) then
      close_win(existing)
    else
      open_window(existing)
    end
    return
  end
  create_instance({ kind = "float" })
end

function M.toggle_vertical()
  toggle_kind("vertical")
end

M.float = M.toggle_float
M.horizontal = M.toggle_horizontal
M.vertical = M.toggle_vertical

function M.new(kind)
  cleanup_dead()
  if not kind then
    local cur = current_or_active()
    kind = cur and cur.kind or "bottom"
  end
  kind = normalize_kind(kind)
  if kind == "float" then
    -- Never allow > 1 floating terminal; toggle/focus the single float instead
    return M.toggle_float()
  end
  return create_instance({ kind = kind })
end

local function cycle_instance(dir)
  local list = shell_instances()
  if #list == 0 then
    M.new("bottom")
    return
  end
  if #list == 1 then
    if not win_valid(list[1]) then
      open_window(list[1])
    end
    return
  end

  local cur = current_or_active()
  local idx = 1
  for i, item in ipairs(list) do
    if item == cur then
      idx = i
      break
    end
  end

  local next_idx = ((idx - 1 + dir) % #list) + 1
  local target = list[next_idx]

  if cur and win_valid(cur) then
    if cur.kind == "float" then
      target.kind = "float"
      local win = cur.win
      local fwin = cur.frame_win
      local fbuf = cur.frame_buf
      local resize_au = cur.resize_au
      local scrim_active = cur.scrim_active

      -- Swap in place inside the existing Crush float frame
      if win_valid(target) and target.win ~= win then
        close_win(target)
      end

      cur.win = nil
      cur.frame_win = nil
      cur.frame_buf = nil
      cur.resize_au = nil
      cur.scrim_active = false

      target.win = win
      target.frame_win = fwin
      target.frame_buf = fbuf
      target.scrim_active = scrim_active

      if resize_au then
        pcall(vim.api.nvim_del_autocmd, resize_au)
      end
      target.resize_au = vim.api.nvim_create_autocmd("VimResized", {
        group = augroup,
        callback = function()
          if not win_valid(target) or not frame_valid(target) then
            return
          end
          local nr, nc, nw, nh = float_geometry()
          local nih = math.max(1, nh - 4)
          pcall(vim.api.nvim_win_set_config, target.frame_win, {
            relative = "editor",
            row = nr,
            col = nc,
            width = nw,
            height = nh,
          })
          pcall(vim.api.nvim_win_set_config, target.win, {
            relative = "editor",
            row = nr + 3,
            col = nc + 1,
            width = nw,
            height = nih,
          })
          render_float_frame(target)
        end,
      })

      vim.api.nvim_win_set_buf(win, target.buf)
      configure_win(win, target)
      active_id = target.id
      render_float_frame(target)
      vim.api.nvim_set_current_win(win)
      if job_running(target) then
        vim.cmd("startinsert")
      end
      return
    else
      -- Split terminal: swap buffer in place inside the same split window
      local win = cur.win
      target.kind = cur.kind
      if win_valid(target) and target.win ~= win then
        close_win(target)
      end
      cur.win = nil
      target.win = win
      vim.api.nvim_win_set_buf(win, target.buf)
      configure_win(win, target)
      active_id = target.id
      refresh_all_chrome()
      vim.api.nvim_set_current_win(win)
      if job_running(target) then
        vim.cmd("startinsert")
      end
      return
    end
  end

  open_window(target)
end

function M.next()
  cycle_instance(1)
end

function M.prev()
  cycle_instance(-1)
end

function M.cycle_layout(inst)
  inst = inst or current_or_active()
  if not inst or not buf_valid(inst) then
    M.new("float")
    return
  end
  if inst.named_key then
    return
  end

  local order = { float = "bottom", bottom = "vertical", vertical = "float" }
  local next_kind = order[inst.kind] or "float"

  if win_valid(inst) then
    close_win(inst)
  end
  inst.kind = next_kind
  inst.zoomed = false
  open_window(inst)
end

function M.zoom(inst)
  inst = inst or current_or_active()
  if not inst or not win_valid(inst) then
    return
  end
  if inst.kind == "float" then
    return
  end
  inst.zoomed = not inst.zoomed
  apply_split_size(inst)
end

function M.rename(inst)
  inst = inst or current_or_active()
  if not inst or not buf_valid(inst) then
    require("charm.ui.notify").push("no active terminal", "info")
    return
  end
  require("charm.ui.input").ask({
    title = "Rename Terminal #" .. inst.id,
    default = inst.name or "",
    placeholder = "Terminal name...",
  }, function(value)
    if value == nil or not buf_valid(inst) then
      return
    end
    inst.name = vim.trim(value)
    refresh_all_chrome()
    if win_valid(inst) then
      pcall(vim.api.nvim_set_current_win, inst.win)
    end
  end)
end

local function ensure_live_terminal()
  cleanup_dead()
  local inst = current_or_active()
  if inst and buf_valid(inst) and job_running(inst) then
    if not win_valid(inst) then
      open_window(inst, { enter = false, insert = false })
    end
    return inst
  end
  for i = #instances, 1, -1 do
    local cand = instances[i]
    if not cand.named_key and buf_valid(cand) and job_running(cand) then
      if not win_valid(cand) then
        open_window(cand, { enter = false, insert = false })
      end
      return cand
    end
  end
  return create_instance({ kind = "bottom", enter = false })
end

function M.send(text)
  if text == nil then
    return
  end
  local str = tostring(text)
  if str == "" then
    return
  end
  local inst = ensure_live_terminal()
  if not inst or not inst.job or not job_running(inst) then
    require("charm.ui.notify").push("terminal job not running", "warn")
    return
  end
  if str:sub(-1) ~= "\n" then
    str = str .. "\n"
  end
  pcall(vim.api.nvim_chan_send, inst.job, str)
  if win_valid(inst) and buf_valid(inst) then
    local last = vim.api.nvim_buf_line_count(inst.buf)
    pcall(vim.api.nvim_win_set_cursor, inst.win, { last, 0 })
  end
end

function M.send_line()
  local line = vim.api.nvim_get_current_line()
  if not line or vim.trim(line) == "" then
    return
  end
  M.send(line)
end

function M.send_selection()
  local mode = vim.fn.mode()
  local lines
  if mode == "v" or mode == "V" or mode == "\22" then
    local p1 = vim.fn.getpos("v")
    local p2 = vim.fn.getpos(".")
    local l1, c1 = p1[2], p1[3]
    local l2, c2 = p2[2], p2[3]
    if l1 > l2 or (l1 == l2 and c1 > c2) then
      l1, l2 = l2, l1
      c1, c2 = c2, c1
    end
    lines = vim.api.nvim_buf_get_lines(0, l1 - 1, l2, false)
    if mode == "v" and #lines > 0 then
      lines[#lines] = lines[#lines]:sub(1, c2)
      lines[1] = lines[1]:sub(c1)
    end
    local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
    vim.api.nvim_feedkeys(esc, "nx", false)
  else
    local l1 = vim.fn.line("'<")
    local l2 = vim.fn.line("'>")
    if l1 <= 0 or l2 <= 0 then
      return
    end
    if l1 > l2 then
      l1, l2 = l2, l1
    end
    lines = vim.api.nvim_buf_get_lines(0, l1 - 1, l2, false)
  end

  if not lines or #lines == 0 then
    return
  end
  local payload = table.concat(lines, "\n")
  if vim.trim(payload) == "" then
    return
  end
  M.send(payload)
end

function M.send_prompt()
  require("charm.ui.input").ask({
    title = "Run in Terminal",
    placeholder = "Command to run...",
  }, function(cmd)
    if not cmd or vim.trim(cmd) == "" then
      return
    end
    M.send(cmd)
  end)
end

function M.run_float(cmd, title)
  if not cmd then
    return nil
  end
  local key = title or (type(cmd) == "table" and cmd[1] or tostring(cmd))
  local existing = named[key]
  if existing and buf_valid(existing) and job_running(existing) then
    if win_valid(existing) then
      close_win(existing)
    else
      open_window(existing)
    end
    return existing
  end
  if existing then
    remove_instance(existing)
  end

  next_id = next_id + 1
  local cwd = project_cwd()
  local width = math.max(44, math.floor(vim.o.columns * 0.88))
  local height = math.max(12, math.floor(vim.o.lines * 0.82))

  local buf, win = float.open({
    keep_buftype = true,
    bufhidden = "hide",
    filetype = "charm_terminal",
    title = title or key,
    title_info = short_cwd(cwd),
    hints = {
      { "c-t", "hide" },
      { "esc esc", "normal" },
    },
    width = width,
    height = math.max(6, height - 4),
    scrim = true,
    border = "rounded",
    zindex = 55,
    enter = true,
  })
  if not buf or not win then
    return nil
  end

  local inst = {
    id = next_id,
    kind = "float",
    name = "",
    title = title or key,
    subtitle = short_cwd(cwd),
    cwd = cwd,
    named_key = key,
    buf = buf,
    win = win,
    job = nil,
    cmd = cmd,
    close_on_exit = true,
  }
  instances[#instances + 1] = inst
  named[key] = inst
  active_id = inst.id

  configure_win(win, inst)

  vim.api.nvim_buf_call(buf, function()
    inst.job = vim.fn.jobstart(cmd, {
      term = true,
      cwd = cwd,
      on_exit = function(_, code)
        vim.schedule(function()
          inst.job = nil
          if code == 0 then
            if win_valid(inst) then
              float.close(inst.win)
              inst.win = nil
            end
            remove_instance(inst)
          elseif buf_valid(inst) then
            vim.keymap.set("n", "q", function()
              if win_valid(inst) then
                float.close(inst.win)
                inst.win = nil
              end
              remove_instance(inst)
            end, { buffer = inst.buf, nowait = true, silent = true })
            vim.keymap.set("n", "<Esc>", function()
              if win_valid(inst) then
                float.close(inst.win)
                inst.win = nil
              end
              remove_instance(inst)
            end, { buffer = inst.buf, nowait = true, silent = true })
          end
        end)
      end,
    })
  end)

  bind_term_keymaps(inst)

  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      if inst.win == win then
        inst.win = nil
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      inst.win = nil
      inst.buf = nil
      if named[key] == inst then
        named[key] = nil
      end
      for i, item in ipairs(instances) do
        if item == inst then
          table.remove(instances, i)
          break
        end
      end
    end,
  })

  vim.cmd("startinsert")
  return inst
end

function M.kill(inst)
  cleanup_dead()
  local target = inst or current_or_active()
  if not target then
    target = instances[#instances]
  end
  if not target then
    require("charm.ui.notify").push("no active terminal", "info")
    return
  end
  local label = target.named_key and (target.title or target.named_key)
    or ("term #" .. target.id .. (target.name ~= "" and (" · " .. target.name) or ""))
  if target.named_key and win_valid(target) then
    float.close(target.win)
    target.win = nil
  end
  remove_instance(target)
  require("charm.ui.notify").push("killed " .. label, "info")
end

local function tail_lines(buf, count)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return { "(closed)" }
  end
  local total = vim.api.nvim_buf_line_count(buf)
  local last = total
  while last > 1 do
    local line = vim.api.nvim_buf_get_lines(buf, last - 1, last, false)[1] or ""
    if line:match("%S") then
      break
    end
    last = last - 1
  end
  local start = math.max(0, last - (count or 36))
  local lines = vim.api.nvim_buf_get_lines(buf, start, last, false)
  if #lines == 0 then
    return { "(empty)" }
  end
  return lines
end

function M.select()
  cleanup_dead()
  if #instances == 0 then
    M.new("bottom")
    return
  end
  local items = {}
  for _, inst in ipairs(instances) do
    local live = job_running(inst)
    local dot = live and "●" or "○"
    local status = live and "live" or "exited"
    local vis = win_valid(inst) and "open" or "hidden"
    local label = inst.named_key and (inst.title or inst.named_key)
      or ("#" .. inst.id .. (inst.name ~= "" and (" · " .. inst.name) or ""))
    items[#items + 1] = {
      text = string.format("%s %s  [%s]", dot, label, inst.kind),
      sub = string.format("%s · %s", status, vis),
      sub_hl = live and "CharmDim" or "CharmFaint",
      inst = inst,
    }
  end
  require("charm.ui.picker").open({
    title = "Terminals",
    items = items,
    preview = function(item)
      local inst = item.inst
      local ptitle = inst.named_key and (inst.title or inst.named_key) or format_float_title(inst)
      return tail_lines(inst.buf, 40), "text", nil, ptitle
    end,
    hints = {
      { "enter", "focus" },
      { "esc", "close" },
    },
    on_close = function(res)
      if res and res.item and res.item.inst and buf_valid(res.item.inst) then
        open_window(res.item.inst)
      end
    end,
  })
end

M.pick = M.select

function M.setup()
  vim.keymap.set({ "n", "t" }, "<C-t>", function()
    M.toggle()
  end, { nowait = true, silent = true, desc = "toggle terminal" })

  -- Double-Esc leaves terminal mode without hijacking single Esc for TUIs/vi-mode
  vim.keymap.set("t", "<Esc><Esc>", [[<C-\><C-n>]], { nowait = true, silent = true, desc = "terminal normal mode" })

  -- Seamless window navigation out of terminal mode
  for _, dir in ipairs({ "h", "j", "k", "l" }) do
    vim.keymap.set("t", "<C-" .. dir .. ">", function()
      require("charm.core.layout").nav(dir)
    end, { silent = true, desc = "navigate " .. dir })
  end

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = augroup,
    callback = function()
      for _, inst in ipairs(instances) do
        if inst.job and job_running(inst) then
          pcall(vim.fn.jobstop, inst.job)
        end
      end
    end,
  })
end

return M
