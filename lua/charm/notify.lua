local util = require("charm.util")

local M = {}

local KINDS = {
  okay = { word = "OKAY!", title = "CharmOkay", text = "CharmOkayText" },
  info = { word = "HEY!", title = "CharmHey", text = "CharmHeyText" },
  warn = { word = "HMM!", title = "CharmHmm", text = "CharmHmmText" },
  fail = { word = "OOPS!", title = "CharmOops", text = "CharmOopsText" },
}

local history = {}
local floats = {}
local original = vim.notify

local function kind_of(level, opts)
  opts = opts or {}
  if type(level) == "string" and KINDS[level] then
    return level
  end
  if opts.kind and KINDS[opts.kind] then
    return opts.kind
  end
  if type(level) ~= "number" then
    level = vim.log.levels.INFO
  end
  if level >= vim.log.levels.ERROR then
    return "fail"
  end
  if level >= vim.log.levels.WARN then
    return "warn"
  end
  return "info"
end

local function relayout()
  local row = vim.o.lines - 3
  for i = #floats, 1, -1 do
    local item = floats[i]
    if not item.win or not vim.api.nvim_win_is_valid(item.win) then
      table.remove(floats, i)
    end
  end
  for i = #floats, 1, -1 do
    local item = floats[i]
    local h = vim.api.nvim_win_get_height(item.win) + 2
    row = row - h
    if row < 1 then
      row = 1
    end
    pcall(vim.api.nvim_win_set_config, item.win, {
      relative = "editor",
      row = row,
      col = math.max(1, vim.o.columns - item.width - 2),
      width = item.width,
      height = vim.api.nvim_win_get_height(item.win),
    })
  end
end

local function dismiss(item)
  if item.timer then
    pcall(vim.fn.timer_stop, item.timer)
  end
  if item.win and vim.api.nvim_win_is_valid(item.win) then
    pcall(vim.api.nvim_win_close, item.win, true)
  end
  for i, other in ipairs(floats) do
    if other == item then
      table.remove(floats, i)
      break
    end
  end
  relayout()
end

function M.history()
  return history
end

function M.push(msg, level, opts)
  msg = tostring(msg or ""):gsub("\n", " ")
  if msg == "" then
    return
  end
  local kind = kind_of(level, opts)
  local spec = KINDS[kind]
  history[#history + 1] = { msg = msg, kind = kind, time = os.time() }
  if #history > 80 then
    table.remove(history, 1)
  end
  pcall(function()
    require("charm.chrome").set_notice(spec.word .. "  " .. util.truncate(msg, 48), spec.text, 2200)
  end)
  if not util.has_ui() then
    return
  end
  local width = math.min(48, math.max(22, util.display_width(msg) + 4))
  local body = util.truncate(msg, width - 2)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { " " .. body })
  local col = math.max(1, vim.o.columns - width - 2)
  local row = math.max(1, vim.o.lines - 5)
  local ok, win = pcall(vim.api.nvim_open_win, buf, false, {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = 1,
    style = "minimal",
    border = "rounded",
    focusable = false,
    zindex = 80,
    title = { { " " .. spec.word .. " ", spec.title } },
    title_pos = "left",
    noautocmd = true,
  })
  if not ok then
    return
  end
  vim.wo[win].winhighlight = "Normal:CharmFloat,FloatBorder:FloatBorder,FloatTitle:" .. spec.title
  local item = { win = win, width = width }
  item.timer = vim.fn.timer_start(3200, function()
    dismiss(item)
  end)
  floats[#floats + 1] = item
  if #floats > 4 then
    dismiss(floats[1])
  else
    relayout()
  end
end

function M.setup()
  vim.notify = function(msg, level, opts)
    M.push(msg, level, opts)
  end
end

function M.restore()
  vim.notify = original
end

return M
