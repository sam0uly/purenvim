local util = require("charm.core.util")

local M = {}

local KINDS = {
  okay = {
    word = "OKAY!",
    pill = " OKAY! ",
    pill_hl = "CharmNoticeOkayPill",
    body_hl = "CharmNoticeOkayBody",
  },
  info = {
    word = "FYI!",
    pill = " FYI! ",
    pill_hl = "CharmNoticeInfoPill",
    body_hl = "CharmNoticeInfoBody",
  },
  warn = {
    word = "HMM!",
    pill = " HMM! ",
    pill_hl = "CharmNoticeWarnPill",
    body_hl = "CharmNoticeWarnBody",
  },
  fail = {
    word = "OOPS!",
    pill = " OOPS! ",
    pill_hl = "CharmNoticeFailPill",
    body_hl = "CharmNoticeFailBody",
  },
}

local LIFETIME_DEFAULT = 2800
local LIFETIME_FAIL = 4200

local FAIL_WORDS = { "error", "failed", "fail", "fatal", "panic", "exception", "cannot", "couldn't", "invalid", "denied" }
local WARN_WORDS = { "warn", "warning", "deprecated", "timeout", "timed out" }
local OKAY_WORDS = { "wrote", "written", "saved", "copied", "yanked", "staged", "unstaged", "committed", "pushed", "pulled", "merged", "created", "deleted", "formatted", "done", "succeeded", "success" }

local history = {}
local active = nil
local timer = nil
local seq = 0
local original = vim.notify

local function now_ms()
  return vim.uv.hrtime() / 1e6
end

local function stop_timer()
  if timer then
    pcall(timer.stop, timer)
    if not timer:is_closing() then
      pcall(timer.close, timer)
    end
    timer = nil
  end
end

local function redraw()
  if not util.has_ui() then
    return
  end
  if vim.in_fast_event() then
    vim.schedule(function()
      pcall(vim.cmd.redrawstatus)
    end)
  else
    pcall(vim.cmd.redrawstatus)
  end
end

local function has_keyword(text, words)
  for _, w in ipairs(words) do
    if text:find("%f[%a]" .. w .. "%f[%A]") then
      return true
    end
  end
  return false
end

local function kind_of(msg, level, opts)
  opts = opts or {}
  if type(level) == "string" and KINDS[level] then
    return level
  end
  if opts.kind and KINDS[opts.kind] then
    return opts.kind
  end
  if type(level) == "number" then
    if level >= vim.log.levels.ERROR then
      return "fail"
    end
    if level >= vim.log.levels.WARN then
      return "warn"
    end
  end
  local lower = tostring(msg or ""):lower()
  if has_keyword(lower, FAIL_WORDS) then
    return "fail"
  end
  if has_keyword(lower, WARN_WORDS) then
    return "warn"
  end
  if has_keyword(lower, OKAY_WORDS) then
    return "okay"
  end
  return "info"
end

local function sanitize_text(raw)
  local s = tostring(raw or "")
  -- Strip ANSI CSI and OSC escape sequences
  s = s:gsub("\27%[[0-9;]*[a-zA-Z]", "")
  s = s:gsub("\27%][^\7\27]*[\7\27]", "")
  -- Collapse newlines, carriage returns, tabs, and repeated whitespace
  s = s:gsub("[\r\n\t]+", " ")
  s = s:gsub("%s+", " ")
  return vim.trim(s)
end

local function schedule_dismiss(my_seq, lifetime)
  stop_timer()
  if not util.has_ui() or not active then
    return
  end
  local t = vim.uv.new_timer()
  if not t then
    return
  end
  timer = t
  local wait = math.max(100, math.floor(lifetime))
  pcall(t.start, t, wait, 0, vim.schedule_wrap(function()
    if my_seq ~= seq then
      return
    end
    active = nil
    stop_timer()
    redraw()
  end))
end

function M.render_segment(width)
  width = math.floor(width or 0)
  if not active or width <= 0 then
    return { stl = "", active = false }
  end

  local elapsed = now_ms() - active.started_ms
  if elapsed >= active.lifetime then
    active = nil
    stop_timer()
    return { stl = "", active = false }
  end

  local spec = KINDS[active.kind] or KINDS.info
  local pill = spec.pill
  local pill_w = util.display_width(pill)

  if width <= pill_w then
    local clipped = util.pad(pill, width)
    return {
      stl = "%#" .. spec.pill_hl .. "#" .. util.stl(clipped),
      active = true,
    }
  end

  local body_budget = width - pill_w - 1
  if body_budget <= 0 then
    return {
      stl = "%#" .. spec.pill_hl .. "#" .. util.stl(pill) .. "%#" .. spec.body_hl .. "# ",
      active = true,
    }
  end

  local shown = util.truncate(active.text, body_budget)
  local padded = util.pad(shown, body_budget)
  return {
    stl = "%#" .. spec.pill_hl .. "#" .. util.stl(pill)
      .. "%#" .. spec.body_hl .. "# " .. util.stl(padded),
    active = true,
  }
end

function M.history()
  return history
end

function M.view_history()
  local items = {}
  for i = #history, 1, -1 do
    local h = history[i]
    local spec = KINDS[h.kind] or KINDS.info
    local first = (h.msg:match("^[^\n]+") or h.msg)
    items[#items + 1] = {
      text = spec.word .. "  " .. first,
      sub = util.relative_time(h.time),
      entry = h,
    }
  end
  if #items == 0 then
    M.info("no notifications yet")
    return
  end
  require("charm.ui.picker").open({
    title = "notifications",
    items = items,
    preview = function(item)
      local h = item.entry
      local spec = KINDS[h.kind] or KINDS.info
      local lines = {
        "[" .. spec.word .. "]  " .. os.date("%H:%M:%S", h.time),
        string.rep("─", 40),
        "",
      }
      for _, line in ipairs(vim.split(h.msg, "\n", { plain = true })) do
        lines[#lines + 1] = line
      end
      return lines, "text"
    end,
    on_select = function(item)
      local h = item.entry
      local spec = KINDS[h.kind] or KINDS.info
      local lines = {
        "[" .. spec.word .. "]  " .. os.date("%Y-%m-%d %H:%M:%S", h.time),
        string.rep("─", 56),
        "",
      }
      for _, line in ipairs(vim.split(h.msg, "\n", { plain = true })) do
        lines[#lines + 1] = line
      end
      vim.fn.setreg("+", h.msg)
      require("charm.ui.modal").viewer({
        title = "Notification · " .. spec.word,
        lines = lines,
        filetype = "text",
      })
    end,
  })
end

function M.push(msg, level, opts)
  local raw = tostring(msg or "")
  local one_line = sanitize_text(raw)
  if one_line == "" then
    return
  end
  local kind = kind_of(one_line, level, opts)
  history[#history + 1] = { msg = raw, kind = kind, time = os.time() }
  if #history > 120 then
    table.remove(history, 1)
  end

  local lifetime = (opts and opts.timeout) or (kind == "fail" and LIFETIME_FAIL or LIFETIME_DEFAULT)
  if lifetime < 100 then
    lifetime = 100
  end

  seq = seq + 1
  active = {
    kind = kind,
    text = one_line,
    started_ms = now_ms(),
    lifetime = lifetime,
  }
  redraw()
  schedule_dismiss(seq, lifetime)
end

function M.ok(msg, opts)
  M.push(msg, "okay", opts)
end

function M.info(msg, opts)
  M.push(msg, "info", opts)
end

function M.warn(msg, opts)
  M.push(msg, "warn", opts)
end

function M.error(msg, opts)
  M.push(msg, "fail", opts)
end

function M.setup()
  vim.notify = function(msg, level, opts)
    M.push(msg, level, opts)
  end
  local group = vim.api.nvim_create_augroup("charm_notify", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      active = nil
      stop_timer()
    end,
  })
end

function M.restore()
  active = nil
  stop_timer()
  vim.notify = original
end

return M
