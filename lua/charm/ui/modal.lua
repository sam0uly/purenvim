local float = require("charm.ui.float")
local util = require("charm.core.util")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_modal")

function M.section_rule(title, width, right_text)
  width = math.max(12, width or 48)
  title = title and tostring(title) or ""
  right_text = right_text and tostring(right_text) or ""

  local chunks = {}
  local used = 0

  if title ~= "" then
    chunks[#chunks + 1] = { title, "CharmSection" }
    chunks[#chunks + 1] = { " ", "CharmSep" }
    used = used + util.display_width(title) + 1
  end

  local right_w = 0
  if right_text ~= "" then
    right_w = util.display_width(right_text) + 1
  end

  local rule_w = math.max(2, width - used - right_w)
  chunks[#chunks + 1] = { string.rep("─", rule_w), "CharmSep" }

  if right_text ~= "" then
    chunks[#chunks + 1] = { " ", "CharmSep" }
    chunks[#chunks + 1] = { right_text, "CharmFaint" }
  end

  return chunks
end

function M.open(opts)
  opts = opts or {}
  local open_opts = vim.tbl_extend("force", {}, opts)
  if open_opts.scrim == nil then
    open_opts.scrim = true
  end
  open_opts.zindex = open_opts.zindex or 60
  open_opts.border = open_opts.border or "rounded"
  if open_opts.readonly then
    open_opts.modifiable = false
  end

  local buf, win = float.open(open_opts)
  if not buf or not win then
    return nil, nil, function() end
  end
  local closed = false

  local function close()
    if closed then
      return
    end
    closed = true
    float.close(win)
    if opts.on_close then
      local cb = opts.on_close
      opts.on_close = nil
      vim.schedule(cb)
    end
  end

  if opts.readonly then
    vim.bo[buf].modifiable = false
  end
  if opts.close_keys ~= false then
    vim.keymap.set("n", "q", close, { buffer = buf, nowait = true, silent = true })
    vim.keymap.set("n", "<Esc>", close, { buffer = buf, nowait = true, silent = true })
  end
  for _, lhs in ipairs({ "<C-h>", "<C-j>", "<C-k>", "<C-l>" }) do
    vim.keymap.set({ "n", "i" }, lhs, "<Nop>", { buffer = buf, nowait = true, silent = true })
  end

  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      if not closed then
        closed = true
        if opts.on_close then
          local cb = opts.on_close
          opts.on_close = nil
          vim.schedule(cb)
        end
      end
    end,
  })

  return buf, win, close
end

function M.confirm(opts, on_choice)
  if type(opts) == "string" then
    opts = { message = opts }
  end
  opts = opts or {}
  on_choice = on_choice or function() end

  local custom_buttons = opts.buttons
  local buttons
  if custom_buttons and #custom_buttons > 0 then
    buttons = custom_buttons
  else
    buttons = {
      { label = opts.yes or "Yes", value = true, key = "y", danger = opts.danger == true },
      { label = opts.no or "No", value = false, key = "n" },
    }
  end

  local selected = 1
  if opts.default == false or opts.default == "no" then
    selected = math.min(2, #buttons)
  elseif type(opts.default) == "number" and opts.default >= 1 and opts.default <= #buttons then
    selected = opts.default
  end

  if not util.has_ui() then
    on_choice(buttons[selected].value)
    return nil
  end

  local msg_lines
  if type(opts.message) == "table" then
    msg_lines = opts.message
  elseif type(opts.message) == "string" and opts.message ~= "" then
    msg_lines = vim.split(opts.message, "\n", { plain = true })
  else
    msg_lines = { "Are you sure?" }
  end

  local max_w = util.display_width(opts.title or "confirm") + 16
  for _, line in ipairs(msg_lines) do
    max_w = math.max(max_w, util.display_width(line) + 4)
  end

  local btn_w = 4
  for _, b in ipairs(buttons) do
    btn_w = btn_w + util.display_width(b.label) + 6
  end
  max_w = math.max(max_w, btn_w)

  local width = opts.width or math.max(38, math.min(72, vim.o.columns - 6, max_w))
  local lines = {}
  for _, line in ipairs(msg_lines) do
    lines[#lines + 1] = " " .. line
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = ""

  local btn_row = #lines - 1
  local answered = false
  local buf, win, close

  local function finish(val)
    if answered then
      return
    end
    answered = true
    close()
    vim.schedule(function()
      on_choice(val)
    end)
  end

  local hints = opts.hints
  if not hints then
    if custom_buttons then
      hints = {
        { "h/l", "switch" },
        { "enter", "choose" },
        { "esc", "cancel" },
      }
    else
      hints = {
        { "y/n", "choose" },
        { "h/l", "switch" },
        { "enter", "confirm" },
        { "esc", "cancel" },
      }
    end
  end

  buf, win, close = M.open({
    title = opts.title or "confirm",
    lines = lines,
    width = width,
    height = #lines,
    readonly = false,
    modifiable = false,
    filetype = "charm_modal",
    hints = hints,
    on_close = function()
      if not answered then
        answered = true
        on_choice(custom_buttons and nil or false)
      end
    end,
  })
  if not buf then
    return nil
  end

  local button_spans = {}

  local function render_buttons()
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    button_spans = {}
    local chunks = { { " ", "CharmFloat" } }
    local col = 2
    for i, b in ipairs(buttons) do
      if i > 1 then
        chunks[#chunks + 1] = { "  ", "CharmFloat" }
        col = col + 2
      end
      local is_sel = i == selected
      local hl = "CharmPill"
      if is_sel then
        hl = b.danger and "CharmOops" or "CharmSelect"
      end
      local text = " " .. b.label .. " "
      local w = util.display_width(text)
      button_spans[#button_spans + 1] = {
        start_col = col,
        end_col = col + w - 1,
        index = i,
      }
      col = col + w
      chunks[#chunks + 1] = { text, hl }
    end
    float.render_line_chunks(buf, ns, btn_row, chunks, { priority = 100 })
  end

  local function button_at(pos)
    if pos.winid ~= win or pos.winrow ~= btn_row + 1 then
      return nil
    end
    local col = pos.wincol or 0
    for _, span in ipairs(button_spans) do
      if col >= span.start_col and col <= span.end_col then
        return span.index
      end
    end
    return nil
  end

  local function step(delta)
    selected = ((selected - 1 + delta) % #buttons) + 1
    render_buttons()
  end

  local function map(lhs, rhs)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true })
  end

  map("<Left>", function() step(-1) end)
  map("h", function() step(-1) end)
  map("<S-Tab>", function() step(-1) end)
  map("<Right>", function() step(1) end)
  map("l", function() step(1) end)
  map("<Tab>", function() step(1) end)
  map("<CR>", function() finish(buttons[selected].value) end)
  map("<Space>", function() finish(buttons[selected].value) end)
  map("<Esc>", function() finish(custom_buttons and nil or false) end)
  map("q", function() finish(custom_buttons and nil or false) end)
  map("<C-c>", function() finish(custom_buttons and nil or false) end)

  map("<MouseMove>", function()
    local pos = vim.fn.getmousepos()
    local idx = button_at(pos)
    if idx and idx ~= selected then
      selected = idx
      render_buttons()
    end
  end)

  map("<LeftMouse>", function()
    local pos = vim.fn.getmousepos()
    if pos.winid ~= win then
      finish(custom_buttons and nil or false)
      return
    end
    local idx = button_at(pos)
    if idx then
      selected = idx
      render_buttons()
      finish(buttons[selected].value)
    end
  end)

  for _, b in ipairs(buttons) do
    if b.key and b.key ~= "" then
      map(b.key:lower(), function() finish(b.value) end)
      map(b.key:upper(), function() finish(b.value) end)
    end
  end

  render_buttons()
  return { buf = buf, win = win, close = close }
end

function M.viewer(opts)
  opts = opts or {}
  if not util.has_ui() then
    return nil, nil, function() end
  end

  local lines = opts.lines or { "" }
  if type(lines) == "string" then
    lines = vim.split(lines, "\n", { plain = true })
  end
  if #lines == 0 then
    lines = { "" }
  end

  local width = opts.width or math.min(72, vim.o.columns - 6)
  local max_h = math.min(22, vim.o.lines - 6)
  local target_h = opts.height or math.max(8, math.min(max_h, #lines + 4))
  local body_h = math.max(4, target_h - 4)
  local ft = opts.ft or opts.filetype

  local buf, win, close = M.open({
    title = opts.title or "view",
    lines = lines,
    width = width,
    height = body_h,
    readonly = true,
    wrap = opts.wrap == true,
    cursorline = true,
    filetype = ft or "charm_viewer",
    hints = opts.hints or {
      { "j/k", "scroll" },
      { "y", "yank" },
      { "q", "close" },
    },
    on_close = opts.on_close,
  })
  if not buf then
    return nil, nil, function() end
  end

  if ft and ft ~= "" then
    vim.bo[buf].filetype = ft
    local ok = pcall(vim.treesitter.start, buf)
    if not ok then
      pcall(function()
        vim.bo[buf].syntax = ft
      end)
    end
  end

  if opts.highlight_line and opts.highlight_line >= 1 and opts.highlight_line <= #lines then
    local lnum = opts.highlight_line
    vim.api.nvim_buf_set_extmark(buf, ns, lnum - 1, 0, {
      line_hl_group = "CursorLine",
      hl_eol = true,
      priority = 50,
    })
    pcall(vim.api.nvim_win_set_cursor, win, { lnum, 0 })
    pcall(vim.api.nvim_win_call, win, function()
      vim.cmd("normal! zz")
    end)
  end

  local function scroll_viewer(delta)
    if not vim.api.nvim_win_is_valid(win) or not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    local total = vim.api.nvim_buf_line_count(buf)
    if total == 0 then
      return
    end
    local cur = vim.api.nvim_win_get_cursor(win)[1]
    local target = math.max(1, math.min(total, cur + delta))
    pcall(vim.api.nvim_win_set_cursor, win, { target, 0 })
  end

  local function page_step()
    if vim.api.nvim_win_is_valid(win) then
      return math.max(1, vim.api.nvim_win_get_height(win) - 1)
    end
    return 10
  end

  local function vmap(lhs, rhs)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true })
  end

  vmap("<PageDown>", function() scroll_viewer(page_step()) end)
  vmap("<C-f>", function() scroll_viewer(page_step()) end)
  vmap("<PageUp>", function() scroll_viewer(-page_step()) end)
  vmap("<C-b>", function() scroll_viewer(-page_step()) end)
  vmap("<ScrollWheelDown>", function() scroll_viewer(3) end)
  vmap("<ScrollWheelUp>", function() scroll_viewer(-3) end)

  vmap("y", function()
    local text = table.concat(lines, "\n")
    pcall(vim.fn.setreg, '"', text)
    pcall(vim.fn.setreg, "+", text)
    pcall(function()
      require("charm.ui.notify").push("yanked", "okay")
    end)
  end)

  return buf, win, close
end

return M
