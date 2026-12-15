local float = require("charm.float")
local util = require("charm.util")

local M = {}

local current
local ns = vim.api.nvim_create_namespace("charm_picker")

local Picker = {}
Picker.__index = Picker

local function chunks_for(text, positions, selected, width)
  local hl = selected and "CharmSelect" or "CharmFile"
  local match = selected and "CharmMatchSel" or "CharmMatch"
  local muted = selected and "CharmSelectMuted" or "CharmMuted"
  local chars = util.chars(text)
  local pos = {}
  for _, p in ipairs(positions or {}) do
    pos[p] = true
  end
  local parts = {}
  local buf = {}
  local hot = false
  local function flush(group)
    if #buf > 0 then
      parts[#parts + 1] = { table.concat(buf), group }
      buf = {}
    end
  end
  for i, ch in ipairs(chars) do
    local is = pos[i] == true
    if is ~= hot and #buf > 0 then
      flush(hot and match or hl)
    end
    hot = is
    buf[#buf + 1] = ch
  end
  flush(hot and match or hl)
  if #parts == 0 then
    parts[1] = { "", hl }
  end
  local width_now = 0
  for _, part in ipairs(parts) do
    width_now = width_now + util.display_width(part[1])
  end
  local gap = width - width_now
  if gap > 0 then
    parts[#parts + 1] = { string.rep(" ", gap), selected and "CharmSelect" or muted }
  end
  return parts
end

function Picker:filter()
  local q = self.query
  if q == "" then
    self.filtered = self.items
    return
  end
  local scored = {}
  for _, item in ipairs(self.items) do
    local hay = self.format(item, false)
    local sc, pos = util.score(q, hay)
    if sc then
      scored[#scored + 1] = { item = item, score = sc, pos = pos }
    end
  end
  table.sort(scored, function(a, b)
    if a.score == b.score then
      return (a.item.text or "") < (b.item.text or "")
    end
    return a.score > b.score
  end)
  local out = {}
  for i = 1, math.min(#scored, 400) do
    local row = scored[i]
    row.item._pos = row.pos
    out[i] = row.item
  end
  self.filtered = out
end

function Picker:render()
  if not self.win or not vim.api.nvim_win_is_valid(self.win) then
    return
  end
  self:filter()
  if self.cursor > #self.filtered then
    self.cursor = math.max(1, #self.filtered)
  end
  if self.cursor < 1 then
    self.cursor = 1
  end
  local height = vim.api.nvim_win_get_height(self.win)
  local width = vim.api.nvim_win_get_width(self.win)
  local view = math.max(1, height - 1)
  local start = 1
  if self.cursor > view then
    start = self.cursor - view + 1
  end
  local virt = {}
  if #self.filtered == 0 then
    local msg = self.loading and "loading…" or (self.query == "" and "nothing here" or "no matches")
    virt[1] = { { "  " .. msg, "CharmFaint" }, { string.rep(" ", math.max(0, width - util.display_width(msg) - 2)), "CharmFaint" } }
  else
    for i = start, start + view - 1 do
      local item = self.filtered[i]
      if not item then
        break
      end
      local selected = i == self.cursor
      local text = self.format(item, selected)
      local pad = width
      local prefix
      if item.path and item.path ~= "" then
        local ic = require("charm.icons").for_path(item.path)
        prefix = { ic.glyph .. " ", selected and ic.group or ic.group }
        pad = width - util.display_width(prefix[1])
      end
      local row = chunks_for(text, self.query ~= "" and item._pos or nil, selected, math.max(4, pad))
      if prefix then
        table.insert(row, 1, prefix)
      end
      virt[#virt + 1] = row
    end
  end
  vim.api.nvim_buf_clear_namespace(self.buf, ns, 0, -1)
  local count = string.format("%d", #self.filtered)
  vim.api.nvim_buf_set_extmark(self.buf, ns, 0, 0, {
    virt_text = {
      { "❯ ", "CharmPrompt" },
    },
    virt_text_pos = "inline",
    virt_lines = virt,
    right_gravity = false,
  })
  vim.api.nvim_buf_set_extmark(self.buf, ns, 0, 0, {
    virt_text = { { count, "CharmFaint" } },
    virt_text_pos = "right_align",
  })
end

function Picker:move(delta)
  if #self.filtered == 0 then
    return
  end
  self.cursor = self.cursor + delta
  if self.cursor < 1 then
    self.cursor = #self.filtered
  elseif self.cursor > #self.filtered then
    self.cursor = 1
  end
  self:render()
end

function Picker:chosen()
  return self.filtered[self.cursor]
end

function Picker:close(value)
  if self.closed then
    return
  end
  self.closed = true
  if self.job then
    pcall(function()
      self.job:kill(9)
    end)
  end
  if vim.fn.mode():match("^[iR]") then
    vim.cmd("stopinsert")
  end
  float.scrim_pop()
  float.close(self.win)
  if current == self then
    current = nil
  end
  local cb = self.on_close
  self.on_close = nil
  if cb then
    vim.schedule(function()
      cb(value)
    end)
  end
end

function Picker:set_items(items)
  self.items = items or {}
  self.loading = false
  self.cursor = 1
  self:render()
end

local function bind(self)
  local function map(mode, lhs, rhs)
    vim.keymap.set(mode, lhs, rhs, { buffer = self.buf, nowait = true, silent = true })
  end
  local function accept(how)
    return function()
      local item = self:chosen()
      self:close(item and { item = item, how = how } or nil)
    end
  end
  map("i", "<CR>", accept("edit"))
  map("n", "<CR>", accept("edit"))
  map("i", "<C-v>", accept("vsplit"))
  map("i", "<C-x>", accept("split"))
  map("i", "<C-t>", accept("tab"))
  map("i", "<Down>", function()
    self:move(1)
  end)
  map("i", "<C-n>", function()
    self:move(1)
  end)
  map("i", "<Tab>", function()
    self:move(1)
  end)
  map("i", "<Up>", function()
    self:move(-1)
  end)
  map("i", "<C-p>", function()
    self:move(-1)
  end)
  map("i", "<S-Tab>", function()
    self:move(-1)
  end)
  map({ "i", "n" }, "<Esc>", function()
    self:close(nil)
  end)
  map({ "i", "n" }, "<C-c>", function()
    self:close(nil)
  end)
  vim.api.nvim_create_autocmd("TextChangedI", {
    buffer = self.buf,
    callback = function()
      if self.closed then
        return
      end
      local line = vim.api.nvim_buf_get_lines(self.buf, 0, 1, false)[1] or ""
      if line == self.query then
        return
      end
      self.query = line
      self.cursor = 1
      self:render()
      if self.on_query then
        self.on_query(self, line)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = self.buf,
    once = true,
    callback = function()
      self:close(nil)
    end,
  })
end

function M.open(opts)
  opts = opts or {}
  if current then
    current.on_close = nil
    current:close(nil)
  end
  if not util.has_ui() then
    return nil
  end
  local width = opts.width or math.max(46, math.min(78, math.floor(vim.o.columns * 0.62)))
  local height = opts.height or math.max(8, math.min(18, math.floor(vim.o.lines * 0.5)))
  float.scrim_push()
  local buf, win = float.open({
    title = opts.title or "pick",
    lines = { "" },
    width = width,
    height = height,
    enter = true,
    modifiable = true,
    filetype = "charm_picker",
    zindex = 60,
    hints = opts.hints or {
      { "enter", "open" },
      { "c-v", "vsplit" },
      { "c-x", "split" },
      { "esc", "close" },
    },
  })
  vim.bo[buf].modifiable = true
  local self = setmetatable({
    buf = buf,
    win = win,
    items = opts.items or {},
    filtered = {},
    query = "",
    cursor = 1,
    loading = opts.loading or false,
    format = opts.format or function(item)
      return item.text or item.path or tostring(item)
    end,
    on_close = opts.on_close,
    on_query = opts.on_query,
    job = nil,
    closed = false,
  }, Picker)
  current = self
  bind(self)
  self:render()
  vim.cmd("startinsert!")
  return self
end

local function edit(path, how)
  if not path or path == "" then
    return
  end
  path = vim.fn.fnamemodify(path, ":p")
  if how == "vsplit" then
    vim.cmd("vsplit " .. vim.fn.fnameescape(path))
  elseif how == "split" then
    vim.cmd("split " .. vim.fn.fnameescape(path))
  elseif how == "tab" then
    vim.cmd("tabedit " .. vim.fn.fnameescape(path))
  else
    vim.cmd("edit " .. vim.fn.fnameescape(path))
  end
end

local function consume(stdout_fn)
  local rest = ""
  return function(_, data)
    if not data or data == "" then
      return
    end
    rest = rest .. data
    local lines = {}
    local last = 1
    while true do
      local nl = rest:find("\n", last, true)
      if not nl then
        break
      end
      lines[#lines + 1] = rest:sub(last, nl - 1)
      last = nl + 1
    end
    rest = rest:sub(last)
    if #lines > 0 then
      vim.schedule(function()
        stdout_fn(lines)
      end)
    end
  end, function()
    if rest ~= "" then
      local leftover = rest
      rest = ""
      vim.schedule(function()
        stdout_fn({ leftover })
      end)
    end
  end
end

function M.files()
  local root = require("charm.git").root() or vim.fn.getcwd()
  local cmd
  if util.executable("rg") then
    cmd = { "rg", "--files", "--hidden", "--glob", "!.git", "--glob", "!**/.git/**", "--color", "never", "--glob", "!**/node_modules/**" }
  elseif util.executable("fd") then
    cmd = { "fd", "--type", "f", "--hidden", "--exclude", ".git", "--exclude", "node_modules" }
  else
    cmd = { "find", ".", "-type", "f", "-not", "-path", "*/.git/*", "-not", "-path", "*/node_modules/*" }
  end
  local picker = M.open({
    title = "files",
    loading = true,
    format = function(item)
      local name = vim.fn.fnamemodify(item.path, ":t")
      local dir = vim.fn.fnamemodify(item.path, ":h")
      if dir == "." or dir == "" then
        return name
      end
      return name .. "  " .. dir
    end,
    on_close = function(res)
      if res and res.item then
        edit(res.item.path, res.how)
      end
    end,
  })
  if not picker then
    return
  end
  local items = {}
  local on_lines, flush = consume(function(lines)
    if picker.closed then
      return
    end
    for _, line in ipairs(lines) do
      line = line:gsub("^%./", "")
      if line ~= "" then
        items[#items + 1] = { text = line, path = line }
      end
    end
    if #items % 80 == 0 then
      picker:set_items(items)
      picker.loading = true
    end
  end)
  picker.job = vim.system(cmd, {
    cwd = root,
    text = true,
    stdout = on_lines,
  }, function()
    vim.schedule(function()
      flush()
      if not picker.closed then
        picker:set_items(items)
      end
    end)
  end)
end

function M.grep(seed)
  local root = require("charm.git").root() or vim.fn.getcwd()
  local picker
  local timer
  local function run(query)
    if picker.job then
      pcall(function()
        picker.job:kill(9)
      end)
    end
    if query == "" or not util.executable("rg") then
      picker:set_items({})
      return
    end
    picker.loading = true
    local items = {}
    local on_lines, flush = consume(function(lines)
      if picker.closed then
        return
      end
      for _, line in ipairs(lines) do
        local path, lnum, col, text = line:match("^(.-):(%d+):(%d+):(.*)$")
        if path then
          items[#items + 1] = {
            text = path .. ":" .. lnum .. "  " .. text,
            path = path,
            lnum = tonumber(lnum),
            col = tonumber(col),
          }
          if #items >= 300 then
            break
          end
        end
      end
      picker:set_items(items)
      picker.loading = true
    end)
    picker.job = vim.system({
      "rg",
      "--vimgrep",
      "--smart-case",
      "--hidden",
      "--glob",
      "!.git",
      "--color",
      "never",
      "--max-columns",
      "240",
      "--",
      query,
    }, { cwd = root, text = true, stdout = on_lines }, function()
      vim.schedule(function()
        flush()
        if not picker.closed then
          picker.loading = false
          picker:set_items(items)
        end
      end)
    end)
  end
  picker = M.open({
    title = "grep",
    loading = false,
    on_query = function(_, query)
      if timer then
        pcall(vim.fn.timer_stop, timer)
      end
      timer = vim.fn.timer_start(90, function()
        run(query)
      end)
    end,
    on_close = function(res)
      if timer then
        pcall(vim.fn.timer_stop, timer)
      end
      if res and res.item and res.item.path then
        edit(res.item.path, res.how)
        if res.item.lnum then
          vim.api.nvim_win_set_cursor(0, { res.item.lnum, math.max((res.item.col or 1) - 1, 0) })
        end
      end
    end,
  })
  if picker and seed and seed ~= "" then
    vim.api.nvim_buf_set_lines(picker.buf, 0, -1, false, { seed })
    picker.query = seed
    run(seed)
  end
end

function M.buffers()
  local items = {}
  local cur = vim.api.nvim_get_current_buf()
  for _, info in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
    local name = info.name ~= "" and util.relpath(info.name) or "[unnamed]"
    items[#items + 1] = {
      text = name,
      buf = info.bufnr,
      path = info.name,
      current = info.bufnr == cur,
    }
  end
  M.open({
    title = "buffers",
    items = items,
    format = function(item)
      return (item.current and "● " or "  ") .. item.text
    end,
    on_close = function(res)
      if res and res.item and vim.api.nvim_buf_is_valid(res.item.buf) then
        if res.how == "vsplit" then
          vim.cmd("vsplit")
        elseif res.how == "split" then
          vim.cmd("split")
        end
        vim.api.nvim_set_current_buf(res.item.buf)
      end
    end,
  })
end

function M.recent()
  local data = util.read_json(util.data_dir() .. "/recent.json") or {}
  local items = {}
  for _, path in ipairs(data) do
    if vim.fn.filereadable(path) == 1 then
      items[#items + 1] = { text = util.relpath(path), path = path }
    end
  end
  M.open({
    title = "recent",
    items = items,
    on_close = function(res)
      if res and res.item then
        edit(res.item.path, res.how)
      end
    end,
  })
end

function M.diagnostics()
  local items = {}
  for _, d in ipairs(vim.diagnostic.get(nil)) do
    local name = vim.api.nvim_buf_is_valid(d.bufnr) and util.relpath(vim.api.nvim_buf_get_name(d.bufnr)) or "?"
    local sev = ({ "E", "W", "I", "H" })[d.severity] or "I"
    items[#items + 1] = {
      text = sev .. "  " .. name .. ":" .. (d.lnum + 1) .. "  " .. d.message,
      buf = d.bufnr,
      lnum = d.lnum + 1,
      col = d.col,
    }
  end
  M.open({
    title = "diagnostics",
    items = items,
    on_close = function(res)
      if res and res.item and vim.api.nvim_buf_is_valid(res.item.buf) then
        vim.api.nvim_set_current_buf(res.item.buf)
        vim.api.nvim_win_set_cursor(0, { res.item.lnum, res.item.col or 0 })
      end
    end,
  })
end

function M.git_status()
  require("charm.git").refresh(true)
  vim.defer_fn(function()
    local items = require("charm.git").status_items()
    M.open({
      title = "git",
      items = items,
      on_close = function(res)
        if res and res.item then
          local root = require("charm.git").root() or vim.fn.getcwd()
          edit(root .. "/" .. res.item.path, res.how)
        end
      end,
    })
  end, 80)
end

function M.git_log()
  require("charm.git").log_items(function(items)
    M.open({
      title = "log",
      items = items,
      format = function(item)
        return item.text .. "  " .. (item.author or "")
      end,
      hints = {
        { "enter", "show" },
        { "esc", "close" },
      },
      on_close = function(res)
        if not res or not res.item then
          return
        end
        vim.system({ "git", "show", "--stat", res.item.hash }, { text = true }, function(obj)
          vim.schedule(function()
            local lines = vim.split(obj.stdout or obj.stderr or "", "\n", { trimempty = false })
            local buf, win = float.open({
              title = res.item.hash,
              lines = lines,
              width = math.min(88, vim.o.columns - 6),
              height = math.min(24, math.max(8, #lines)),
              filetype = "git",
              hints = { { "q", "close" } },
            })
            vim.keymap.set("n", "q", function()
              float.close(win)
            end, { buffer = buf, nowait = true })
            vim.keymap.set("n", "<esc>", function()
              float.close(win)
            end, { buffer = buf, nowait = true })
          end)
        end)
      end,
    })
  end)
end

function M.marks()
  local items = {}
  local function add(list, global)
    for _, mark in ipairs(list) do
      local m = mark.mark
      if m and m:match("^'[a-zA-Z]$") then
        local text = m:sub(2) .. "  " .. (mark.file or "") .. ":" .. (mark.pos and mark.pos[2] or "")
        items[#items + 1] = { text = text, mark = m, global = global, file = mark.file, pos = mark.pos }
      end
    end
  end
  add(vim.fn.getmarklist(vim.api.nvim_get_current_buf()), false)
  add(vim.fn.getmarklist(), true)
  M.open({
    title = "marks",
    items = items,
    on_close = function(res)
      if res and res.item then
        vim.cmd("normal! `" .. res.item.mark:sub(2))
      end
    end,
  })
end

function M.jumps()
  local list = vim.fn.getjumplist()
  local items = {}
  local jumps = list[1] or {}
  for i = #jumps, 1, -1 do
    local j = jumps[i]
    local buf = j.bufnr
    if vim.api.nvim_buf_is_valid(buf) then
      local name = util.relpath(vim.api.nvim_buf_get_name(buf))
      items[#items + 1] = {
        text = name .. ":" .. (j.lnum or 1),
        buf = buf,
        lnum = j.lnum or 1,
        col = j.col or 0,
      }
    end
  end
  M.open({
    title = "jumps",
    items = items,
    on_close = function(res)
      if res and res.item and vim.api.nvim_buf_is_valid(res.item.buf) then
        vim.api.nvim_set_current_buf(res.item.buf)
        pcall(vim.api.nvim_win_set_cursor, 0, { res.item.lnum, res.item.col })
      end
    end,
  })
end

function M.commands()
  local items = {}
  for name, cmd in pairs(vim.api.nvim_get_commands({})) do
    if cmd.nargs ~= nil then
      items[#items + 1] = { text = name .. "  " .. (cmd.definition or ""), command = name }
    end
  end
  table.sort(items, function(a, b)
    return a.command < b.command
  end)
  M.open({
    title = "commands",
    items = items,
    hints = {
      { "enter", "run" },
      { "esc", "close" },
    },
    on_close = function(res)
      if res and res.item then
        vim.cmd(res.item.command)
      end
    end,
  })
end

function M.select(items, opts, on_choice)
  opts = opts or {}
  local format = opts.format_item or tostring
  local rows = {}
  for i, item in ipairs(items) do
    rows[i] = { text = format(item), item = item, index = i }
  end
  if not util.has_ui() then
    on_choice(items[1], 1)
    return
  end
  M.open({
    title = (opts.prompt or "select"):gsub("[:%s]+$", ""),
    items = rows,
    hints = {
      { "enter", "choose" },
      { "esc", "cancel" },
    },
    on_close = function(res)
      if res and res.item then
        on_choice(res.item.item, res.item.index)
      else
        on_choice(nil, nil)
      end
    end,
  })
end

function M.track(path)
  if not path or path == "" or vim.fn.filereadable(path) == 0 then
    return
  end
  path = vim.fn.fnamemodify(path, ":p")
  local file = util.data_dir() .. "/recent.json"
  local list = util.read_json(file) or {}
  local next_list = { path }
  for _, old in ipairs(list) do
    if old ~= path and #next_list < 40 then
      next_list[#next_list + 1] = old
    end
  end
  util.write_json(file, next_list)
end

function M.setup()
  vim.ui.select = M.select
  vim.ui.input = function(opts, on_confirm)
    require("charm.input").ask(opts, on_confirm)
  end
  vim.api.nvim_create_autocmd("BufEnter", {
    group = vim.api.nvim_create_augroup("charm_recent", { clear = true }),
    callback = function(ev)
      if vim.bo[ev.buf].buftype == "" then
        M.track(vim.api.nvim_buf_get_name(ev.buf))
      end
    end,
  })
end

return M
