local util = require("charm.util")

local M = {}

local LOGO = {
  "█▀▀▄ █   █ ▀█▀ █▄ ▄█",
  "█  █ █   █  █  █ ▀ █",
  "█  █ ▀▄ ▄▀  █  █   █",
  "▀  ▀   █   ▄█▄ ▀   ▀",
}

local ns = vim.api.nvim_create_namespace("charm_dash")
local items = {}
local cursor = 1
local bufnr
local row_of = {}
local painting = false

local function actions()
  local recent = util.read_json(util.data_dir() .. "/recent.json") or {}
  local rows = {
    { section = "go", label = "find files", key = "f", run = function() require("charm.picker").files() end },
    { section = "go", label = "live grep", key = "/", run = function() require("charm.picker").grep() end },
    { section = "go", label = "explorer", key = "e", run = function() require("charm.explorer").toggle() end },
    { section = "go", label = "buffers", key = "b", run = function() require("charm.picker").buffers() end },
    { section = "go", label = "crush", hint = "spc k", run = function() require("charm.crush").toggle() end },
    { section = "go", label = "help", key = "?", run = function() require("charm.help").open() end },
  }
  local shown = 0
  for _, path in ipairs(recent) do
    if shown >= 5 then
      break
    end
    if vim.fn.filereadable(path) == 1 then
      shown = shown + 1
      rows[#rows + 1] = {
        section = "recent",
        label = util.relpath(path),
        path = path,
        key = tostring(shown),
        run = function()
          vim.cmd("edit " .. vim.fn.fnameescape(path))
        end,
      }
    end
  end
  return rows
end

local function crush_word()
  local crush = require("charm.state").get("crush") or {}
  if crush.busy then
    return "busy", "CharmSuccess"
  end
  if crush.pending then
    return "waiting", "CharmHey"
  end
  if crush.status == "ready" then
    if crush.model and crush.model ~= "" then
      return util.truncate(crush.model, 22), "CharmFaint"
    end
    return "ready", "CharmSuccess"
  end
  if crush.status == "starting" then
    return "starting", "CharmFaint"
  end
  return "offline", "CharmFaint"
end

local function join(parts)
  local text, spans, at = {}, {}, 1
  for _, part in ipairs(parts) do
    local piece = part[1]
    text[#text + 1] = piece
    if part[2] and #piece > 0 then
      spans[#spans + 1] = { at, #piece, part[2] }
    end
    at = at + #piece
  end
  return table.concat(text), spans
end

local function shift(text, spans, n)
  if n <= 0 then
    return text, spans
  end
  local pad = string.rep(" ", n)
  local moved = {}
  for _, span in ipairs(spans) do
    moved[#moved + 1] = { span[1] + n, span[2], span[3] }
  end
  return pad .. text, moved
end

local function logo_spans(line)
  local spans = {}
  local chars = util.chars(line)
  local byte = 1
  for i, ch in ipairs(chars) do
    if ch ~= " " then
      local idx = math.floor((i - 1) * 23 / math.max(#chars - 1, 1))
      spans[#spans + 1] = { byte, #ch, "CharmWord" .. idx }
    end
    byte = byte + #ch
  end
  return spans
end

local function paint()
  if painting or not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  painting = true
  local width = vim.api.nvim_win_get_width(0)
  local height = vim.api.nvim_win_get_height(0)
  if width < 20 or height < 8 then
    painting = false
    return
  end
  local key_w = 8
  local blocks = {}
  local function add(text, spans, idx, align)
    blocks[#blocks + 1] = { text = text, spans = spans or {}, idx = idx, align = align or "left" }
  end
  for _, line in ipairs(LOGO) do
    add(line, logo_spans(line), nil, "center")
  end
  local project = vim.fn.fnamemodify(vim.fn.getcwd(), ":t")
  if project == "" then
    project = "neovim"
  end
  local git = require("charm.state").get("git") or {}
  local branch = git.branch or ""
  local added = git.added or 0
  local deleted = git.deleted or 0
  local word, word_hl = crush_word()
  local function meta_parts(with_branch, with_diff)
    local parts = {
      { "╱", "CharmSlash0" },
      { "╱", "CharmSlash3" },
      { "╱", "CharmSlash6" },
      { "╱", "CharmSlash9" },
      { "  ", nil },
      { util.truncate(project, 16), "CharmDim" },
    }
    if with_branch and branch ~= "" then
      parts[#parts + 1] = { "  ·  ", "CharmSep" }
      parts[#parts + 1] = { util.truncate(branch, 14), "CharmGitBranch" }
    end
    if with_diff and (added > 0 or deleted > 0) then
      parts[#parts + 1] = { "  ·  ", "CharmSep" }
      if added > 0 then
        parts[#parts + 1] = { "+" .. added, "CharmGitAdd" }
      end
      if added > 0 and deleted > 0 then
        parts[#parts + 1] = { " ", nil }
      end
      if deleted > 0 then
        parts[#parts + 1] = { "-" .. deleted, "CharmGitDel" }
      end
    end
    parts[#parts + 1] = { "  ·  ", "CharmSep" }
    parts[#parts + 1] = { word, word_hl }
    return parts
  end
  local meta_text, meta_spans = join(meta_parts(true, true))
  if util.display_width(meta_text) > math.min(42, width - 6) then
    meta_text, meta_spans = join(meta_parts(true, false))
  end
  if util.display_width(meta_text) > math.min(42, width - 6) then
    meta_text, meta_spans = join(meta_parts(false, false))
  end
  add(meta_text, meta_spans, nil, "left")
  add("")
  local have_recent = false
  for _, item in ipairs(items) do
    if item.section == "recent" then
      have_recent = true
      break
    end
  end
  for i, item in ipairs(items) do
    if item.section == "recent" then
      break
    end
    local key = item.key or item.hint or ""
    local label = util.truncate(item.label, 24)
    local selected = i == cursor
    local cell = util.pad(key, key_w)
    local text, spans = join({
      { key, selected and "CharmPrimary" or "CharmHintKey" },
      { cell:sub(#key + 1), nil },
      { label, selected and "Normal" or "CharmDim" },
    })
    add(text, spans, i, "left")
  end
  if have_recent then
    add("")
    add("recent", { { 1, 6, "CharmSection" } }, nil, "left")
    for i, item in ipairs(items) do
      if item.section == "recent" then
        local ic = require("charm.icons").for_path(item.path or item.label)
        local selected = i == cursor
        local cell = util.pad(item.key or "", key_w)
        local label = util.truncate(item.label, 22)
        local text, spans = join({
          { item.key or "", selected and "CharmPrimary" or "CharmFaint" },
          { cell:sub(#(item.key or "") + 1), nil },
          { ic.glyph, ic.group },
          { "  ", nil },
          { label, selected and "Normal" or "CharmMuted" },
        })
        add(text, spans, i, "left")
      end
    end
  end
  add("")
  local hint, hint_spans = join({
    { "j k", "CharmHintKey" },
    { "  move", "CharmHintDesc" },
    { "  •  ", "CharmSep" },
    { "enter", "CharmHintKey" },
    { "  open", "CharmHintDesc" },
  })
  add(hint, hint_spans, nil, "left")
  local logo_w = util.display_width(LOGO[1])
  local block_w = logo_w
  for _, block in ipairs(blocks) do
    if block.align == "center" then
      block_w = math.max(block_w, util.display_width(block.text))
    end
  end
  block_w = math.min(math.max(block_w, logo_w), width - 4)
  local inset = math.max(0, math.floor((block_w - logo_w) / 2))
  local left = math.max(3, math.floor((width - block_w) / 2) + 1)
  for _, block in ipairs(blocks) do
    local extra = inset
    if block.align == "center" then
      extra = math.max(0, math.floor((block_w - util.display_width(block.text)) / 2))
    end
    block.text, block.spans = shift(block.text, block.spans, left - 1 + extra)
    if util.display_width(block.text) > width then
      block.text = util.truncate(block.text, width)
    end
  end
  local top = math.max(0, math.floor((height - #blocks) / 2))
  local lines = {}
  local placed = {}
  row_of = {}
  for _ = 1, top do
    lines[#lines + 1] = ""
    placed[#placed + 1] = {}
  end
  local selected_row
  for _, block in ipairs(blocks) do
    lines[#lines + 1] = block.text
    placed[#placed + 1] = block.spans
    if block.idx then
      row_of[#lines] = block.idx
      if block.idx == cursor then
        selected_row = #lines
      end
    end
  end
  while #lines < height do
    lines[#lines + 1] = ""
    placed[#placed + 1] = {}
  end
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  for row, spans in ipairs(placed) do
    local line = lines[row] or ""
    for _, span in ipairs(spans) do
      local start = span[1] - 1
      local stop = start + span[2]
      if start >= 0 and start < #line and stop > start then
        pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, row - 1, start, {
          end_col = math.min(#line, stop),
          hl_group = span[3],
        })
      end
    end
  end
  if selected_row then
    local rail_col = math.max(0, left + inset - 2)
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, selected_row - 1, rail_col, {
      virt_text = { { "▌", "CharmRail" } },
      virt_text_pos = "overlay",
    })
    if vim.api.nvim_get_current_buf() == bufnr then
      pcall(vim.api.nvim_win_set_cursor, 0, { selected_row, rail_col })
    end
  end
  painting = false
end

local function activate()
  local item = items[cursor]
  if item and item.run then
    item.run()
  end
end

local function move(delta)
  if #items == 0 then
    return
  end
  cursor = cursor + delta
  if cursor < 1 then
    cursor = #items
  elseif cursor > #items then
    cursor = 1
  end
  paint()
end

local function follow_cursor()
  if painting or not bufnr or vim.api.nvim_get_current_buf() ~= bufnr then
    return
  end
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  local idx = row_of[lnum]
  if idx and idx ~= cursor then
    cursor = idx
    paint()
  end
end

function M.open()
  items = actions()
  cursor = 1
  local cur = vim.api.nvim_get_current_buf()
  local reuse = vim.api.nvim_buf_get_name(cur) == "" and vim.bo[cur].buftype == "" and not vim.bo[cur].modified
  local buf = reuse and cur or vim.api.nvim_create_buf(false, true)
  if not reuse then
    vim.api.nvim_set_current_buf(buf)
  end
  pcall(vim.api.nvim_buf_set_name, buf, "charm://welcome")
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "charm_dash"
  vim.bo[buf].modifiable = true
  bufnr = buf
  vim.wo.number = false
  vim.wo.relativenumber = false
  vim.wo.signcolumn = "no"
  vim.wo.cursorline = false
  vim.wo.colorcolumn = ""
  vim.wo.winbar = ""
  vim.wo.list = false
  vim.wo.wrap = false
  vim.wo.statuscolumn = ""
  paint()
  local opts = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set("n", "j", function() move(1) end, opts)
  vim.keymap.set("n", "k", function() move(-1) end, opts)
  vim.keymap.set("n", "<Down>", function() move(1) end, opts)
  vim.keymap.set("n", "<Up>", function() move(-1) end, opts)
  vim.keymap.set("n", "<CR>", activate, opts)
  vim.keymap.set("n", "q", function() vim.cmd("quit") end, opts)
  for _, item in ipairs(items) do
    if item.key and item.key ~= "j" and item.key ~= "k" then
      vim.keymap.set("n", item.key, item.run, opts)
    end
  end
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      if bufnr == buf then
        bufnr = nil
        row_of = {}
      end
    end,
  })
  vim.api.nvim_create_autocmd("VimResized", {
    buffer = buf,
    callback = function()
      if bufnr == buf then
        paint()
      end
    end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = buf,
    callback = follow_cursor,
  })
end

function M.setup()
  local function redraw()
    if bufnr and vim.api.nvim_buf_is_valid(bufnr) and util.has_ui() then
      paint()
    end
  end
  require("charm.state").on("crush", redraw)
  require("charm.state").on("git", redraw)
  vim.api.nvim_create_autocmd("StdinReadPre", {
    group = vim.api.nvim_create_augroup("charm_stdin", { clear = true }),
    callback = function()
      vim.g.charm_stdin = true
    end,
  })
  vim.api.nvim_create_autocmd("VimEnter", {
    group = vim.api.nvim_create_augroup("charm_dash", { clear = true }),
    callback = function()
      if vim.g.charm_stdin then
        return
      end
      local argc = vim.fn.argc()
      if argc == 1 and vim.fn.isdirectory(vim.fn.argv(0)) == 1 then
        vim.cmd.cd(vim.fn.argv(0))
        vim.cmd("enew")
        require("charm.explorer").open()
        vim.cmd("wincmd p")
        M.open()
        return
      end
      if argc == 0 then
        local ok, err = pcall(M.open)
        if not ok then
          vim.schedule(function()
            vim.notify("welcome: " .. tostring(err), vim.log.levels.ERROR)
          end)
        end
      end
    end,
  })
end

return M
