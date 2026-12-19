local float = require("charm.ui.float")
local kitty = require("charm.theme.kitty")
local util = require("charm.core.util")

local M = {}

local function api()
  local ok, mod = pcall(require, "charm.tools.gh_api")
  if ok and type(mod) == "table" then
    return mod
  end
  return nil
end

local function notify(msg, level)
  require("charm.ui.notify").push(msg, level or "info")
end

local function icon_for(path)
  local ok, icons = pcall(require, "charm.theme.icons")
  if not ok or not icons then
    return nil
  end
  local fn = icons.for_path or icons.for_name
  if not fn then
    return nil
  end
  return fn(path)
end

-- Highlights for PR diff & GitHub UI
local function ensure_highlights()
  local ok_p, pal = pcall(require, "charm.theme.palette")
  local s = ok_p and pal.current() or nil
  local add_bg = (s and s.add_bg) or "#182E26"
  local add_fg = (s and s.add_fg) or "#6EE7B7"
  local del_bg = (s and s.del_bg) or "#331C24"
  local del_fg = (s and s.del_fg) or "#F87171"
  local bg_alt = (s and s.bg_alt) or "#24222E"
  local fg_muted = (s and s.fg_muted) or "#8A879C"
  local primary = (s and s.primary) or "#6B50FF"
  local bg = (s and s.bg) or "#191820"

  vim.api.nvim_set_hl(0, "CharmDiffAdd", { fg = add_fg, bg = add_bg })
  vim.api.nvim_set_hl(0, "CharmDiffDel", { fg = del_fg, bg = del_bg })
  vim.api.nvim_set_hl(0, "CharmDiffHunk", { fg = "#7DD3FC", bg = bg_alt, bold = true })
  vim.api.nvim_set_hl(0, "CharmDiffFile", { fg = "#FFFAF1", bg = bg_alt, bold = true })
  vim.api.nvim_set_hl(0, "CharmDiffGutter", { fg = fg_muted })
  vim.api.nvim_set_hl(0, "CharmGHActiveBorder", { fg = "#6B50FF", bg = bg })
  vim.api.nvim_set_hl(0, "CharmGHInactiveBorder", { fg = (s and s.border) or "#38354A", bg = bg })
  vim.api.nvim_set_hl(0, "CharmGHThread", { fg = (s and s.fg) or "#ECEBF0", bg = bg_alt })
  vim.api.nvim_set_hl(0, "CharmGHPendingPill", { fg = "#121117", bg = "#F59E0B", bold = true })
  vim.api.nvim_set_hl(0, "CharmGHResolvedPill", { fg = "#121117", bg = "#10B981", bold = true })
  vim.api.nvim_set_hl(0, "CharmGHMergedPill", { fg = "#FFFAF1", bg = primary, bold = true })
  vim.api.nvim_set_hl(0, "CharmGHHoverBtn", { fg = "#ECEBF0", bg = "#2B283A", bold = true })
  vim.api.nvim_set_hl(0, "CharmGHHoverBtnHot", { fg = "#FFFAF1", bg = "#6B50FF", bold = true })
  vim.api.nvim_set_hl(0, "CharmGHHoverBorder", { fg = "#6B50FF", bg = bg })
end

local TABS = {
  { id = "overview", key = "1", label = "Overview" },
  { id = "prs", key = "2", label = "PRs" },
  { id = "ci", key = "3", label = "CI" },
  { id = "issues", key = "4", label = "Issues" },
  { id = "discussions", key = "5", label = "Discuss" },
}

local PR_SUBTABS = {
  { id = "conversation", key = "a", label = "Conversation" },
  { id = "diff", key = "d", label = "Diff" },
  { id = "checks", key = "s", label = "Checks" },
  { id = "pending", key = "p", label = "Pending" },
}

local CI_SUBTABS = {
  { id = "jobs", key = "J", label = "Jobs & Steps" },
  { id = "logs", key = "L", label = "Job Logs" },
  { id = "failed", key = "F", label = "Failed Logs" },
}

local FILTER_CYCLES = {
  prs = { "open", "closed", "merged", "all" },
  issues = { "open", "closed", "all" },
  ci = { "all", "in_progress", "completed", "failure" },
  discussions = { "all" },
  overview = { "all" },
}

local left_ns = vim.api.nvim_create_namespace("charm_github_left")
local right_ns = vim.api.nvim_create_namespace("charm_github_right")
local hover_ns = vim.api.nvim_create_namespace("charm_github_hover")
local diff_crayon_ns = vim.api.nvim_create_namespace("charm_github_diff_crayon")
local resize_group = vim.api.nvim_create_augroup("charm_github_resize", { clear = true })

local SPINNER = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

local ui = {
  left_buf = nil,
  left_win = nil,
  right_buf = nil,
  right_win = nil,
  prev_win = nil,
  active_pane = "left",
  tab = "overview",
  filters = {
    prs = "open",
    issues = "open",
    ci = "all",
    discussions = "all",
    overview = "all",
  },
  repo = nil,
  readme = nil,
  items = {},
  idx = 1,
  scroll = 1,
  loading = false,
  detail_loading = false,
  detail_seq = 0,
  spinner_idx = 1,
  spinner_timer = nil,
  repaint_timer = nil,
  hover_timer = nil,
  hover_tab = nil,
  hover_subtab = nil,
  tab_hits = {},
  subtab_hits = {},

  -- Right pane state
  pr_subtab = "conversation",
  ci_subtab = "jobs",
  detail_title = "GitHub",
  detail_badge = "",
  detail_data = nil, -- current PR / Run / Issue / Discussion full object
  pr_files = nil,
  pr_threads = nil,
  pr_checks = nil,
  pr_diff_raw = nil,
  ci_jobs = nil,
  ci_selected_job = nil,
  ci_logs_lines = nil,
  ci_failed_lines = nil,
  discussion_categories = {},

  -- Pending review comments per PR number: { [pr_num] = { { path, line, side, start_line, start_side, body } } }
  pending_reviews = {},

  -- Rendered right pane model (1-based line list)
  right_rows = {}, -- each: { text = string, chunks = table|nil, hl = string|nil, meta = table|nil }
  right_scroll = 1,
  right_cursor = 1, -- index into right_rows (1-based)
  right_wrap = true,
  right_hscroll = 0,
  closing = false,
}

local function is_open()
  return ui.left_win ~= nil
    and vim.api.nvim_win_is_valid(ui.left_win)
    and ui.left_buf ~= nil
    and vim.api.nvim_buf_is_valid(ui.left_buf)
    and ui.right_win ~= nil
    and vim.api.nvim_win_is_valid(ui.right_win)
    and ui.right_buf ~= nil
    and vim.api.nvim_buf_is_valid(ui.right_buf)
end

local function blank_lines(n)
  local out = {}
  for i = 1, n do
    out[i] = ""
  end
  return out
end

local function stop_timer(key)
  local t = ui[key]
  if t then
    pcall(t.stop, t)
    if not t:is_closing() then
      pcall(t.close, t)
    end
    ui[key] = nil
  end
end

local function current_item()
  return ui.items[ui.idx]
end

local function pending_for(pr_num)
  if not pr_num then
    return {}
  end
  ui.pending_reviews[pr_num] = ui.pending_reviews[pr_num] or {}
  return ui.pending_reviews[pr_num]
end

local function total_pending_count()
  local n = 0
  for _, list in pairs(ui.pending_reviews) do
    n = n + #list
  end
  return n
end

local function rel_time(iso)
  if not iso or iso == "" then
    return ""
  end
  if type(iso) == "number" then
    return util.relative_time(iso)
  end
  local y, mo, d, h, mi, sec = tostring(iso):match("(%d+)-(%d+)-(%d+)[T ](%d+):(%d+):(%d+)")
  if not y then
    return tostring(iso):sub(1, 10)
  end
  local now_local = os.time()
  local utc_tbl = os.date("!*t", now_local)
  local tz_offset = os.difftime(now_local, os.time(utc_tbl))
  local ts = os.time({
    year = tonumber(y),
    month = tonumber(mo),
    day = tonumber(d),
    hour = tonumber(h),
    min = tonumber(mi),
    sec = tonumber(sec),
  }) + tz_offset
  local s = util.relative_time(ts)
  return (s:gsub(" ago$", "")
    :gsub(" seconds?", "s")
    :gsub(" minutes?", "m")
    :gsub(" hours?", "h")
    :gsub(" days?", "d")
    :gsub(" weeks?", "w")
    :gsub(" months?", "mo")
    :gsub(" years?", "y"))
end

local function author_login(obj)
  if not obj then
    return "ghost"
  end
  if type(obj) == "string" then
    return obj
  end
  if type(obj.author) == "table" then
    return obj.author.login or obj.author.name or "ghost"
  elseif type(obj.author) == "string" then
    return obj.author
  end
  if type(obj.user) == "table" then
    return obj.user.login or "ghost"
  end
  return obj.login or "ghost"
end

local function open_url(url)
  if not url or url == "" then
    notify("no URL available", "warn")
    return
  end
  local ok_b, browser = pcall(require, "charm.tools.browser")
  if ok_b and type(browser.open) == "function" then
    local opener = vim.fn.executable("xdg-open") == 1 and "xdg-open"
      or (vim.fn.executable("open") == 1 and "open" or nil)
    if opener then
      vim.fn.jobstart({ opener, url }, { detach = true })
      notify("opened in browser: " .. util.truncate(url, 48), "info")
    else
      browser.open(url)
    end
    return
  end
  local opener = vim.fn.executable("xdg-open") == 1 and "xdg-open"
    or (vim.fn.executable("open") == 1 and "open" or nil)
  if opener then
    vim.fn.jobstart({ opener, url }, { detach = true })
    notify("opened: " .. util.truncate(url, 48), "info")
  else
    notify("URL: " .. url, "info")
  end
end

-- Normalize gh_api callback: supports both cb(data, err) and cb(err, data)
local function unwrap_result(a, b)
  if type(a) == "string" and b == nil then
    return nil, a
  end
  if type(b) == "string" and b ~= "" and a == nil then
    return nil, b
  end
  if a == nil and b ~= nil and type(b) ~= "string" then
    return b, nil
  end
  return a, b
end

-- Status icon helpers
local function ci_icon(status, conclusion)
  local st = tostring(status or ""):lower()
  local conc = tostring(conclusion or ""):lower()
  if conc == "success" or st == "success" then
    return "✓", "CharmSuccess"
  elseif conc == "failure" or conc == "timed_out" or conc == "action_required" or st == "failure" or st == "error" then
    return "✗", "CharmError"
  elseif st == "in_progress" or st == "queued" or st == "pending" or st == "waiting" or st == "requested" then
    return "●", "CharmWarn"
  elseif conc == "cancelled" or conc == "skipped" or conc == "neutral" then
    return "○", "CharmFaint"
  end
  return "○", "CharmMuted"
end

local function pr_ci_state(pr)
  if not pr then
    return "○", "CharmMuted"
  end
  local rollup = pr.statusCheckRollup or pr.checks or pr.ci_status
  if type(rollup) == "string" then
    return ci_icon(rollup, rollup)
  end
  if type(rollup) == "table" then
    local state = rollup.state
    if state then
      return ci_icon(state, state)
    end
    local contexts = rollup.contexts and rollup.contexts.nodes or rollup
    if type(contexts) == "table" and #contexts > 0 then
      local has_fail, has_pend, has_ok = false, false, false
      for _, c in ipairs(contexts) do
        local st = tostring(c.status or c.state or ""):lower()
        local conc = tostring(c.conclusion or c.state or ""):lower()
        if conc == "failure" or conc == "error" or conc == "timed_out" then
          has_fail = true
        elseif st == "in_progress" or st == "queued" or st == "pending" or conc == "" then
          has_pend = true
        elseif conc == "success" or st == "success" then
          has_ok = true
        end
      end
      if has_fail then
        return "✗", "CharmError"
      elseif has_pend then
        return "●", "CharmWarn"
      elseif has_ok then
        return "✓", "CharmSuccess"
      end
    end
  end
  return "○", "CharmFaint"
end

-- Compute 92% x 88% dual-pane geometry
local function compute_layout()
  local total_outer_w = math.max(76, math.min(vim.o.columns - 4, math.floor(vim.o.columns * 0.92)))
  local total_outer_h = math.max(20, math.min(vim.o.lines - 4, math.floor(vim.o.lines * 0.88)))
  local gap = 1
  local left_w = math.max(32, math.floor((total_outer_w - gap - 4) * 0.36))
  local right_w = math.max(38, total_outer_w - left_w - gap - 4)
  local height = total_outer_h - 2
  local top_row = math.max(0, math.floor((vim.o.lines - total_outer_h) / 2))
  local left_col = math.max(0, math.floor((vim.o.columns - total_outer_w) / 2))
  local right_col = left_col + left_w + 2 + gap
  return {
    top_row = top_row,
    left_col = left_col,
    left_w = left_w,
    right_col = right_col,
    right_w = right_w,
    height = height,
  }
end

local function update_pane_borders()
  if not is_open() then
    return
  end
  local active_hl = table.concat({
    "Normal:CharmFloat",
    "NormalFloat:CharmFloat",
    "FloatBorder:CharmGHActiveBorder",
    "CursorLine:CursorLine",
    "EndOfBuffer:CharmFloat",
  }, ",")
  local inactive_hl = table.concat({
    "Normal:CharmFloat",
    "NormalFloat:CharmFloat",
    "FloatBorder:CharmGHInactiveBorder",
    "CursorLine:CursorLine",
    "EndOfBuffer:CharmFloat",
  }, ",")
  vim.wo[ui.left_win].winhighlight = ui.active_pane == "left" and active_hl or inactive_hl
  vim.wo[ui.right_win].winhighlight = ui.active_pane == "right" and active_hl or inactive_hl
end

local function focus_pane(which)
  if not is_open() then
    return
  end
  ui.active_pane = which
  local target = which == "right" and ui.right_win or ui.left_win
  if target and vim.api.nvim_win_is_valid(target) then
    pcall(vim.api.nvim_set_current_win, target)
  end
  update_pane_borders()
end

-- Wrap text cleanly to max width
local function wrap_lines(text, max_w)
  local out = {}
  local raw = vim.split(tostring(text or ""):gsub("\r\n", "\n"), "\n", { plain = true })
  local w = math.max(20, max_w or 60)
  for _, line in ipairs(raw) do
    local clean = line:gsub("\t", "  ")
    if util.display_width(clean) <= w then
      out[#out + 1] = clean
    else
      local cur = ""
      for word in clean:gmatch("%S+") do
        if cur == "" then
          cur = word
        elseif util.display_width(cur .. " " .. word) <= w then
          cur = cur .. " " .. word
        else
          out[#out + 1] = cur
          cur = word
        end
      end
      if cur ~= "" then
        out[#out + 1] = cur
      end
    end
  end
  if #out == 0 then
    out[1] = ""
  end
  return out
end

-- Parse unified diff into structured files, hunks, and lines with old/new line numbers
local function parse_unified_diff(diff_text)
  local files = {}
  local cur_file = nil
  local old_ln, new_ln = 0, 0
  local lines = vim.split(tostring(diff_text or ""):gsub("\r\n", "\n"), "\n", { plain = true })

  for _, l in ipairs(lines) do
    local a_path, b_path = l:match("^diff %-%-git a/(.-) b/(.+)$")
    if b_path then
      cur_file = {
        path = b_path,
        old_path = a_path,
        additions = 0,
        deletions = 0,
        lines = {},
      }
      files[#files + 1] = cur_file
    elseif cur_file then
      if l:match("^@@") then
        local o_start, n_start = l:match("^@@ %-(%d+),?%d* %+(%d+),?%d* @@")
        old_ln = tonumber(o_start) or 1
        new_ln = tonumber(n_start) or 1
        cur_file.lines[#cur_file.lines + 1] = {
          kind = "hunk",
          text = l,
        }
      elseif l:match("^%-%-%-") or l:match("^%+%+%+") or l:match("^index ") or l:match("^new file") or l:match("^deleted file") or l:match("^similarity") or l:match("^rename") or l:match("^Binary") then
        -- header metadata, skip for cleaner GitHub diff view
      elseif l:sub(1, 1) == "+" then
        cur_file.additions = cur_file.additions + 1
        cur_file.lines[#cur_file.lines + 1] = {
          kind = "add",
          text = l:sub(2),
          old_line = nil,
          new_line = new_ln,
          line = new_ln,
          side = "RIGHT",
          path = cur_file.path,
        }
        new_ln = new_ln + 1
      elseif l:sub(1, 1) == "-" then
        cur_file.deletions = cur_file.deletions + 1
        cur_file.lines[#cur_file.lines + 1] = {
          kind = "del",
          text = l:sub(2),
          old_line = old_ln,
          new_line = nil,
          line = old_ln,
          side = "LEFT",
          path = cur_file.path,
        }
        old_ln = old_ln + 1
      elseif l:sub(1, 1) == " " then
        cur_file.lines[#cur_file.lines + 1] = {
          kind = "ctx",
          text = l:sub(2),
          old_line = old_ln,
          new_line = new_ln,
          line = new_ln,
          side = "RIGHT",
          path = cur_file.path,
        }
        old_ln = old_ln + 1
        new_ln = new_ln + 1
      end
    end
  end
  return files
end

-- Build files structure from PR files array (with .patch) if raw diff isn't present
local function parse_pr_files(pr_files)
  local files = {}
  for _, f in ipairs(pr_files or {}) do
    local path = f.filename or f.path or "unknown"
    local entry = {
      path = path,
      additions = f.additions or 0,
      deletions = f.deletions or 0,
      status = f.status or "",
      lines = {},
    }
    if f.patch and f.patch ~= "" then
      local old_ln, new_ln = 0, 0
      for _, l in ipairs(vim.split(tostring(f.patch):gsub("\r\n", "\n"), "\n", { plain = true })) do
        if l:match("^@@") then
          local o_start, n_start = l:match("^@@ %-(%d+),?%d* %+(%d+),?%d* @@")
          old_ln = tonumber(o_start) or 1
          new_ln = tonumber(n_start) or 1
          entry.lines[#entry.lines + 1] = { kind = "hunk", text = l }
        elseif l:sub(1, 1) == "+" then
          entry.lines[#entry.lines + 1] = {
            kind = "add",
            text = l:sub(2),
            old_line = nil,
            new_line = new_ln,
            line = new_ln,
            side = "RIGHT",
            path = path,
          }
          new_ln = new_ln + 1
        elseif l:sub(1, 1) == "-" then
          entry.lines[#entry.lines + 1] = {
            kind = "del",
            text = l:sub(2),
            old_line = old_ln,
            new_line = nil,
            line = old_ln,
            side = "LEFT",
            path = path,
          }
          old_ln = old_ln + 1
        elseif l:sub(1, 1) == " " then
          entry.lines[#entry.lines + 1] = {
            kind = "ctx",
            text = l:sub(2),
            old_line = old_ln,
            new_line = new_ln,
            line = new_ln,
            side = "RIGHT",
            path = path,
          }
          old_ln = old_ln + 1
          new_ln = new_ln + 1
        end
      end
    end
    files[#files + 1] = entry
  end
  return files
end

-- Forward declarations
local render_left, render_right, load_tab, load_detail, build_right_rows, render_hover_card, close_hover_card

local avatar_requested = {} -- [safe_login] = true

local function schedule_repaint()
  if ui.repaint_timer then
    return
  end
  local t = vim.uv.new_timer()
  if not t then
    vim.schedule(function()
      if is_open() then
        render_left()
        build_right_rows()
        render_right()
        if render_hover_card then
          render_hover_card()
        end
      end
    end)
    return
  end
  ui.repaint_timer = t
  t:start(40, 0, vim.schedule_wrap(function()
    if ui.repaint_timer == t then
      stop_timer("repaint_timer")
    end
    if is_open() then
      render_left()
      build_right_rows()
      render_right()
      if render_hover_card then
        render_hover_card()
      end
    end
  end))
end

local function avatar_chunk(login, selected)
  local fallback_hl = selected and "CharmSelect" or "CharmSecondary"
  local safe = type(login) == "string" and login:gsub("^@", ""):gsub("[^%w%-%._]", "") or ""
  if safe == "" or safe == "ghost" then
    return { "󰀄", fallback_hl }, 1
  end

  local gh = api()
  local key = "gh_avatar_" .. safe
  local path = gh and gh.user_avatar_path and gh.user_avatar_path(safe) or nil
  if path and vim.fn.filereadable(path) == 1 then
    local kic = kitty.get_png(key, path)
    if kic and kic.text then
      return { kic.text, selected and (kic.hl_sel or kic.hl) or kic.hl }, (kic.width or 2)
    end
  elseif gh and gh.user_avatar and not avatar_requested[safe] then
    avatar_requested[safe] = true
    gh.user_avatar(safe, function(err, ready_path)
      if not err and ready_path then
        schedule_repaint()
      end
    end)
  end

  return { "󰀄", fallback_hl }, 1
end

local function start_spinner()
  if ui.spinner_timer then
    return
  end
  local t = vim.uv.new_timer()
  if not t then
    return
  end
  ui.spinner_timer = t
  t:start(90, 90, vim.schedule_wrap(function()
    if not is_open() or (not ui.loading and not ui.detail_loading) then
      stop_timer("spinner_timer")
      return
    end
    ui.spinner_idx = (ui.spinner_idx % #SPINNER) + 1
    render_left()
  end))
end

local function left_hints()
  if ui.tab == "prs" then
    return {
      { "1-5", "tabs" },
      { "f", "filter" },
      { "n", "new" },
      { "C", "checkout" },
      { "M", "merge" },
      { "O", "web" },
      { "q", "close" },
    }
  elseif ui.tab == "ci" then
    return {
      { "1-5", "tabs" },
      { "f", "filter" },
      { "r/R", "rerun" },
      { "X", "cancel" },
      { "O", "web" },
      { "q", "close" },
    }
  elseif ui.tab == "issues" then
    return {
      { "1-5", "tabs" },
      { "f", "filter" },
      { "n", "new" },
      { "X", "close/open" },
      { "O", "web" },
      { "q", "close" },
    }
  elseif ui.tab == "discussions" then
    return {
      { "1-5", "tabs" },
      { "n", "new" },
      { "O", "web" },
      { "gR", "refresh" },
      { "q", "close" },
    }
  end
  return {
    { "1-5", "tabs" },
    { "enter", "open" },
    { "gR", "refresh" },
    { "O", "web" },
    { "q", "close" },
  }
end

local function right_hints()
  if ui.tab == "prs" then
    if ui.pr_subtab == "diff" then
      return {
        { "c/V+c", "comment" },
        { "t", "reply" },
        { "x", "resolve" },
        { "R", "submit" },
        { "[/]", "views" },
        { "tab", "pane" },
      }
    elseif ui.pr_subtab == "pending" then
      return {
        { "R", "submit" },
        { "D", "remove" },
        { "[/]", "views" },
        { "tab", "pane" },
      }
    end
    return {
      { "c", "comment" },
      { "R", "review" },
      { "M", "merge" },
      { "C", "checkout" },
      { "a/d/s/p", "views" },
      { "O", "web" },
    }
  elseif ui.tab == "ci" then
    return {
      { "enter", "logs" },
      { "J/L/F", "views" },
      { "w", "wrap" },
      { "h/l", "pan" },
      { "r/R", "rerun" },
      { "O", "web" },
    }
  elseif ui.tab == "issues" then
    return {
      { "c", "comment" },
      { "n", "new" },
      { "X", "close/open" },
      { "O", "web" },
      { "c-h", "list" },
    }
  elseif ui.tab == "discussions" then
    return {
      { "c", "comment" },
      { "t", "reply" },
      { "n", "new" },
      { "O", "web" },
      { "c-h", "list" },
    }
  end
  return {
    { "j/k", "scroll" },
    { "c-h", "list" },
    { "O", "web" },
    { "q", "close" },
  }
end

-- Format a single item row for the left pane
local function format_left_item(item, selected, row_w)
  local edge_hl = selected and "CharmSelect" or "CharmFloat"
  local main_hl = selected and "CharmSelect" or "CharmFile"
  local meta_hl = selected and "CharmSelectMuted" or "CharmFaint"
  local inner_w = math.max(6, row_w - 2)
  local chunks = { { " ", edge_hl } }

  if ui.tab == "overview" then
    local glyph = item.icon or "◆"
    local ghl = selected and "CharmSelect" or (item.hl or "CharmPrimary")
    local badge = item.badge or ""
    local bw = util.display_width(badge)
    local label_w = math.max(6, inner_w - 2 - (bw > 0 and (bw + 2) or 0))
    chunks[#chunks + 1] = { glyph .. " ", ghl }
    chunks[#chunks + 1] = { util.pad(util.truncate(item.label or "", label_w), label_w), main_hl }
    if bw > 0 then
      chunks[#chunks + 1] = { "  ", edge_hl }
      chunks[#chunks + 1] = { badge, meta_hl }
    end
  elseif ui.tab == "prs" then
    local ci_g, ci_hl = pr_ci_state(item)
    if selected then
      ci_hl = "CharmSelect"
    end
    local num = "#" .. tostring(item.number or "?")
    local state = tostring(item.state or "OPEN"):upper()
    local badge = item.isDraft and "DRF" or (state == "MERGED" and "MRG" or (state == "CLOSED" and "CLS" or "OPN"))
    local badge_hl = selected and "CharmSelect"
      or (item.isDraft and "CharmFaint"
        or (state == "MERGED" and "CharmPrimary"
          or (state == "CLOSED" and "CharmError" or "CharmSuccess")))
    local add = tonumber(item.additions) or 0
    local del = tonumber(item.deletions) or 0
    local login = author_login(item)
    local stat = (add > 0 or del > 0) and ("+" .. add .. "/-" .. del) or ("@" .. login)
    local show_av = inner_w >= 38 and login ~= "" and login ~= "ghost"
    local av_c, av_w = nil, 0
    if show_av then
      av_c, av_w = avatar_chunk(login, selected)
    end
    local right_w = util.display_width(stat) + 1 + util.display_width(badge) + (show_av and (av_w + 1) or 0)
    local left_prefix_w = 2 + util.display_width(num) + 1
    local title_w = math.max(6, inner_w - left_prefix_w - right_w - 2)
    chunks[#chunks + 1] = { ci_g .. " ", ci_hl }
    chunks[#chunks + 1] = { num .. " ", selected and "CharmSelect" or "CharmPrimary" }
    chunks[#chunks + 1] = { util.pad(util.truncate(item.title or "", title_w), title_w), main_hl }
    chunks[#chunks + 1] = { " ", edge_hl }
    if show_av and av_c then
      chunks[#chunks + 1] = av_c
      chunks[#chunks + 1] = { " ", edge_hl }
    end
    chunks[#chunks + 1] = { stat, meta_hl }
    chunks[#chunks + 1] = { " ", edge_hl }
    chunks[#chunks + 1] = { badge, badge_hl }
  elseif ui.tab == "ci" then
    local g, ghl = ci_icon(item.status, item.conclusion)
    if selected then
      ghl = "CharmSelect"
    end
    local wf = item.workflowName or item.name or "workflow"
    local br = item.headBranch or item.head_branch or ""
    local tm = rel_time(item.createdAt or item.created_at or item.updatedAt)
    local right_txt = (br ~= "" and (util.truncate(br, 10) .. " ") or "") .. tm
    local rw = util.display_width(right_txt)
    local title = item.displayTitle or item.display_title or wf
    local title_w = math.max(6, inner_w - 2 - rw - 1)
    chunks[#chunks + 1] = { g .. " ", ghl }
    chunks[#chunks + 1] = { util.pad(util.truncate(wf .. ": " .. title, title_w), title_w), main_hl }
    chunks[#chunks + 1] = { " ", edge_hl }
    chunks[#chunks + 1] = { right_txt, meta_hl }
  elseif ui.tab == "issues" then
    local closed = tostring(item.state or "OPEN"):upper() == "CLOSED"
    local g = closed and "✓" or "●"
    local ghl = selected and "CharmSelect" or (closed and "CharmPrimary" or "CharmSuccess")
    local num = "#" .. tostring(item.number or "?")
    local comments_n = 0
    if type(item.comments) == "table" then
      comments_n = item.comments.totalCount or #item.comments
    elseif type(item.comments) == "number" then
      comments_n = item.comments
    end
    local login = author_login(item)
    local show_av = inner_w >= 34 and login ~= "" and login ~= "ghost"
    local av_c, av_w = nil, 0
    if show_av then
      av_c, av_w = avatar_chunk(login, selected)
    end
    local meta = "@" .. util.truncate(login, 10) .. (comments_n > 0 and (" 💬" .. comments_n) or "")
    local mw = util.display_width(meta) + (show_av and (av_w + 1) or 0)
    local prefix_w = 2 + util.display_width(num) + 1
    local title_w = math.max(6, inner_w - prefix_w - mw - 1)
    chunks[#chunks + 1] = { g .. " ", ghl }
    chunks[#chunks + 1] = { num .. " ", selected and "CharmSelect" or "CharmSecondary" }
    chunks[#chunks + 1] = { util.pad(util.truncate(item.title or "", title_w), title_w), main_hl }
    chunks[#chunks + 1] = { " ", edge_hl }
    if show_av and av_c then
      chunks[#chunks + 1] = av_c
      chunks[#chunks + 1] = { " ", edge_hl }
    end
    chunks[#chunks + 1] = { meta, meta_hl }
  elseif ui.tab == "discussions" then
    local answered = item.answered == true or item.isAnswered == true or item.answer ~= nil
    local g = answered and "✓" or "◆"
    local ghl = selected and "CharmSelect" or (answered and "CharmSuccess" or "CharmAccent")
    local num = "#" .. tostring(item.number or "?")
    local cat = type(item.category) == "table" and (item.category.name or "") or tostring(item.category or "")
    local up = tonumber(item.upvotes or item.upvoteCount) or 0
    local login = author_login(item)
    local show_av = inner_w >= 36 and login ~= "" and login ~= "ghost"
    local av_c, av_w = nil, 0
    if show_av then
      av_c, av_w = avatar_chunk(login, selected)
    end
    local meta = (cat ~= "" and (util.truncate(cat, 8) .. " ") or "") .. "▲" .. up
    local mw = util.display_width(meta) + (show_av and (av_w + 1) or 0)
    local prefix_w = 2 + util.display_width(num) + 1
    local title_w = math.max(6, inner_w - prefix_w - mw - 1)
    chunks[#chunks + 1] = { g .. " ", ghl }
    chunks[#chunks + 1] = { num .. " ", selected and "CharmSelect" or "CharmAccent" }
    chunks[#chunks + 1] = { util.pad(util.truncate(item.title or "", title_w), title_w), main_hl }
    chunks[#chunks + 1] = { " ", edge_hl }
    if show_av and av_c then
      chunks[#chunks + 1] = av_c
      chunks[#chunks + 1] = { " ", edge_hl }
    end
    chunks[#chunks + 1] = { meta, meta_hl }
  end

  chunks[#chunks + 1] = { " ", edge_hl }
  return chunks
end

render_left = function()
  if not is_open() then
    return
  end
  local width = vim.api.nvim_win_get_width(ui.left_win)
  local height = vim.api.nvim_win_get_height(ui.left_win)
  local visible_rows = math.max(1, height - 5) -- lines 3 .. height-3

  local total = #ui.items
  if total == 0 then
    ui.idx = 1
    ui.scroll = 1
  else
    ui.idx = math.max(1, math.min(ui.idx, total))
    if ui.idx < ui.scroll then
      ui.scroll = ui.idx
    elseif ui.idx > ui.scroll + visible_rows - 1 then
      ui.scroll = ui.idx - visible_rows + 1
    end
    ui.scroll = math.max(1, math.min(ui.scroll, math.max(1, total - visible_rows + 1)))
  end

  vim.bo[ui.left_buf].modifiable = true
  vim.api.nvim_buf_set_lines(ui.left_buf, 0, -1, false, blank_lines(height))
  vim.bo[ui.left_buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(ui.left_buf, left_ns, 0, -1)

  -- Line 0: Crush title bar
  local repo_name = ui.repo and (ui.repo.nameWithOwner or ui.repo.full_name or ui.repo.name) or "detecting…"
  float.render_line_chunks(
    ui.left_buf,
    left_ns,
    0,
    float.title("GitHub", width, repo_name),
    { priority = 100 }
  )

  -- Line 1: 5 clickable Top Tabs
  local tab_chunks = { { " ", "CharmFloat" } }
  ui.tab_hits = {}
  local col = 2
  for i, t in ipairs(TABS) do
    if i > 1 then
      tab_chunks[#tab_chunks + 1] = { " │ ", "CharmSep" }
      col = col + 3
    end
    local lbl = t.key .. " " .. t.label
    local w = util.display_width(lbl)
    ui.tab_hits[#ui.tab_hits + 1] = {
      id = t.id,
      start_col = col,
      end_col = col + w - 1,
    }
    local active = (t.id == ui.tab)
    local hovered = (t.id == ui.hover_tab)
    local hl = active and "CharmTabSel" or (hovered and "CharmPrimary" or "CharmMuted")
    tab_chunks[#tab_chunks + 1] = { lbl, hl }
    col = col + w
  end
  float.render_line_chunks(ui.left_buf, left_ns, 1, tab_chunks, { priority = 100 })

  -- Line 2: Context bar (filter, pending review badge, loading spinner)
  local ctx = { { " ", "CharmFloat" } }
  local flt = ui.filters[ui.tab] or "all"
  if ui.tab == "prs" or ui.tab == "issues" or ui.tab == "ci" then
    ctx[#ctx + 1] = { "filter: ", "CharmFaint" }
    ctx[#ctx + 1] = { flt, "CharmAccent" }
    ctx[#ctx + 1] = { "  (" .. total .. ")", "CharmFaint" }
  else
    ctx[#ctx + 1] = { ui.tab, "CharmDim" }
    ctx[#ctx + 1] = { "  (" .. total .. ")", "CharmFaint" }
  end
  local pend = total_pending_count()
  if pend > 0 then
    ctx[#ctx + 1] = { "  ", "CharmFloat" }
    ctx[#ctx + 1] = { "● " .. pend .. " pending", "CharmWarn" }
  end
  if ui.loading or ui.detail_loading then
    ctx[#ctx + 1] = { "  ", "CharmFloat" }
    ctx[#ctx + 1] = { SPINNER[ui.spinner_idx] .. " syncing", "CharmInfo" }
  end
  float.render_line_chunks(ui.left_buf, left_ns, 2, ctx, { priority = 100 })

  -- Lines 3 .. height-3: Scrollable item list
  if total == 0 then
    local msg = ui.loading and (SPINNER[ui.spinner_idx] .. " loading " .. ui.tab .. "…")
      or ("no " .. ui.tab .. " (" .. flt .. ")")
    float.render_line_chunks(ui.left_buf, left_ns, 3, { { " " .. msg, "CharmFaint" } }, { priority = 90 })
  else
    local has_sb = total > visible_rows
    local row_w = has_sb and math.max(8, width - 1) or width
    local thumb_s, thumb_e = float.scrollbar_thumb(total, visible_rows, ui.scroll)
    for v = 1, visible_rows do
      local i = ui.scroll + v - 1
      local item = ui.items[i]
      if item then
        local row0 = 2 + v
        local sel = (i == ui.idx)
        local chunks = format_left_item(item, sel, row_w)
        if has_sb then
          if thumb_s and v >= thumb_s and v <= thumb_e then
            chunks[#chunks + 1] = { "┃", "CharmScrollThumb" }
          else
            chunks[#chunks + 1] = { "│", "CharmScrollTrack" }
          end
        end
        if sel then
          float.render_line_chunks(ui.left_buf, left_ns, row0, chunks, {
            line_hl_group = "CharmSelect",
            hl_eol = true,
            priority = 200,
          })
        else
          float.render_line_chunks(ui.left_buf, left_ns, row0, chunks, { priority = 200 })
        end
      end
    end
  end

  -- Last line: Hints
  float.render_line_chunks(
    ui.left_buf,
    left_ns,
    height - 1,
    float.hints(left_hints(), width),
    { priority = 100 }
  )
  pcall(vim.api.nvim_win_set_cursor, ui.left_win, { 1, 0 })
end

-- Build right_rows from current state
local function push_row(rows, text, opts)
  opts = opts or {}
  rows[#rows + 1] = {
    text = text or "",
    chunks = opts.chunks,
    hl = opts.hl,
    meta = opts.meta,
  }
end

local function push_rule(rows, title, width, right_text)
  local w = math.max(20, (width or 70) - 2)
  local chunks = require("charm.ui.modal").section_rule(title, w, right_text)
  table.insert(chunks, 1, { " ", "CharmFloat" })
  push_row(rows, "", { chunks = chunks })
end

local function push_md_body(rows, body, width)
  local w = math.max(24, (width or 70) - 4)
  if not body or vim.trim(body) == "" then
    push_row(rows, "  (no description)", { hl = "CharmFaint" })
    return
  end
  local in_code = false
  for _, line in ipairs(wrap_lines(body, w)) do
    if line:match("^```") then
      in_code = not in_code
      push_row(rows, "  " .. line, { hl = "CharmGlowRule" })
    elseif in_code then
      push_row(rows, "  " .. line, { hl = "CharmGlowCode" })
    elseif line:match("^#%s+") then
      push_row(rows, "  " .. line, { hl = "CharmGlowH1" })
    elseif line:match("^##%s+") then
      push_row(rows, "  " .. line, { hl = "CharmGlowH2" })
    elseif line:match("^###+%s+") then
      push_row(rows, "  " .. line, { hl = "CharmGlowH3" })
    elseif line:match("^>") then
      push_row(rows, "  " .. line, { hl = "CharmGlowQuote" })
    else
      push_row(rows, "  " .. line)
    end
  end
end

-- Helper to index threads and pending comments by file:side:line
local function index_pr_annotations(threads, pending)
  local t_map = {}
  local unmatched_threads = {}
  for _, th in ipairs(threads or {}) do
    local path = th.path
    local ln = tonumber(th.line or th.originalLine)
    local side = tostring(th.diffSide or th.side or "RIGHT"):upper()
    if path and ln then
      local key = path .. "|" .. side .. "|" .. tostring(ln)
      t_map[key] = t_map[key] or {}
      t_map[key][#t_map[key] + 1] = th
    else
      unmatched_threads[#unmatched_threads + 1] = th
    end
  end

  local p_map = {}
  for idx, pc in ipairs(pending or {}) do
    local key = (pc.path or "") .. "|" .. tostring(pc.side or "RIGHT"):upper() .. "|" .. tostring(pc.line or 0)
    p_map[key] = p_map[key] or {}
    p_map[key][#p_map[key] + 1] = { idx = idx, comment = pc }
  end
  return t_map, p_map, unmatched_threads
end

build_right_rows = function()
  local rows = {}
  local width = (ui.right_win and vim.api.nvim_win_is_valid(ui.right_win))
      and vim.api.nvim_win_get_width(ui.right_win)
    or 80
  local item = current_item()

  if ui.detail_loading and not (ui.detail_data or item) then
    push_row(rows, "")
    push_row(rows, "  " .. SPINNER[ui.spinner_idx] .. " Loading details from GitHub…", { hl = "CharmInfo" })
    ui.right_rows = rows
    return
  end

  if ui.tab == "overview" then
    local repo = ui.repo
    if not repo then
      push_row(rows, "")
      push_row(rows, "  No GitHub repository detected for current directory.", { hl = "CharmWarn" })
      push_row(rows, "  Ensure `gh` CLI is installed and authenticated (`gh auth status`).", { hl = "CharmFaint" })
      ui.right_rows = rows
      return
    end
    local key = item and item.id or "repo"
    if key == "readme" and ui.readme then
      push_rule(rows, "README", width, repo.nameWithOwner or "")
      push_row(rows, "")
      push_md_body(rows, ui.readme, width)
    else
      push_rule(rows, repo.nameWithOwner or repo.name or "Repository", width, repo.isPrivate and "PRIVATE" or "PUBLIC")
      push_row(rows, "")
      if repo.description and repo.description ~= "" then
        push_md_body(rows, repo.description, width)
        push_row(rows, "")
      end
      local lang = type(repo.primaryLanguage) == "table" and repo.primaryLanguage.name or (repo.language or "—")
      local def_br = type(repo.defaultBranchRef) == "table" and repo.defaultBranchRef.name or (repo.default_branch or "main")
      push_row(rows, "", {
        chunks = {
          { "  ★ Stars: ", "CharmFaint" },
          { tostring(repo.stars or repo.stargazerCount or 0), "CharmWarn" },
          { "   ⑂ Forks: ", "CharmFaint" },
          { tostring(repo.forks or repo.forkCount or 0), "CharmInfo" },
          { "   ● Issues: ", "CharmFaint" },
          { tostring(repo.open_issues_count or 0), "CharmAccent" },
          { "   ⎇ Branch: ", "CharmFaint" },
          { def_br, "CharmSuccess" },
        },
      })
      push_row(rows, "")
      push_rule(rows, "Quick Navigation", width)
      push_row(rows, "  [2] Pull Requests  — Review diffs, inline comments, multi-line reviews, merge", { hl = "CharmDim" })
      push_row(rows, "  [3] CI Actions     — Inspect workflow runs, jobs, steps, and failed logs", { hl = "CharmDim" })
      push_row(rows, "  [4] Issues         — Browse, comment, create, and close/reopen issues", { hl = "CharmDim" })
      push_row(rows, "  [5] Discussions    — Categories, upvotes, accepted answers, nested replies", { hl = "CharmDim" })
      if ui.readme then
        push_row(rows, "")
        push_rule(rows, "README Preview", width)
        push_row(rows, "")
        push_md_body(rows, ui.readme, width)
      end
    end
  elseif ui.tab == "prs" then
    local pr = ui.detail_data or item
    if not pr then
      push_row(rows, "  Select a pull request on the left.", { hl = "CharmFaint" })
      ui.right_rows = rows
      return
    end
    local pr_num = pr.number
    local pending = pending_for(pr_num)

    if ui.pr_subtab == "conversation" then
      local state = tostring(pr.state or "OPEN"):upper()
      local head = pr.headRefName or (pr.head and pr.head.ref) or "?"
      local base = pr.baseRefName or (pr.base and pr.base.ref) or "?"
      local ci_g, ci_hl = pr_ci_state(pr)
      local rev_dec = tostring(pr.reviewDecision or "REVIEW_REQUIRED")
      push_row(rows, "", {
        chunks = {
          { "  #" .. tostring(pr_num) .. " ", "CharmPrimary" },
          { pr.title or "", "CharmGlowH1" },
        },
      })
      local pr_author = author_login(pr)
      local pr_av = avatar_chunk(pr_author, false)
      push_row(rows, "", {
        chunks = {
          { "  " .. state .. " ", state == "MERGED" and "CharmGHMergedPill" or (state == "OPEN" and "CharmSuccess" or "CharmError") },
          { "  ", "CharmFloat" },
          pr_av,
          { " @" .. pr_author, "CharmSecondary" },
          { "  " .. head .. " → " .. base, "CharmInfo" },
          { "  +" .. tostring(pr.additions or 0), "CharmGitAdd" },
          { "/-" .. tostring(pr.deletions or 0), "CharmGitDel" },
          { "  " .. ci_g .. " " .. rev_dec, ci_hl },
        },
        meta = { kind = "author", login = pr_author },
      })
      if type(pr.labels) == "table" and #pr.labels > 0 then
        local lc = { { "  labels: ", "CharmFaint" } }
        for _, lb in ipairs(pr.labels) do
          local name = type(lb) == "table" and (lb.name or "") or tostring(lb)
          lc[#lc + 1] = { "[" .. name .. "] ", "CharmPill" }
        end
        push_row(rows, "", { chunks = lc })
      end
      push_row(rows, "")
      push_rule(rows, "Description", width, rel_time(pr.createdAt or pr.created_at))
      push_md_body(rows, pr.body, width)

      -- Reviews
      local reviews = pr.reviews or {}
      if type(reviews) == "table" and #reviews > 0 then
        push_row(rows, "")
        push_rule(rows, "Reviews", width, tostring(#reviews))
        for _, rev in ipairs(reviews) do
          local st = tostring(rev.state or "COMMENTED"):upper()
          local st_hl = st == "APPROVED" and "CharmSuccess"
            or (st == "CHANGES_REQUESTED" and "CharmError" or "CharmInfo")
          local rev_author = author_login(rev)
          local rev_av = avatar_chunk(rev_author, false)
          push_row(rows, "", {
            chunks = {
              { "  ", "CharmFloat" },
              rev_av,
              { " @" .. rev_author .. " ", "CharmSecondary" },
              { "[" .. st .. "]", st_hl },
              { "  " .. rel_time(rev.submittedAt or rev.submitted_at), "CharmFaint" },
            },
            meta = { kind = "author", login = rev_author },
          })
          if rev.body and vim.trim(rev.body) ~= "" then
            push_md_body(rows, rev.body, width - 2)
          end
        end
      end

      -- Comments
      local comments = pr.comments or {}
      if type(comments) == "table" and comments.nodes then
        comments = comments.nodes
      end
      push_row(rows, "")
      push_rule(rows, "Comments", width, tostring(#comments))
      if #comments == 0 then
        if ui.detail_loading then
          push_row(rows, "  " .. SPINNER[ui.spinner_idx] .. " Syncing reviews & comments…", { hl = "CharmDim" })
        else
          push_row(rows, "  No comments yet. Press [c] to add a comment.", { hl = "CharmFaint" })
        end
      else
        for _, cm in ipairs(comments) do
          local cm_author = author_login(cm)
          local cm_av = avatar_chunk(cm_author, false)
          push_row(rows, "", {
            chunks = {
              { "  ", "CharmFloat" },
              cm_av,
              { " @" .. cm_author, "CharmSecondary" },
              { "  " .. rel_time(cm.createdAt or cm.created_at), "CharmFaint" },
            },
            meta = { kind = "author", login = cm_author },
          })
          push_md_body(rows, cm.body, width - 2)
          push_row(rows, "")
        end
        if ui.detail_loading then
          push_row(rows, "  " .. SPINNER[ui.spinner_idx] .. " Syncing reviews & threads…", { hl = "CharmDim" })
        end
      end
    elseif ui.pr_subtab == "diff" then
      local parsed = nil
      if ui.pr_diff_files and #ui.pr_diff_files > 0 then
        parsed = ui.pr_diff_files
      elseif ui.pr_diff_raw and ui.pr_diff_raw ~= "" then
        parsed = parse_unified_diff(ui.pr_diff_raw)
      elseif ui.pr_files and #ui.pr_files > 0 then
        parsed = parse_pr_files(ui.pr_files)
      end

      if not parsed or #parsed == 0 then
        if ui.detail_loading then
          push_row(rows, "  " .. SPINNER[ui.spinner_idx] .. " Loading diff…", { hl = "CharmDim" })
        elseif ui.pr_diff_err then
          push_row(rows, "  Diff error: " .. tostring(ui.pr_diff_err), { hl = "DiagnosticError" })
        else
          push_row(rows, "  (no diff available)", { hl = "CharmFaint" })
        end
      else
        local t_map, p_map, unmatched = index_pr_annotations(ui.pr_threads, pending)
        for _, f in ipairs(parsed) do
          local ic = icon_for(f.path)
          local icon_txt = ic and (ic.glyph .. " ") or "󰈙 "
          local kic = ic and ic.svg and kitty.get(ic.svg) or nil
          if kic and kic.text then
            icon_txt = kic.text .. " "
          end
          push_row(rows, "", {
            chunks = {
              { " " .. icon_txt, (kic and kic.hl) or (ic and ic.group) or "CharmPrimary" },
              { f.path .. " ", "CharmDiffFile" },
              { "+" .. tostring(f.additions or 0), "CharmGitAdd" },
              { " / ", "CharmFaint" },
              { "-" .. tostring(f.deletions or 0), "CharmGitDel" },
            },
            hl = "CharmDiffFile",
            meta = { kind = "file", path = f.path },
          })

          for _, dl in ipairs(f.lines) do
            if dl.kind == "file" then
              -- already rendered above as the file header
            elseif dl.kind == "meta" then
              if dl.text and (dl.text:sub(1, 1) == "\\" or dl.text:match("^Binary ")) then
                push_row(rows, "   " .. dl.text, { hl = "CharmFaint" })
              end
            elseif dl.kind == "hunk" then
              push_row(rows, " " .. dl.text, {
                hl = "CharmDiffHunk",
                meta = { kind = "hunk", path = f.path },
              })
            else
              local o_str = dl.old_line and string.format("%4d", dl.old_line) or "    "
              local n_str = dl.new_line and string.format("%4d", dl.new_line) or "    "
              local sign = dl.kind == "add" and "+" or (dl.kind == "del" and "-" or " ")
              local side = dl.side or (dl.kind == "del" and "LEFT" or "RIGHT")
              local line_num = dl.line or (side == "LEFT" and dl.old_line or dl.new_line)
              local line_hl = dl.kind == "add" and "CharmDiffAdd"
                or (dl.kind == "del" and "CharmDiffDel" or nil)
              local sign_hl = dl.kind == "add" and "CharmGitAdd"
                or (dl.kind == "del" and "CharmGitDel" or "CharmFaint")
              local raw_txt = tostring(dl.text or "")
              if (dl.kind == "add" and raw_txt:sub(1, 1) == "+")
                or (dl.kind == "del" and raw_txt:sub(1, 1) == "-")
                or (dl.kind == "ctx" and raw_txt:sub(1, 1) == " ")
              then
                raw_txt = raw_txt:sub(2)
              end
              local txt = raw_txt:gsub("\t", "  ")
              local gutter = " " .. o_str .. "│" .. n_str .. " "
              push_row(rows, string.format(" %s│%s %s%s", o_str, n_str, sign, txt), {
                hl = line_hl,
                meta = {
                  kind = "diff_line",
                  path = f.path,
                  line = line_num,
                  side = side,
                  old_line = dl.old_line,
                  new_line = dl.new_line,
                  diff_kind = dl.kind,
                  raw_code = txt,
                  gutter_bytes = #gutter,
                  sign_bytes = #sign,
                  sign_hl = sign_hl,
                },
              })

              -- Render inline GitHub Review Threads right beneath this diff line
              local tkey = f.path .. "|" .. side .. "|" .. tostring(line_num)
              for _, th in ipairs(t_map[tkey] or {}) do
                local resolved = th.isResolved == true
                local outdated = th.isOutdated == true
                local thread_id = th.id
                local comments = (th.comments and th.comments.nodes) or th.comments or {}
                local first_cid = comments[1] and (comments[1].databaseId or comments[1].id)
                local hdr = {
                  { "     ╭─ Review Thread ", "CharmPrimary" },
                }
                if resolved then
                  hdr[#hdr + 1] = { " [RESOLVED] ", "CharmGHResolvedPill" }
                end
                if outdated then
                  hdr[#hdr + 1] = { " [OUTDATED] ", "CharmWarn" }
                end
                hdr[#hdr + 1] = { "  [t] reply  [x] " .. (resolved and "unresolve" or "resolve"), "CharmFaint" }
                push_row(rows, "", {
                  chunks = hdr,
                  hl = "CharmGHThread",
                  meta = {
                    kind = "thread",
                    thread_id = thread_id,
                    comment_id = first_cid,
                    resolved = resolved,
                    path = f.path,
                    line = dl.line,
                  },
                })
                for _, c in ipairs(comments) do
                  local cid = c.databaseId or c.id
                  local th_author = author_login(c)
                  local th_av = avatar_chunk(th_author, false)
                  push_row(rows, "", {
                    chunks = {
                      { "     │ ", "CharmPrimary" },
                      th_av,
                      { " @" .. th_author, "CharmSecondary" },
                      { "  " .. rel_time(c.createdAt or c.created_at), "CharmFaint" },
                    },
                    hl = "CharmGHThread",
                    meta = {
                      kind = "thread",
                      thread_id = thread_id,
                      comment_id = cid or first_cid,
                      resolved = resolved,
                      login = th_author,
                      path = f.path,
                      line = line_num,
                    },
                  })
                  for _, bl in ipairs(wrap_lines(c.body or "", width - 12)) do
                    push_row(rows, "     │ " .. bl, {
                      hl = "CharmGHThread",
                      meta = {
                        kind = "thread",
                        thread_id = thread_id,
                        comment_id = cid or first_cid,
                        resolved = resolved,
                      },
                    })
                  end
                end
                push_row(rows, "     ╰────────────────────────────────────────", {
                  hl = "CharmPrimary",
                  meta = {
                    kind = "thread",
                    thread_id = thread_id,
                    comment_id = first_cid,
                    resolved = resolved,
                  },
                })
              end

              -- Render Pending Review Comments right beneath this diff line
              for _, entry in ipairs(p_map[tkey] or {}) do
                local pc = entry.comment
                local range_lbl = pc.start_line and (tostring(pc.start_line) .. ".." .. tostring(pc.line)) or tostring(pc.line)
                push_row(rows, "", {
                  chunks = {
                    { "     ╭─ ", "CharmWarn" },
                    { " [PENDING REVIEW] ", "CharmGHPendingPill" },
                    { "  L" .. range_lbl .. " (" .. pc.side .. ")  [R] submit review", "CharmFaint" },
                  },
                  hl = "CharmGHThread",
                  meta = { kind = "pending", pending_idx = entry.idx, pr_num = pr_num },
                })
                for _, bl in ipairs(wrap_lines(pc.body or "", width - 12)) do
                  push_row(rows, "     │ " .. bl, {
                    hl = "CharmGHThread",
                    meta = { kind = "pending", pending_idx = entry.idx, pr_num = pr_num },
                  })
                end
                push_row(rows, "     ╰────────────────────────────────────────", {
                  hl = "CharmWarn",
                  meta = { kind = "pending", pending_idx = entry.idx, pr_num = pr_num },
                })
              end
            end
          end
          push_row(rows, "")
        end

        if #unmatched > 0 then
          push_rule(rows, "Other / Outdated Review Threads", width, tostring(#unmatched))
          for _, th in ipairs(unmatched) do
            local comments = (th.comments and th.comments.nodes) or th.comments or {}
            local first_cid = comments[1] and (comments[1].databaseId or comments[1].id)
            push_row(rows, "  " .. (th.path or "file") .. " [t] reply [x] resolve", {
              hl = "CharmPrimary",
              meta = { kind = "thread", thread_id = th.id, comment_id = first_cid, resolved = th.isResolved == true },
            })
            for _, c in ipairs(comments) do
              local u_author = author_login(c)
              local u_av = avatar_chunk(u_author, false)
              push_row(rows, "", {
                chunks = {
                  { "    ", "CharmFloat" },
                  u_av,
                  { " @" .. u_author .. ": ", "CharmSecondary" },
                  { (c.body or ""):gsub("\n", " "), "CharmDim" },
                },
                meta = {
                  kind = "thread",
                  thread_id = th.id,
                  comment_id = c.databaseId or c.id or first_cid,
                  resolved = th.isResolved == true,
                  login = u_author,
                  path = th.path,
                },
              })
            end
          end
        end
      end
    elseif ui.pr_subtab == "checks" then
      push_rule(rows, "Status Checks", width)
      local contexts = ui.pr_checks
      if not contexts or #contexts == 0 then
        local rollup = pr.statusCheckRollup or pr.checks or {}
        contexts = (type(rollup) == "table" and rollup.contexts and rollup.contexts.nodes) or rollup
      end
      if type(contexts) ~= "table" or #contexts == 0 then
        if ui.detail_loading then
          push_row(rows, "  " .. SPINNER[ui.spinner_idx] .. " Loading status checks…", { hl = "CharmDim" })
        else
          push_row(rows, "  No status checks reported for this PR.", { hl = "CharmFaint" })
        end
      else
        for _, c in ipairs(contexts) do
          local g, ghl = ci_icon(c.state or c.status, c.bucket or c.conclusion or c.state)
          local name = c.name or c.context or "check"
          local st = tostring(c.state or c.conclusion or c.bucket or "")
          push_row(rows, "", {
            chunks = {
              { "  " .. g .. " ", ghl },
              { util.pad(util.truncate(name, 38), 38), "CharmFile" },
              { "  " .. st, ghl },
            },
            meta = {
              kind = "check",
              name = name,
              status = st,
              workflow = c.workflowName or c.workflow or "",
              duration = c.completedAt and c.startedAt and (rel_time(c.startedAt) .. " → " .. rel_time(c.completedAt)) or "",
              url = c.link or c.detailsUrl or c.targetUrl,
            },
          })
        end
      end
    elseif ui.pr_subtab == "pending" then
      push_rule(rows, "Pending Review Queue", width, tostring(#pending) .. " comments")
      push_row(rows, "")
      if #pending == 0 then
        push_row(rows, "  No pending line comments queued for PR #" .. tostring(pr_num) .. ".", { hl = "CharmFaint" })
        push_row(rows, "  Switch to [d] Diff and press [c] (or Visual V+c) on any line to queue comments.", { hl = "CharmDim" })
        push_row(rows, "  Press [R] anytime to submit an Approve / Request Changes / Comment review.", { hl = "CharmDim" })
      else
        for i, pc in ipairs(pending) do
          local range_lbl = pc.start_line and (tostring(pc.start_line) .. ".." .. tostring(pc.line)) or tostring(pc.line)
          push_row(rows, "", {
            chunks = {
              { string.format("  %d. ", i), "CharmWarn" },
              { (pc.path or "") .. ":" .. range_lbl .. " ", "CharmPrimary" },
              { "(" .. tostring(pc.side or "RIGHT") .. ")  [D] remove", "CharmFaint" },
            },
            meta = { kind = "pending", pending_idx = i, pr_num = pr_num },
          })
          for _, bl in ipairs(wrap_lines(pc.body or "", width - 8)) do
            push_row(rows, "     " .. bl, {
              hl = "CharmGHThread",
              meta = { kind = "pending", pending_idx = i, pr_num = pr_num },
            })
          end
          push_row(rows, "")
        end
        push_row(rows, "  Press [R] to submit all " .. #pending .. " comments in one atomic GitHub review.", { hl = "CharmSuccess" })
      end
    end
  elseif ui.tab == "ci" then
    local run = ui.detail_data or item
    if not run then
      push_row(rows, "  Select a workflow run on the left.", { hl = "CharmFaint" })
      ui.right_rows = rows
      return
    end
    local g, ghl = ci_icon(run.status, run.conclusion)
    push_row(rows, "", {
      chunks = {
        { "  " .. g .. " ", ghl },
        { (run.workflowName or run.name or "Workflow") .. " #" .. tostring(run.databaseId or run.id or ""), "CharmGlowH1" },
      },
    })
    push_row(rows, "", {
      chunks = {
        { "  branch: ", "CharmFaint" },
        { tostring(run.headBranch or run.head_branch or "?"), "CharmInfo" },
        { "  event: ", "CharmFaint" },
        { tostring(run.event or "?"), "CharmDim" },
        { "  status: ", "CharmFaint" },
        { tostring(run.conclusion or run.status or "?"), ghl },
      },
    })
    push_row(rows, "")

    if ui.ci_subtab == "jobs" then
      push_rule(rows, "Jobs & Steps", width, "Enter/Click job for logs")
      local jobs = ui.ci_jobs or run.jobs or {}
      if #jobs == 0 then
        if ui.detail_loading then
          push_row(rows, "  " .. SPINNER[ui.spinner_idx] .. " Loading jobs…", { hl = "CharmDim" })
        else
          push_row(rows, "  No jobs loaded yet.", { hl = "CharmFaint" })
        end
      else
        for _, job in ipairs(jobs) do
          local jg, jhl = ci_icon(job.status, job.conclusion)
          local jid = job.databaseId or job.id
          local jstatus = tostring(job.conclusion or job.status or "")
          local jmeta = {
            kind = "ci_job",
            job_id = jid,
            job_name = job.name,
            run_id = run.databaseId or run.id or (item and (item.databaseId or item.id)),
            status = jstatus,
            workflow = run.workflowName or run.name or "",
            started_at = job.startedAt or job.started_at,
            completed_at = job.completedAt or job.completed_at,
            url = job.url or job.html_url or run.url or run.html_url,
          }
          push_row(rows, "", {
            chunks = {
              { "  " .. jg .. " ", jhl },
              { job.name or "job", "CharmPrimary" },
              { "  [" .. jstatus .. "]  (Enter: logs)", "CharmFaint" },
            },
            meta = jmeta,
          })
          for _, step in ipairs(job.steps or {}) do
            local sg, shl = ci_icon(step.status, step.conclusion)
            push_row(rows, "", {
              chunks = {
                { "      " .. sg .. " ", shl },
                { step.name or "step", "CharmDim" },
              },
              meta = jmeta,
            })
          end
          push_row(rows, "")
        end
      end
    elseif ui.ci_subtab == "logs" then
      local jname = (ui.ci_selected_job and ui.ci_selected_job.name) or "Job Logs"
      push_rule(rows, jname, width, tostring(#(ui.ci_logs_lines or {})) .. " lines")
      if not ui.ci_logs_lines or #ui.ci_logs_lines == 0 then
        if ui.detail_loading then
          push_row(rows, "  " .. SPINNER[ui.spinner_idx] .. " Loading job logs…", { hl = "CharmDim" })
        else
          push_row(rows, "  Select a job in [J] Jobs & Steps and press <CR> to load its logs.", { hl = "CharmFaint" })
        end
      else
        local wrap_w = math.max(20, width - 4)
        for _, l in ipairs(ui.ci_logs_lines) do
          local hl = nil
          if l:match("##%[error%]") or l:lower():match("error:") or l:lower():match("failed") then
            hl = "CharmError"
          elseif l:match("##%[warning%]") or l:lower():match("warn:") then
            hl = "CharmWarn"
          elseif l:match("##%[group%]") then
            hl = "CharmInfo"
          end
          local expanded = l:gsub("\t", "  ")
          if ui.right_wrap then
            local wrapped = wrap_text(expanded, wrap_w)
            for wi, wl in ipairs(wrapped) do
              push_row(rows, (wi == 1 and "  " or "    ") .. wl, { hl = hl, is_log = true })
            end
          else
            push_row(rows, "  " .. expanded, { hl = hl, is_log = true })
          end
        end
      end
    elseif ui.ci_subtab == "failed" then
      push_rule(rows, "Failed Logs", width, tostring(#(ui.ci_failed_lines or {})) .. " lines · " .. (ui.right_wrap and "wrap:ON" or "wrap:OFF"))
      if not ui.ci_failed_lines or #ui.ci_failed_lines == 0 then
        push_row(rows, "  No failed logs for this run.", { hl = "CharmFaint" })
      else
        local wrap_w = math.max(20, width - 4)
        for _, l in ipairs(ui.ci_failed_lines) do
          local hl = (l:lower():match("error") or l:lower():match("fail")) and "CharmError" or nil
          local expanded = l:gsub("\t", "  ")
          if ui.right_wrap then
            local wrapped = wrap_text(expanded, wrap_w)
            for wi, wl in ipairs(wrapped) do
              push_row(rows, (wi == 1 and "  " or "    ") .. wl, { hl = hl, is_log = true })
            end
          else
            push_row(rows, "  " .. expanded, { hl = hl, is_log = true })
          end
        end
      end
    end
  elseif ui.tab == "issues" then
    local iss = ui.detail_data or item
    if not iss then
      push_row(rows, "  Select an issue on the left.", { hl = "CharmFaint" })
      ui.right_rows = rows
      return
    end
    local st = tostring(iss.state or "OPEN"):upper()
    push_row(rows, "", {
      chunks = {
        { "  #" .. tostring(iss.number or "?") .. " ", "CharmSecondary" },
        { iss.title or "", "CharmGlowH1" },
      },
    })
    local iss_author = author_login(iss)
    local iss_av = avatar_chunk(iss_author, false)
    push_row(rows, "", {
      chunks = {
        { "  " .. st, st == "OPEN" and "CharmSuccess" or "CharmPrimary" },
        { "  ", "CharmFloat" },
        iss_av,
        { " @" .. iss_author, "CharmSecondary" },
        { "  " .. rel_time(iss.createdAt or iss.created_at), "CharmFaint" },
      },
      meta = { kind = "author", login = iss_author },
    })
    if type(iss.labels) == "table" and #iss.labels > 0 then
      local lc = { { "  labels: ", "CharmFaint" } }
      for _, lb in ipairs(iss.labels) do
        lc[#lc + 1] = { "[" .. (type(lb) == "table" and (lb.name or "") or tostring(lb)) .. "] ", "CharmPill" }
      end
      push_row(rows, "", { chunks = lc })
    end
    if type(iss.assignees) == "table" and #iss.assignees > 0 then
      local ac = { { "  assignees: ", "CharmFaint" } }
      for _, as in ipairs(iss.assignees) do
        ac[#ac + 1] = { "@" .. (type(as) == "table" and (as.login or "") or tostring(as)) .. " ", "CharmInfo" }
      end
      push_row(rows, "", { chunks = ac })
    end
    push_row(rows, "")
    push_rule(rows, "Description", width)
    push_md_body(rows, iss.body, width)

    local comments = iss.comments or {}
    if type(comments) == "table" and comments.nodes then
      comments = comments.nodes
    end
    push_row(rows, "")
    push_rule(rows, "Comments", width, tostring(#comments))
    if #comments == 0 then
      push_row(rows, "  No comments yet. Press [c] to add a comment.", { hl = "CharmFaint" })
    else
      for _, cm in ipairs(comments) do
        local cm_author = author_login(cm)
        local cm_av = avatar_chunk(cm_author, false)
        push_row(rows, "", {
          chunks = {
            { "  ", "CharmFloat" },
            cm_av,
            { " @" .. cm_author, "CharmSecondary" },
            { "  " .. rel_time(cm.createdAt or cm.created_at), "CharmFaint" },
          },
          meta = { kind = "author", login = cm_author },
        })
        push_md_body(rows, cm.body, width - 2)
        push_row(rows, "")
      end
    end
  elseif ui.tab == "discussions" then
    local disc = ui.detail_data or item
    if not disc then
      push_row(rows, "  Select a discussion on the left.", { hl = "CharmFaint" })
      ui.right_rows = rows
      return
    end
    local cat = type(disc.category) == "table" and (disc.category.name or "") or tostring(disc.category or "")
    local answered = disc.answered == true or disc.isAnswered == true or disc.answer ~= nil
    push_row(rows, "", {
      chunks = {
        { "  #" .. tostring(disc.number or "?") .. " ", "CharmAccent" },
        { disc.title or "", "CharmGlowH1" },
      },
    })
    local disc_author = author_login(disc)
    local disc_av = avatar_chunk(disc_author, false)
    push_row(rows, "", {
      chunks = {
        { "  [" .. cat .. "] ", "CharmPill" },
        { " ▲" .. tostring(disc.upvotes or disc.upvoteCount or 0), "CharmWarn" },
        { answered and "  ✓ Answered" or "", "CharmSuccess" },
        { "  ", "CharmFloat" },
        disc_av,
        { " @" .. disc_author, "CharmSecondary" },
        { "  " .. rel_time(disc.createdAt or disc.created_at), "CharmFaint" },
      },
      meta = { kind = "author", login = disc_author },
    })
    push_row(rows, "")
    push_rule(rows, "Body", width)
    push_md_body(rows, disc.body, width)

    local comments = (type(disc.comments) == "table" and disc.comments.nodes) or disc.comments or {}
    push_row(rows, "")
    push_rule(rows, "Comments & Replies", width, tostring(#comments))
    if #comments == 0 then
      push_row(rows, "  No comments yet. Press [c] to comment.", { hl = "CharmFaint" })
    else
      for _, cm in ipairs(comments) do
        local is_ans = cm.isAnswer == true
        local cm_author = author_login(cm)
        local cm_av = avatar_chunk(cm_author, false)
        push_row(rows, "", {
          chunks = {
            { "  ", "CharmFloat" },
            cm_av,
            { " @" .. cm_author, "CharmSecondary" },
            { is_ans and "  [✓ ANSWER]" or "", "CharmSuccess" },
            { "  " .. rel_time(cm.createdAt or cm.created_at) .. "  [t] reply", "CharmFaint" },
          },
          meta = { kind = "disc_comment", comment_id = cm.id, discussion_id = disc.id, login = cm_author },
        })
        for _, bl in ipairs(wrap_lines(cm.body or "", width - 6)) do
          push_row(rows, "  " .. bl, {
            meta = { kind = "disc_comment", comment_id = cm.id, discussion_id = disc.id },
          })
        end
        local replies = (type(cm.replies) == "table" and cm.replies.nodes) or cm.replies or {}
        for _, rep in ipairs(replies) do
          local rep_author = author_login(rep)
          local rep_av = avatar_chunk(rep_author, false)
          push_row(rows, "", {
            chunks = {
              { "      ↳ ", "CharmInfo" },
              rep_av,
              { " @" .. rep_author, "CharmInfo" },
              { "  " .. rel_time(rep.createdAt or rep.created_at), "CharmFaint" },
            },
            meta = { kind = "disc_comment", comment_id = cm.id, discussion_id = disc.id, login = rep_author },
          })
          for _, bl in ipairs(wrap_lines(rep.body or "", width - 12)) do
            push_row(rows, "        " .. bl, {
              hl = "CharmDim",
              meta = { kind = "disc_comment", comment_id = cm.id, discussion_id = disc.id },
            })
          end
        end
        push_row(rows, "")
      end
    end
  end

  if #rows == 0 then
    push_row(rows, "  (empty)", { hl = "CharmFaint" })
  end
  ui.right_rows = rows
end

render_right = function()
  if not is_open() then
    return
  end
  local width = vim.api.nvim_win_get_width(ui.right_win)
  local height = vim.api.nvim_win_get_height(ui.right_win)
  local has_subtabs = (ui.tab == "prs" or ui.tab == "ci")
  local body_start_row0 = has_subtabs and 2 or 1 -- 0-based buffer row where body starts
  local vis_h = math.max(1, height - body_start_row0 - 2) -- reserve bottom blank + hints

  local total = #ui.right_rows
  ui.right_cursor = math.max(1, math.min(math.max(1, total), ui.right_cursor))
  local max_scroll = math.max(1, total - vis_h + 1)
  if ui.right_cursor < ui.right_scroll then
    ui.right_scroll = ui.right_cursor
  elseif ui.right_cursor > ui.right_scroll + vis_h - 1 then
    ui.right_scroll = ui.right_cursor - vis_h + 1
  end
  ui.right_scroll = math.max(1, math.min(ui.right_scroll, max_scroll))

  local has_sb = total > vis_h
  local body_w = has_sb and math.max(10, width - 2) or math.max(10, width - 1)
  local thumb_s, thumb_e = float.scrollbar_thumb(total, vis_h, ui.right_scroll)

  local buf_lines = blank_lines(height)
  local hscroll = (not ui.right_wrap) and math.max(0, ui.right_hscroll or 0) or 0
  for v = 1, vis_h do
    local row = ui.right_rows[ui.right_scroll + v - 1]
    if row then
      local txt = row.text or ""
      if hscroll > 0 and row.is_log then
        local chars = util.chars(txt)
        if hscroll < #chars then
          txt = table.concat(chars, "", hscroll + 1)
        else
          txt = ""
        end
      end
      buf_lines[body_start_row0 + v] = util.truncate(txt, body_w)
    end
  end

  vim.bo[ui.right_buf].modifiable = true
  vim.api.nvim_buf_set_lines(ui.right_buf, 0, -1, false, buf_lines)
  vim.bo[ui.right_buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(ui.right_buf, right_ns, 0, -1)
  vim.api.nvim_buf_clear_namespace(ui.right_buf, diff_crayon_ns, 0, -1)

  -- Line 0: Title bar
  float.render_line_chunks(
    ui.right_buf,
    right_ns,
    0,
    float.title(ui.detail_title or "GitHub", width, ui.detail_badge or ""),
    { priority = 100 }
  )

  -- Line 1: Clickable sub-tabs (for PRs & CI)
  ui.subtab_hits = {}
  if has_subtabs then
    local tabs = ui.tab == "prs" and PR_SUBTABS or CI_SUBTABS
    local cur_sub = ui.tab == "prs" and ui.pr_subtab or ui.ci_subtab
    local pr_num = (ui.tab == "prs" and current_item()) and current_item().number or nil
    local pend_n = pr_num and #pending_for(pr_num) or 0
    local chunks = { { " ", "CharmFloat" } }
    local col = 2
    for i, st in ipairs(tabs) do
      if i > 1 then
        chunks[#chunks + 1] = { " │ ", "CharmSep" }
        col = col + 3
      end
      local lbl = "[" .. st.key .. "] " .. st.label
      if st.id == "pending" then
        lbl = lbl .. " (" .. pend_n .. ")"
      end
      local w = util.display_width(lbl)
      ui.subtab_hits[#ui.subtab_hits + 1] = {
        id = st.id,
        start_col = col,
        end_col = col + w - 1,
      }
      local active = (st.id == cur_sub)
      local hovered = (st.id == ui.hover_subtab)
      local hl = active and "CharmTabSel" or (hovered and "CharmPrimary" or "CharmMuted")
      chunks[#chunks + 1] = { lbl, hl }
      col = col + w
    end
    float.render_line_chunks(ui.right_buf, right_ns, 1, chunks, { priority = 100 })
  end

  -- Body rows
  local is_pr_diff = (ui.tab == "prs" and ui.pr_subtab == "diff")
  local diff_by_file = {}
  local diff_file_order = {}
  for v = 1, vis_h do
    local idx = ui.right_scroll + v - 1
    local row = ui.right_rows[idx]
    local row0 = body_start_row0 + v - 1
    if row then
      if row.meta and row.meta.kind == "diff_line" then
        local line_str = buf_lines[body_start_row0 + v] or ""
        local line_len = #line_str
        local gutter_end = math.min(row.meta.gutter_bytes or 13, line_len)
        local sign_end = math.min(gutter_end + (row.meta.sign_bytes or 1), line_len)
        if row.hl then
          vim.api.nvim_buf_set_extmark(ui.right_buf, right_ns, row0, 0, {
            line_hl_group = row.hl,
            hl_eol = true,
            priority = 50,
          })
        end
        if gutter_end > 0 then
          vim.api.nvim_buf_set_extmark(ui.right_buf, right_ns, row0, 0, {
            end_row = row0,
            end_col = gutter_end,
            hl_group = "CharmDiffGutter",
            priority = 80,
          })
        end
        if sign_end > gutter_end and row.meta.sign_hl then
          vim.api.nvim_buf_set_extmark(ui.right_buf, right_ns, row0, gutter_end, {
            end_row = row0,
            end_col = sign_end,
            hl_group = row.meta.sign_hl,
            priority = 85,
          })
        end
        if is_pr_diff and row.meta.path then
          local fpath = row.meta.path
          if not diff_by_file[fpath] then
            diff_by_file[fpath] = {}
            diff_file_order[#diff_file_order + 1] = fpath
          end
          local entries = diff_by_file[fpath]
          entries[#entries + 1] = {
            l0 = row0,
            col_offset = sign_end,
            code = row.meta.raw_code or "",
            kind = row.meta.diff_kind or "ctx",
          }
        end
      elseif row.chunks then
        float.render_line_chunks(ui.right_buf, right_ns, row0, row.chunks, {
          line_hl_group = row.hl,
          hl_eol = true,
          priority = 80,
        })
      elseif row.hl then
        vim.api.nvim_buf_set_extmark(ui.right_buf, right_ns, row0, 0, {
          line_hl_group = row.hl,
          hl_eol = true,
          priority = 60,
        })
      end
    end
    if has_sb then
      local glyph = (thumb_s and v >= thumb_s and v <= thumb_e) and "┃" or "│"
      local shl = (thumb_s and v >= thumb_s and v <= thumb_e) and "CharmScrollThumb" or "CharmScrollTrack"
      vim.api.nvim_buf_set_extmark(ui.right_buf, right_ns, row0, 0, {
        virt_text = { { glyph, shl } },
        virt_text_win_col = width - 1,
        priority = 95,
      })
    end
  end

  if is_pr_diff and #diff_file_order > 0 then
    local ok_c, crayon = pcall(require, "charm.lang.crayon")
    if ok_c and type(crayon.apply_diff_highlights) == "function" then
      local target_buf = ui.right_buf
      local guard = function()
        return is_open() and ui.right_buf == target_buf and ui.tab == "prs" and ui.pr_subtab == "diff"
      end
      for _, file_path in ipairs(diff_file_order) do
        crayon.apply_diff_highlights(target_buf, diff_crayon_ns, file_path, diff_by_file[file_path], {
          priority = 165,
          guard = guard,
        })
      end
    end
  end

  -- Footer hints
  float.render_line_chunks(
    ui.right_buf,
    right_ns,
    height - 1,
    float.hints(right_hints(), width),
    { priority = 100 }
  )

  -- Keep real cursor aligned with right_cursor so Visual mode works naturally!
  local cur_screen_row = body_start_row0 + (ui.right_cursor - ui.right_scroll) + 1
  cur_screen_row = math.max(body_start_row0 + 1, math.min(height - 2, cur_screen_row))
  pcall(vim.api.nvim_win_set_cursor, ui.right_win, { cur_screen_row, 0 })
end

local function refresh_right()
  build_right_rows()
  render_right()
end

-- Sync ui.right_cursor from real window cursor (for visual mode & cursor motions)
local function right_row_at_win_line(win_line)
  local has_subtabs = (ui.tab == "prs" or ui.tab == "ci")
  local body_start = has_subtabs and 3 or 2 -- 1-based buffer line
  local v = win_line - body_start + 1
  if v < 1 then
    return nil
  end
  local idx = ui.right_scroll + v - 1
  if idx >= 1 and idx <= #ui.right_rows then
    return idx, ui.right_rows[idx]
  end
  return nil
end

local function scroll_right(delta)
  if not is_open() then
    return
  end
  local total = #ui.right_rows
  if total == 0 then
    return
  end
  ui.right_cursor = math.max(1, math.min(total, ui.right_cursor + delta))
  render_right()
end

-- Multiline Crush Comment Composer float
local function open_composer(opts, on_submit)
  opts = opts or {}
  local title = opts.title or "Comment"
  local allow_pending = opts.allow_pending == true
  local width = math.max(56, math.min(86, vim.o.columns - 10))
  local height = math.max(10, math.min(18, vim.o.lines - 10))
  local hints = allow_pending
      and {
        { "C-s", "add to pending" },
        { "C-CR", "post now" },
        { "esc", "cancel" },
      }
    or {
      { "C-s / C-CR", "submit" },
      { "esc", "cancel" },
    }

  local buf, win = float.open({
    title = title,
    title_info = opts.subtitle or "",
    hints = hints,
    lines = opts.default_lines or { "" },
    width = width,
    height = height,
    enter = true,
    modifiable = true,
    wrap = true,
    scrim = true,
    border = "rounded",
    filetype = "markdown",
    zindex = 75,
  })
  if not buf or not win then
    return
  end

  vim.bo[buf].modifiable = true
  local done = false

  local function finish(mode)
    if done then
      return
    end
    done = true
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local body = vim.trim(table.concat(lines, "\n"))
    if vim.fn.mode():match("^[iR]") then
      vim.cmd("stopinsert")
    end
    float.close(win)
    if mode and body ~= "" then
      vim.schedule(function()
        on_submit(body, mode)
      end)
    else
      vim.schedule(function()
        focus_pane(ui.active_pane)
      end)
    end
  end

  local kopts = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set({ "n", "i" }, "<C-s>", function()
    finish(allow_pending and "pending" or "now")
  end, kopts)
  vim.keymap.set({ "n", "i" }, "<C-CR>", function()
    finish("now")
  end, kopts)
  vim.keymap.set("n", "<Esc>", function()
    finish(nil)
  end, kopts)
  vim.keymap.set("n", "q", function()
    finish(nil)
  end, kopts)
  vim.keymap.set({ "n", "i" }, "<C-c>", function()
    finish(nil)
  end, kopts)
  vim.cmd("startinsert")
end

-- Picker helper using charm.ui.picker or vim.ui.select
local function pick_choice(title, choices, on_pick)
  local items = {}
  for _, c in ipairs(choices) do
    items[#items + 1] = {
      label = c.label,
      text = c.label,
      value = c.value,
    }
  end
  local ok, picker = pcall(require, "charm.ui.picker")
  if ok and type(picker.open) == "function" then
    local picked = false
    picker.open({
      title = title,
      items = items,
      on_select = function(item)
        if picked then
          return
        end
        picked = true
        if item then
          on_pick(item.value)
        end
      end,
      on_close = function(res)
        if not picked and res and res.item then
          picked = true
          on_pick(res.item.value)
        elseif not picked then
          focus_pane(ui.active_pane)
        end
      end,
    })
  else
    vim.ui.select(choices, {
      prompt = title,
      format_item = function(c)
        return c.label
      end,
    }, function(c)
      if c then
        on_pick(c.value)
      else
        focus_pane(ui.active_pane)
      end
    end)
  end
end

-- Load detail for currently selected item
load_detail = function()
  if not is_open() then
    return
  end
  ui.detail_seq = ui.detail_seq + 1
  local seq = ui.detail_seq
  local item = current_item()
  local gh = api()

  ui.right_scroll = 1
  ui.right_cursor = 1
  ui.detail_data = nil
  ui.pr_files = nil
  ui.pr_threads = nil
  ui.pr_checks = nil
  ui.pr_diff_raw = nil
  ui.pr_diff_files = nil
  ui.pr_diff_err = nil
  ui.ci_jobs = nil
  ui.ci_selected_job = nil
  ui.ci_logs_lines = nil
  ui.ci_failed_lines = nil

  if not item then
    ui.detail_title = "GitHub"
    ui.detail_badge = ""
    ui.detail_loading = false
    refresh_right()
    return
  end

  if ui.tab == "overview" then
    ui.detail_title = item.label or "Overview"
    ui.detail_badge = ui.repo and (ui.repo.full_name or ui.repo.nameWithOwner or "") or ""
    ui.detail_loading = false
    refresh_right()
    return
  end

  if not gh then
    ui.detail_title = "gh_api unavailable"
    ui.detail_badge = ""
    ui.detail_loading = false
    refresh_right()
    return
  end

  -- Seed immediate preview from list item so the right pane is NEVER blank
  ui.detail_data = item

  if ui.tab == "prs" then
    local num = item.number
    ui.detail_title = "PR #" .. tostring(num) .. " " .. util.truncate(item.title or "", 44)
    ui.detail_badge = tostring(item.state or "OPEN"):upper()
    if type(item.statusCheckRollup) == "table" then
      local rollup = item.statusCheckRollup
      ui.pr_checks = (rollup.contexts and rollup.contexts.nodes) or rollup
    end

    local in_sync = true
    local pending_calls = 3
    ui.detail_loading = true

    local function done_one()
      pending_calls = pending_calls - 1
      if seq ~= ui.detail_seq or not is_open() then
        return
      end
      if pending_calls <= 0 then
        ui.detail_loading = false
      end
      if not in_sync then
        render_left()
        refresh_right()
      end
    end

    gh.pr_detail(num, function(err, data)
      if seq == ui.detail_seq and not err and data then
        ui.detail_data = data
        ui.pr_threads = data.threads or {}
      end
      done_one()
    end)

    gh.pr_diff(num, function(err, diff)
      if seq == ui.detail_seq then
        if err then
          ui.pr_diff_err = err
        elseif diff then
          ui.pr_diff_raw = type(diff) == "table" and diff.raw or diff
          if type(diff) == "table" and type(diff.files) == "table" and #diff.files > 0 then
            -- Normalize gh_api.parse_diff lines so every diff line has `.line` for commenting
            for _, f in ipairs(diff.files) do
              for _, dl in ipairs(f.lines or {}) do
                if not dl.line then
                  dl.line = dl.side == "LEFT" and dl.old_line or dl.new_line
                end
              end
            end
            ui.pr_diff_files = diff.files
          end
        end
      end
      done_one()
    end)

    gh.pr_checks(num, function(err, checks)
      if seq == ui.detail_seq and not err and type(checks) == "table" then
        ui.pr_checks = checks
      end
      done_one()
    end)

    in_sync = false
    if ui.detail_loading then
      start_spinner()
    end
    render_left()
    refresh_right()
  elseif ui.tab == "ci" then
    local run_id = item.databaseId or item.id
    ui.detail_title = (item.workflowName or item.name or "Run") .. " #" .. tostring(run_id)
    ui.detail_badge = tostring(item.conclusion or item.status or "")
    local in_sync = true
    ui.detail_loading = true
    gh.run_detail(run_id, function(err, data)
      if seq ~= ui.detail_seq or not is_open() then
        return
      end
      ui.detail_data = (not err and data) or item
      ui.ci_jobs = (data and data.jobs) or {}
      ui.detail_loading = false
      if not in_sync then
        render_left()
        refresh_right()
      end
    end)
    in_sync = false
    if ui.detail_loading then
      start_spinner()
    end
    render_left()
    refresh_right()
  elseif ui.tab == "issues" then
    local num = item.number
    ui.detail_title = "Issue #" .. tostring(num) .. " " .. util.truncate(item.title or "", 44)
    ui.detail_badge = tostring(item.state or "OPEN"):upper()
    local in_sync = true
    ui.detail_loading = true
    gh.issue_detail(num, function(err, data)
      if seq ~= ui.detail_seq or not is_open() then
        return
      end
      ui.detail_data = (not err and data) or item
      ui.detail_loading = false
      if not in_sync then
        render_left()
        refresh_right()
      end
    end)
    in_sync = false
    if ui.detail_loading then
      start_spinner()
    end
    render_left()
    refresh_right()
  elseif ui.tab == "discussions" then
    local num = item.number
    ui.detail_title = "Discussion #" .. tostring(num) .. " " .. util.truncate(item.title or "", 40)
    ui.detail_badge = type(item.category) == "table" and (item.category.name or "") or tostring(item.category or "")
    local in_sync = true
    ui.detail_loading = true
    gh.discussion_detail(num, function(err, data)
      if seq ~= ui.detail_seq or not is_open() then
        return
      end
      ui.detail_data = (not err and data) or item
      ui.detail_loading = false
      if not in_sync then
        render_left()
        refresh_right()
      end
    end)
    in_sync = false
    if ui.detail_loading then
      start_spinner()
    end
    render_left()
    refresh_right()
  end
end

local function overview_items_for(repo)
  local full = repo and (repo.full_name or repo.nameWithOwner or "") or ""
  return {
    { id = "repo", icon = "󰳐", label = "Repository", badge = full, hl = "CharmPrimary" },
    { id = "prs", icon = "", label = "Pull Requests", badge = "tab 2", hl = "CharmSuccess" },
    { id = "ci", icon = "󰙨", label = "CI Actions", badge = "tab 3", hl = "CharmWarn" },
    { id = "issues", icon = "", label = "Issues", badge = "tab 4", hl = "CharmSecondary" },
    { id = "discussions", icon = "󰭹", label = "Discussions", badge = "tab 5", hl = "CharmAccent" },
    { id = "readme", icon = "󰂺", label = "README", badge = "docs", hl = "CharmInfo" },
  }
end

local function filter_ci_runs(runs, flt)
  local list = type(runs) == "table" and runs or {}
  if flt == "all" then
    return list
  end
  local filtered = {}
  for _, r in ipairs(list) do
    if tostring(r.status or ""):lower() == flt or tostring(r.conclusion or ""):lower() == flt then
      filtered[#filtered + 1] = r
    end
  end
  return filtered
end

-- Load list for current tab (supports stale-while-revalidate & force-refresh)
load_tab = function(keep_idx, force)
  if not is_open() then
    return
  end
  if not keep_idx then
    ui.idx = 1
    ui.scroll = 1
  end
  local tab = ui.tab
  local gh = api()
  if not gh then
    ui.loading = false
    ui.items = {}
    render_left()
    refresh_right()
    notify("charm.tools.gh_api not available", "warn")
    return
  end

  if force == true and gh.invalidate then
    gh.invalidate()
  end

  local fetch_opts = force == true and { force = true } or nil

  if tab == "overview" then
    local cached_repo, repo_fresh = nil, false
    if not force and gh.get_cached then
      cached_repo, repo_fresh = gh.get_cached("repo_info", nil, nil, true)
    end
    if cached_repo then
      ui.repo = cached_repo
      ui.items = overview_items_for(ui.repo)
      ui.loading = not repo_fresh
      render_left()
      load_detail()
    else
      if not ui.repo and gh.quick_repo then
        local quick = gh.quick_repo()
        if quick then
          ui.repo = quick
        end
      end
      ui.items = overview_items_for(ui.repo)
      ui.loading = true
      start_spinner()
      render_left()
      load_detail()
    end

    if not repo_fresh then
      gh.repo_info(function(err, data)
        if not is_open() or ui.tab ~= "overview" then
          return
        end
        ui.loading = false
        if data then
          ui.repo = data
        elseif err then
          notify("GitHub: " .. tostring(err), "warn")
        end
        ui.items = overview_items_for(ui.repo)
        render_left()
        load_detail()
      end, fetch_opts)
    end

    if force or not ui.readme then
      gh.readme(function(err, md)
        if not err and type(md) == "string" and md ~= "" then
          ui.readme = md
          if is_open() and ui.tab == "overview" then
            refresh_right()
          end
        end
      end, fetch_opts)
    end
  elseif tab == "prs" then
    local flt = ui.filters.prs or "open"
    local cached, is_fresh = nil, false
    if not force and gh.get_cached then
      cached, is_fresh = gh.get_cached("list_prs", flt, nil, true)
    end
    if cached then
      ui.items = type(cached) == "table" and cached or {}
      ui.idx = math.max(1, math.min(math.max(1, #ui.items), ui.idx))
      ui.loading = not is_fresh
      if ui.loading then
        start_spinner()
      end
      render_left()
      load_detail()
      if is_fresh then
        return
      end
    else
      ui.loading = true
      start_spinner()
      render_left()
    end

    gh.list_prs(flt, function(err, data)
      if not is_open() or ui.tab ~= "prs" then
        return
      end
      ui.loading = false
      if err then
        notify("PRs: " .. tostring(err), "fail")
        if not cached then
          ui.items = {}
        end
      else
        ui.items = type(data) == "table" and data or {}
      end
      ui.idx = math.max(1, math.min(math.max(1, #ui.items), ui.idx))
      render_left()
      load_detail()
    end, fetch_opts)
  elseif tab == "ci" then
    local flt = ui.filters.ci or "all"
    local cached, is_fresh = nil, false
    if not force and gh.get_cached then
      cached, is_fresh = gh.get_cached("list_runs", nil, nil, true)
    end
    if cached then
      ui.items = filter_ci_runs(cached, flt)
      ui.idx = math.max(1, math.min(math.max(1, #ui.items), ui.idx))
      ui.loading = not is_fresh
      if ui.loading then
        start_spinner()
      end
      render_left()
      load_detail()
      if is_fresh then
        return
      end
    else
      ui.loading = true
      start_spinner()
      render_left()
    end

    gh.list_runs(function(err, data)
      if not is_open() or ui.tab ~= "ci" then
        return
      end
      ui.loading = false
      if err then
        notify("CI: " .. tostring(err), "fail")
        if not cached then
          ui.items = {}
        end
      else
        ui.items = filter_ci_runs(data, flt)
      end
      ui.idx = math.max(1, math.min(math.max(1, #ui.items), ui.idx))
      render_left()
      load_detail()
    end, fetch_opts)
  elseif tab == "issues" then
    local flt = ui.filters.issues or "open"
    local cached, is_fresh = nil, false
    if not force and gh.get_cached then
      cached, is_fresh = gh.get_cached("list_issues", flt, nil, true)
    end
    if cached then
      ui.items = type(cached) == "table" and cached or {}
      ui.idx = math.max(1, math.min(math.max(1, #ui.items), ui.idx))
      ui.loading = not is_fresh
      if ui.loading then
        start_spinner()
      end
      render_left()
      load_detail()
      if is_fresh then
        return
      end
    else
      ui.loading = true
      start_spinner()
      render_left()
    end

    gh.list_issues(flt, function(err, data)
      if not is_open() or ui.tab ~= "issues" then
        return
      end
      ui.loading = false
      if err then
        notify("Issues: " .. tostring(err), "fail")
        if not cached then
          ui.items = {}
        end
      else
        ui.items = type(data) == "table" and data or {}
      end
      ui.idx = math.max(1, math.min(math.max(1, #ui.items), ui.idx))
      render_left()
      load_detail()
    end, fetch_opts)
  elseif tab == "discussions" then
    local cached, is_fresh = nil, false
    if not force and gh.get_cached then
      cached, is_fresh = gh.get_cached("list_discussions", nil, nil, true)
    end
    if cached then
      ui.discussion_categories = (cached and cached.categories) or {}
      ui.items = (cached and cached.items) or {}
      ui.idx = math.max(1, math.min(math.max(1, #ui.items), ui.idx))
      ui.loading = not is_fresh
      if ui.loading then
        start_spinner()
      end
      render_left()
      load_detail()
      if is_fresh then
        return
      end
    else
      ui.loading = true
      start_spinner()
      render_left()
    end

    gh.list_discussions(function(err, res)
      if not is_open() or ui.tab ~= "discussions" then
        return
      end
      ui.loading = false
      if err then
        notify("Discussions: " .. tostring(err), "fail")
        if not cached then
          ui.items = {}
        end
      else
        ui.discussion_categories = (res and res.categories) or {}
        ui.items = (res and res.items) or {}
      end
      ui.idx = math.max(1, math.min(math.max(1, #ui.items), ui.idx))
      render_left()
      load_detail()
    end, fetch_opts)
  end
end

local function prefetch_all()
  local gh = api()
  if not gh then
    return
  end
  gh.repo_info(function(err, data)
    if not err and data then
      ui.repo = data
      if is_open() and ui.tab == "overview" then
        ui.items = overview_items_for(ui.repo)
        render_left()
        refresh_right()
      end
    end
  end)
  gh.list_prs("open", function() end)
  gh.list_runs(function() end)
  gh.list_issues("open", function() end)
end

local function switch_tab(id)
  stop_timer("hover_timer")
  ui.tab = id
  ui.hover_tab = nil
  ui.hover_subtab = nil
  ui.items = {}
  ui.idx = 1
  ui.scroll = 1
  ui.detail_data = nil
  load_tab(false)
end

local function switch_subtab(id)
  if ui.tab == "prs" then
    ui.pr_subtab = id
    ui.right_scroll = 1
    ui.right_cursor = 1
    refresh_right()
  elseif ui.tab == "ci" then
    ui.ci_subtab = id
    ui.right_scroll = 1
    ui.right_cursor = 1
    if id == "failed" and not ui.ci_failed_lines then
      local run = current_item()
      local gh = api()
      if run and gh then
        ui.detail_loading = true
        start_spinner()
        refresh_right()
        local job_id = ui.ci_selected_job and ui.ci_selected_job.id or nil
        gh.job_logs(run.databaseId or run.id, job_id, true, function(err, lines)
          if not is_open() then
            return
          end
          ui.detail_loading = false
          ui.ci_failed_lines = (not err and type(lines) == "table") and lines
            or { err and ("Failed: " .. tostring(err)) or "(no failed logs)" }
          refresh_right()
        end)
        return
      end
    end
    refresh_right()
  end
end

-- === Interactive Actions ===

local function open_job_logs(job_id, job_name, run_id)
  local gh = api()
  local cur = current_item()
  local rid = run_id or (ui.detail_data and (ui.detail_data.databaseId or ui.detail_data.id)) or (cur and (cur.databaseId or cur.id))
  if not gh or (not job_id and not rid) then
    notify("no job or run id available for logs", "warn")
    return
  end
  ui.ci_selected_job = { id = job_id, name = job_name or ("Job " .. tostring(job_id or rid)) }
  ui.ci_logs_lines = nil
  ui.ci_subtab = "logs"
  ui.detail_loading = true
  start_spinner()
  refresh_right()

  gh.job_logs(rid, job_id, false, function(err, lines)
    if not is_open() then
      return
    end
    ui.detail_loading = false
    if err then
      ui.ci_logs_lines = { "Failed to load logs: " .. tostring(err) }
    else
      ui.ci_logs_lines = type(lines) == "table" and lines or { "(empty logs)" }
    end
    ui.right_scroll = 1
    ui.right_cursor = 1
    render_left()
    refresh_right()
  end)
end

-- Comment action (Normal mode or Visual range in PR diff, or Conversation / Issue / Discussion)
local function action_comment(is_visual)
  local gh = api()
  local item = current_item()
  if not gh or not item then
    return
  end

  if ui.tab == "prs" and ui.pr_subtab == "diff" then
    local start_meta, end_meta
    if is_visual then
      local l1 = vim.fn.line("v")
      local l2 = vim.fn.line(".")
      if l1 > l2 then
        l1, l2 = l2, l1
      end
      -- Exit visual mode cleanly
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
      local _, r1 = right_row_at_win_line(l1)
      local _, r2 = right_row_at_win_line(l2)
      if r1 and r1.meta and r1.meta.kind == "diff_line" and r2 and r2.meta and r2.meta.kind == "diff_line" and r1.meta.path == r2.meta.path then
        start_meta = r1.meta
        end_meta = r2.meta
      else
        notify("select diff lines within the same file to comment", "warn")
        return
      end
    else
      local row = ui.right_rows[ui.right_cursor]
      if not row or not row.meta or row.meta.kind ~= "diff_line" then
        notify("move cursor to a diff line to comment", "warn")
        return
      end
      end_meta = row.meta
    end

    local pr_num = item.number
    local is_multi = start_meta and (start_meta.line ~= end_meta.line or start_meta.side ~= end_meta.side)
    local range_str = is_multi
        and (tostring(start_meta.line) .. ".." .. tostring(end_meta.line))
      or tostring(end_meta.line)
    open_composer({
      title = string.format("Comment %s:%s (%s)", util.truncate(end_meta.path, 34), range_str, end_meta.side),
      subtitle = is_multi and "multi-line review" or "line review",
      allow_pending = true,
    }, function(body, mode)
      local comment_spec = {
        path = end_meta.path,
        line = end_meta.line,
        side = end_meta.side,
        start_line = is_multi and start_meta.line or nil,
        start_side = is_multi and start_meta.side or nil,
        body = body,
      }
      if mode == "pending" then
        local list = pending_for(pr_num)
        list[#list + 1] = comment_spec
        notify("added to pending review (" .. #list .. " queued)", "okay")
        render_left()
        refresh_right()
        focus_pane("right")
      else
        notify("posting line comment…", "info")
        local commit_id = (ui.detail_data and ui.detail_data.headRefOid) or ""
        comment_spec.commit_id = commit_id
        gh.pr_single_line_comment(pr_num, comment_spec, function(err)
          if err then
            notify("comment failed: " .. tostring(err), "fail")
          else
            notify("posted review comment", "okay")
            load_detail()
          end
        end)
      end
    end)
  elseif ui.tab == "prs" then
    open_composer({ title = "Comment on PR #" .. tostring(item.number) }, function(body)
      gh.pr_comment(item.number, body, function(err)
        if err then
          notify("comment failed: " .. tostring(err), "fail")
        else
          notify("comment posted", "okay")
          load_detail()
        end
      end)
    end)
  elseif ui.tab == "issues" then
    open_composer({ title = "Comment on Issue #" .. tostring(item.number) }, function(body)
      gh.issue_comment(item.number, body, function(err)
        if err then
          notify("comment failed: " .. tostring(err), "fail")
        else
          notify("comment posted", "okay")
          load_detail()
        end
      end)
    end)
  elseif ui.tab == "discussions" then
    open_composer({ title = "Comment on Discussion #" .. tostring(item.number) }, function(body)
      local disc = ui.detail_data or item
      gh.discussion_comment(disc.id, body, nil, function(err)
        if err then
          notify("comment failed: " .. tostring(err), "fail")
        else
          notify("comment posted", "okay")
          load_detail()
        end
      end)
    end)
  end
end

-- Submit Pending Review (Approve / Request Changes / Comment)
local function action_submit_review()
  local gh = api()
  local item = current_item()
  if not gh or ui.tab ~= "prs" or not item then
    return
  end
  local pr_num = item.number
  local pending = pending_for(pr_num)
  pick_choice("Submit Review for PR #" .. tostring(pr_num) .. " (" .. #pending .. " pending)", {
    { label = "✓ Approve", value = "APPROVE" },
    { label = "✗ Request Changes", value = "REQUEST_CHANGES" },
    { label = "💬 Comment", value = "COMMENT" },
  }, function(event)
    open_composer({
      title = "Review Summary (" .. event .. ")",
      subtitle = #pending > 0 and (#pending .. " inline comments attached") or "optional summary",
    }, function(body)
      notify("submitting review…", "info")
      gh.pr_submit_review(pr_num, {
        event = event,
        body = body,
        commit_id = ui.detail_data and ui.detail_data.headRefOid or nil,
        comments = pending,
      }, function(err)
        if err then
          notify("review failed: " .. tostring(err), "fail")
          return
        end
        ui.pending_reviews[pr_num] = {}
        notify("review submitted (" .. event .. ")!", "okay")
        render_left()
        load_detail()
      end)
    end)
  end)
end

-- Reply to thread (PR diff thread or Discussion comment)
local function action_reply()
  local gh = api()
  local item = current_item()
  local row = ui.right_rows[ui.right_cursor]
  if not gh or not item or not row or not row.meta then
    notify("move cursor onto a thread/comment to reply", "warn")
    return
  end
  if ui.tab == "prs" and row.meta.kind == "thread" then
    local cid = row.meta.comment_id
    if not cid then
      notify("cannot reply to this thread (missing comment ID)", "warn")
      return
    end
    open_composer({ title = "Reply to Review Thread" }, function(body)
      gh.pr_reply_comment(item.number, cid, body, function(err)
        if err then
          notify("reply failed: " .. tostring(err), "fail")
        else
          notify("replied to thread", "okay")
          load_detail()
        end
      end)
    end)
  elseif ui.tab == "discussions" and row.meta.kind == "disc_comment" then
    open_composer({ title = "Reply to Discussion Comment" }, function(body)
      gh.discussion_comment(row.meta.discussion_id, body, row.meta.comment_id, function(err)
        if err then
          notify("reply failed: " .. tostring(err), "fail")
        else
          notify("reply posted", "okay")
          load_detail()
        end
      end)
    end)
  else
    notify("move cursor onto a thread or discussion comment to reply", "warn")
  end
end

-- Resolve/unresolve PR review thread
local function action_resolve_thread()
  local gh = api()
  local row = ui.right_rows[ui.right_cursor]
  if not gh or ui.tab ~= "prs" or not row or not row.meta or row.meta.kind ~= "thread" then
    notify("move cursor onto a review thread to resolve/unresolve", "warn")
    return
  end
  local want_resolve = not row.meta.resolved
  gh.pr_resolve_thread(row.meta.thread_id, want_resolve, function(err)
    if err then
      notify("resolve failed: " .. tostring(err), "fail")
    else
      notify(want_resolve and "thread resolved" or "thread unresolved", "okay")
      load_detail()
    end
  end)
end

-- Remove a pending review comment
local function action_delete_pending()
  local row = ui.right_rows[ui.right_cursor]
  if not row or not row.meta or row.meta.kind ~= "pending" then
    return
  end
  local list = pending_for(row.meta.pr_num)
  if list[row.meta.pending_idx] then
    table.remove(list, row.meta.pending_idx)
    notify("removed pending comment", "info")
    render_left()
    refresh_right()
  end
end

-- Merge PR picker
local function action_merge_pr()
  local gh = api()
  local item = current_item()
  if not gh or ui.tab ~= "prs" or not item then
    return
  end
  pick_choice("Merge PR #" .. tostring(item.number), {
    { label = "Squash and merge", value = "squash" },
    { label = "Create a merge commit", value = "merge" },
    { label = "Rebase and merge", value = "rebase" },
  }, function(method)
    notify("merging PR #" .. tostring(item.number) .. " (" .. method .. ")…", "info")
    gh.pr_merge(item.number, method, function(err)
      if err then
        notify("merge failed: " .. tostring(err), "fail")
      else
        notify("merged PR #" .. tostring(item.number) .. "!", "okay")
        load_tab(false)
      end
    end)
  end)
end

-- Checkout PR locally
local function action_checkout_pr()
  local gh = api()
  local item = current_item()
  if not gh or ui.tab ~= "prs" or not item then
    return
  end
  notify("checking out PR #" .. tostring(item.number) .. "…", "info")
  gh.pr_checkout(item.number, function(err)
    if err then
      notify("checkout failed: " .. tostring(err), "fail")
    else
      pcall(vim.cmd, "checktime")
      notify("checked out PR #" .. tostring(item.number), "okay")
    end
  end)
end

-- Close / Reopen PR or Issue, or Cancel CI Run
local function action_close_or_cancel()
  local gh = api()
  local item = current_item()
  if not gh or not item then
    return
  end
  if ui.tab == "prs" then
    local is_open_st = tostring(item.state or "OPEN"):upper() == "OPEN"
    gh.pr_toggle_state(item.number, is_open_st, function(err)
      if err then
        notify("failed: " .. tostring(err), "fail")
      else
        notify((is_open_st and "closed" or "reopened") .. " PR #" .. tostring(item.number), "okay")
        load_tab(true)
      end
    end)
  elseif ui.tab == "issues" then
    local is_open_st = tostring(item.state or "OPEN"):upper() == "OPEN"
    gh.issue_toggle_state(item.number, is_open_st, function(err)
      if err then
        notify("failed: " .. tostring(err), "fail")
      else
        notify((is_open_st and "closed" or "reopened") .. " Issue #" .. tostring(item.number), "okay")
        load_tab(true)
      end
    end)
  elseif ui.tab == "ci" then
    gh.run_cancel(item.databaseId or item.id, function(err)
      if err then
        notify("cancel failed: " .. tostring(err), "fail")
      else
        notify("cancelled workflow run", "okay")
        load_tab(true)
      end
    end)
  end
end

-- Re-run CI jobs
local function action_rerun_ci(failed_only)
  local gh = api()
  local item = current_item()
  if not gh or ui.tab ~= "ci" or not item then
    return
  end
  gh.run_rerun(item.databaseId or item.id, failed_only == true, function(err)
    if err then
      notify("rerun failed: " .. tostring(err), "fail")
    else
      notify(failed_only and "re-running failed jobs…" or "re-running workflow…", "okay")
      load_tab(true)
    end
  end)
end

-- Create new PR / Issue / Discussion
local function action_create_new()
  local gh = api()
  if not gh then
    return
  end
  local input = require("charm.ui.input")
  if ui.tab == "prs" then
    input.ask({ prompt = "New PR Title" }, function(title)
      if not title or vim.trim(title) == "" then
        focus_pane(ui.active_pane)
        return
      end
      open_composer({ title = "PR Body: " .. util.truncate(title, 40) }, function(body)
        gh.pr_create({ title = title, body = body }, function(err)
          if err then
            notify("create PR failed: " .. tostring(err), "fail")
          else
            notify("created PR!", "okay")
            load_tab(false)
          end
        end)
      end)
    end)
  elseif ui.tab == "issues" then
    input.ask({ prompt = "New Issue Title" }, function(title)
      if not title or vim.trim(title) == "" then
        focus_pane(ui.active_pane)
        return
      end
      open_composer({ title = "Issue Body: " .. util.truncate(title, 40) }, function(body)
        gh.issue_create({ title = title, body = body }, function(err)
          if err then
            notify("create issue failed: " .. tostring(err), "fail")
          else
            notify("created issue!", "okay")
            load_tab(false)
          end
        end)
      end)
    end)
  elseif ui.tab == "discussions" then
    local function prompt_disc(cat_id)
      local repo_id = ui.repo and ui.repo.id
      if not repo_id then
        gh.repo_info(function(e, info)
          if e or not info or not info.id then
            notify("cannot determine repository ID", "fail")
            return
          end
          ui.repo = info
          prompt_disc(cat_id)
        end)
        return
      end
      input.ask({ prompt = "New Discussion Title" }, function(title)
        if not title or vim.trim(title) == "" then
          focus_pane(ui.active_pane)
          return
        end
        open_composer({ title = "Discussion Body: " .. util.truncate(title, 36) }, function(body)
          gh.discussion_create(repo_id, cat_id, title, body, function(err)
            if err then
              notify("create discussion failed: " .. tostring(err), "fail")
            else
              notify("created discussion!", "okay")
              load_tab(false)
            end
          end)
        end)
      end)
    end
    local cats = ui.discussion_categories or {}
    if #cats > 0 then
      local choices = {}
      for _, c in ipairs(cats) do
        choices[#choices + 1] = { label = (c.emoji and c.emoji ~= "" and (c.emoji .. " ") or "") .. (c.name or "General"), value = c.id }
      end
      pick_choice("Discussion Category", choices, prompt_disc)
    else
      notify("no discussion categories available", "warn")
    end
  end
end

local function action_open_web()
  local item = ui.detail_data or current_item()
  local url = (item and (item.url or item.html_url)) or (ui.repo and ui.repo.url)
  open_url(url)
end

local function cycle_filter()
  local list = FILTER_CYCLES[ui.tab] or { "all" }
  if #list <= 1 then
    return
  end
  local cur = ui.filters[ui.tab] or list[1]
  local next_val = list[1]
  for i, v in ipairs(list) do
    if v == cur then
      next_val = list[(i % #list) + 1]
      break
    end
  end
  ui.filters[ui.tab] = next_val
  notify("filter: " .. next_val, "info")
  load_tab(false)
end

-- === Interactive Clickable Hover Cards ===

local hover_card = {
  win = nil,
  buf = nil,
  key = nil,
  target = nil,
  anchor = nil,
  buttons = {}, -- { { start_col, end_col, row, label, action } }
  hover_btn_idx = nil,
  close_timer = nil,
  open_timer = nil,
  pending_key = nil,
}

local function stop_hc_timer(field)
  local t = hover_card[field]
  if t then
    pcall(t.stop, t)
    if not t:is_closing() then
      pcall(t.close, t)
    end
    hover_card[field] = nil
  end
end

local function hover_card_open()
  return hover_card.win ~= nil
    and vim.api.nvim_win_is_valid(hover_card.win)
    and hover_card.buf ~= nil
    and vim.api.nvim_buf_is_valid(hover_card.buf)
end

close_hover_card = function()
  stop_hc_timer("open_timer")
  stop_hc_timer("close_timer")
  hover_card.pending_key = nil
  hover_card.key = nil
  hover_card.target = nil
  hover_card.anchor = nil
  hover_card.buttons = {}
  hover_card.hover_btn_idx = nil
  local win = hover_card.win
  hover_card.win = nil
  hover_card.buf = nil
  if win and vim.api.nvim_win_is_valid(win) then
    local was_cur = (vim.api.nvim_get_current_win() == win)
    pcall(vim.api.nvim_win_close, win, true)
    if was_cur and is_open() then
      focus_pane(ui.active_pane)
    end
  end
end

local function schedule_hover_close(delay_ms)
  if not hover_card_open() then
    return
  end
  if hover_card.close_timer then
    return
  end
  local t = vim.uv.new_timer()
  if not t then
    close_hover_card()
    return
  end
  hover_card.close_timer = t
  t:start(delay_ms or 220, 0, vim.schedule_wrap(function()
    if hover_card.close_timer == t then
      stop_hc_timer("close_timer")
    end
    close_hover_card()
  end))
end

local function copy_to_clipboard(text, label)
  pcall(vim.fn.setreg, "+", text)
  pcall(vim.fn.setreg, "\"", text)
  notify("copied " .. (label or text), "okay")
end

local function format_duration(start_iso, end_iso)
  if type(start_iso) ~= "string" or type(end_iso) ~= "string" then
    return ""
  end
  local function parse_iso(s)
    local y, mo, d, h, mi, sec = s:match("(%d+)-(%d+)-(%d+)[T ](%d+):(%d+):(%d+)")
    if not y then
      return nil
    end
    return os.time({
      year = tonumber(y),
      month = tonumber(mo),
      day = tonumber(d),
      hour = tonumber(h),
      min = tonumber(mi),
      sec = tonumber(sec),
    })
  end
  local t1, t2 = parse_iso(start_iso), parse_iso(end_iso)
  if not t1 or not t2 or t2 < t1 then
    return ""
  end
  local diff = t2 - t1
  if diff < 60 then
    return diff .. "s"
  elseif diff < 3600 then
    return string.format("%dm %ds", math.floor(diff / 60), diff % 60)
  end
  return string.format("%dh %dm", math.floor(diff / 3600), math.floor((diff % 3600) / 60))
end

-- Build hover card lines (chunk lists) and button definitions for a target.
local function build_hover_card_model(target)
  local card_w = 54
  local lines = {} -- each: { chunks = { { text, hl }, ... } }
  local buttons = {} -- each: { label = string, action = fn }

  local function add_chunks(chunks)
    lines[#lines + 1] = { chunks = chunks }
  end

  local function add_text(text, hl)
    add_chunks({ { " " .. text, hl or "CharmDim" } })
  end

  local function push_buttons(btn_defs)
    if #btn_defs == 0 then
      return
    end
    add_chunks({ { "", "CharmFloat" } })
    local row_idx = #lines + 1 -- 1-based buffer row
    local chunks = { { " ", "CharmFloat" } }
    local col = 2 -- 1-based display col
    for i, b in ipairs(btn_defs) do
      if i > 1 then
        chunks[#chunks + 1] = { " ", "CharmFloat" }
        col = col + 1
      end
      local lbl = "[" .. b.label .. "]"
      local w = util.display_width(lbl)
      local btn_i = #buttons + 1
      local hl = (hover_card.hover_btn_idx == btn_i) and "CharmGHHoverBtnHot" or "CharmGHHoverBtn"
      chunks[#chunks + 1] = { lbl, hl }
      buttons[btn_i] = {
        row = row_idx,
        start_col = col,
        end_col = col + w - 1,
        label = b.label,
        action = b.action,
      }
      col = col + w
    end
    add_chunks(chunks)
  end

  if target.kind == "author" then
    local login = target.login or "ghost"
    local gh = api()
    local profile = gh and gh.get_cached and gh.get_cached("user_profile", login, nil, true) or nil
    local av_c = avatar_chunk(login, false)
    local hdr = { { " ", "CharmFloat" }, av_c, { " ", "CharmFloat" } }
    if profile and profile.name then
      hdr[#hdr + 1] = { profile.name .. " ", "CharmGlowH1" }
      hdr[#hdr + 1] = { "@" .. login, "CharmSecondary" }
    else
      hdr[#hdr + 1] = { "@" .. login, "CharmGlowH1" }
    end
    add_chunks(hdr)

    if profile then
      if profile.bio and profile.bio ~= "" then
        for i, bl in ipairs(wrap_lines(profile.bio, card_w - 3)) do
          if i <= 2 then
            add_text(bl, "CharmDim")
          end
        end
      end
      local details = {}
      if profile.company and profile.company ~= "" then
        details[#details + 1] = "󰢚 " .. profile.company
      end
      if profile.location and profile.location ~= "" then
        details[#details + 1] = "󰍎 " .. profile.location
      end
      if #details > 0 then
        add_text(util.truncate(table.concat(details, "  ·  "), card_w - 3), "CharmFaint")
      end
      add_chunks({
        { " ", "CharmFloat" },
        { tostring(profile.followers or 0), "CharmPrimary" },
        { " followers  ·  ", "CharmFaint" },
        { tostring(profile.public_repos or 0), "CharmInfo" },
        { " repos", "CharmFaint" },
      })
    else
      add_text("Loading GitHub profile…", "CharmFaint")
      if gh and gh.user_profile then
        gh.user_profile(login, function(err)
          if not err and hover_card_open() and hover_card.target and hover_card.target.kind == "author" and hover_card.target.login == login then
            render_hover_card()
          end
        end)
      end
    end

    push_buttons({
      {
        label = "Open Profile",
        action = function()
          local url = (profile and profile.html_url) or ("https://github.com/" .. login)
          open_url(url)
        end,
      },
      {
        label = "Copy @login",
        action = function()
          copy_to_clipboard("@" .. login, "@" .. login)
        end,
      },
      {
        label = "Search PRs/Issues",
        action = function()
          local repo = ui.repo and (ui.repo.nameWithOwner or ui.repo.full_name) or ""
          if repo ~= "" then
            open_url("https://github.com/" .. repo .. "/issues?q=author%3A" .. login)
          else
            notify("author: @" .. login, "info")
          end
        end,
      },
    })
  elseif target.kind == "list_item" then
    local item = target.item
    local tab = target.tab
    local login = author_login(item)
    local av_c = avatar_chunk(login, false)
    local num = "#" .. tostring(item.number or "?")
    local state = tostring(item.state or "OPEN"):upper()
    local badge_hl = state == "MERGED" and "CharmGHMergedPill"
      or (state == "CLOSED" and "CharmError" or "CharmSuccess")
    if tab == "discussions" then
      local answered = item.answered == true or item.isAnswered == true or item.answer ~= nil
      state = answered and "ANSWERED" or "OPEN"
      badge_hl = answered and "CharmSuccess" or "CharmAccent"
    elseif item.isDraft then
      state = "DRAFT"
      badge_hl = "CharmFaint"
    end

    add_chunks({
      { " " .. num .. " ", "CharmPrimary" },
      { util.truncate(item.title or "", card_w - 14), "CharmGlowH1" },
    })
    add_chunks({
      { " [" .. state .. "] ", badge_hl },
      { " ", "CharmFloat" },
      av_c,
      { " @" .. login, "CharmSecondary" },
      { "  " .. rel_time(item.updatedAt or item.createdAt or item.created_at), "CharmFaint" },
    })
    if tab == "prs" and (item.additions or item.deletions) then
      add_chunks({
        { " +" .. tostring(item.additions or 0), "CharmGitAdd" },
        { " / -" .. tostring(item.deletions or 0), "CharmGitDel" },
        item.headRefName and { "  " .. util.truncate(item.headRefName, 26), "CharmInfo" } or { "", "CharmFloat" },
      })
    elseif item.body and vim.trim(item.body) ~= "" then
      local first_line = vim.trim(item.body:gsub("\r", ""):gsub("\n+", " "))
      add_text(util.truncate(first_line, card_w - 3), "CharmDim")
    end

    local target_idx = target.idx
    push_buttons({
      {
        label = "Open Details",
        action = function()
          if target_idx and ui.items[target_idx] then
            ui.idx = target_idx
            render_left()
            load_detail()
          end
          focus_pane("right")
        end,
      },
      {
        label = "Comment",
        action = function()
          if target_idx and ui.items[target_idx] then
            ui.idx = target_idx
            render_left()
          end
          action_comment(false)
        end,
      },
      {
        label = "Open in Browser",
        action = function()
          open_url(item.url or item.html_url)
        end,
      },
    })
  elseif target.kind == "diff_line" then
    local m = target.meta
    local ridx = target.ridx
    local line_lbl = string.format("%s:%s (%s)", util.truncate(m.path or "file", 34), tostring(m.line or "?"), tostring(m.side or "RIGHT"))
    add_chunks({
      { " 󰏫 ", "CharmPrimary" },
      { line_lbl, "CharmGlowH1" },
    })
    if m.raw_code and m.raw_code ~= "" then
      add_text(util.truncate(vim.trim(m.raw_code), card_w - 3), "CharmGlowCode")
    end
    push_buttons({
      {
        label = "+ Comment Line",
        action = function()
          if ridx then
            ui.right_cursor = ridx
            render_right()
          end
          action_comment(false)
        end,
      },
      {
        label = "Submit Review",
        action = function()
          action_submit_review()
        end,
      },
    })
  elseif target.kind == "check" or target.kind == "ci_job" then
    local m = target.meta
    local title = m.job_name or m.name or "CI Check"
    local status = tostring(m.status or "UNKNOWN")
    local g, ghl = ci_icon(status, status)
    add_chunks({
      { " " .. g .. " ", ghl },
      { util.truncate(title, card_w - 6), "CharmGlowH1" },
    })
    local info = { "status: " .. status }
    if m.workflow and m.workflow ~= "" then
      info[#info + 1] = "workflow: " .. util.truncate(m.workflow, 22)
    end
    local dur = format_duration(m.started_at, m.completed_at)
    if dur ~= "" then
      info[#info + 1] = "duration: " .. dur
    elseif m.duration and m.duration ~= "" then
      info[#info + 1] = m.duration
    end
    add_text(util.truncate(table.concat(info, "  ·  "), card_w - 3), "CharmFaint")

    local btns = {}
    if m.kind == "ci_job" and m.run_id then
      btns[#btns + 1] = {
        label = "View Logs",
        action = function()
          open_job_logs(m.job_id, m.job_name, m.run_id)
        end,
      }
      btns[#btns + 1] = {
        label = "Failed Logs",
        action = function()
          ui.ci_selected_job = { id = m.job_id, name = m.job_name or "Job" }
          ui.ci_failed_lines = nil
          switch_subtab("failed")
        end,
      }
      btns[#btns + 1] = {
        label = "Rerun",
        action = function()
          action_rerun_ci(false)
        end,
      }
    end
    btns[#btns + 1] = {
      label = "Open on GitHub",
      action = function()
        local item = ui.detail_data or current_item()
        open_url(m.url or (item and (item.url or item.html_url)))
      end,
    }
    push_buttons(btns)
  elseif target.kind == "thread" then
    local m = target.meta
    local ridx = target.ridx
    local resolved = m.resolved == true
    local hdr = {
      { " Review Thread ", "CharmGlowH1" },
      resolved and { " [RESOLVED] ", "CharmGHResolvedPill" } or { " [OPEN] ", "CharmGHPendingPill" },
    }
    add_chunks(hdr)
    if m.login and m.login ~= "" then
      local av_c = avatar_chunk(m.login, false)
      add_chunks({
        { " ", "CharmFloat" },
        av_c,
        { " @" .. m.login, "CharmSecondary" },
        m.path and { "  " .. util.truncate(m.path .. (m.line and (":" .. tostring(m.line)) or ""), 28), "CharmFaint" } or { "", "CharmFloat" },
      })
    elseif m.path then
      add_text(util.truncate(m.path .. (m.line and (":" .. tostring(m.line)) or ""), card_w - 3), "CharmFaint")
    end

    push_buttons({
      {
        label = "Reply",
        action = function()
          if ridx then
            ui.right_cursor = ridx
            render_right()
          end
          action_reply()
        end,
      },
      {
        label = resolved and "Unresolve" or "Resolve",
        action = function()
          if ridx then
            ui.right_cursor = ridx
            render_right()
          end
          action_resolve_thread()
        end,
      },
    })
  end

  local max_w = 28
  for _, line in ipairs(lines) do
    local w = 0
    for _, c in ipairs(line.chunks) do
      w = w + util.display_width(c[1])
    end
    if w + 2 > max_w then
      max_w = math.min(card_w, w + 2)
    end
  end

  return lines, buttons, max_w
end

local function hover_button_at(row1, col1)
  for i, b in ipairs(hover_card.buttons or {}) do
    if b.row == row1 and col1 >= b.start_col and col1 <= b.end_col then
      return i, b
    end
  end
  return nil, nil
end

local function bind_hover_card_events(buf)
  local o = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set("n", "q", close_hover_card, o)
  vim.keymap.set("n", "<Esc>", close_hover_card, o)
  vim.keymap.set("n", "<MouseMove>", function()
    if not hover_card_open() then
      return
    end
    local pos = vim.fn.getmousepos()
    if not pos then
      return
    end
    if pos.winid == hover_card.win then
      stop_hc_timer("close_timer")
      local idx = hover_button_at(pos.line or 0, pos.wincol or pos.column or 0)
      if idx ~= hover_card.hover_btn_idx then
        hover_card.hover_btn_idx = idx
        render_hover_card()
      end
    else
      if hover_card.hover_btn_idx ~= nil then
        hover_card.hover_btn_idx = nil
        render_hover_card()
      end
      schedule_hover_close(220)
    end
  end, o)

  vim.keymap.set("n", "<LeftMouse>", function()
    if not hover_card_open() then
      return
    end
    local pos = vim.fn.getmousepos()
    if not pos or pos.winid ~= hover_card.win then
      close_hover_card()
      return
    end
    local _, btn = hover_button_at(pos.line or 0, pos.wincol or pos.column or 0)
    if btn and type(btn.action) == "function" then
      local fn = btn.action
      close_hover_card()
      vim.schedule(fn)
    end
  end, o)

  vim.keymap.set("n", "<CR>", function()
    if not hover_card_open() then
      return
    end
    local btn = hover_card.buttons[hover_card.hover_btn_idx or 1]
    if btn and type(btn.action) == "function" then
      local fn = btn.action
      close_hover_card()
      vim.schedule(fn)
    end
  end, o)
end

render_hover_card = function()
  if not hover_card.target or not is_open() then
    return
  end
  local lines, buttons, width = build_hover_card_model(hover_card.target)
  if #lines == 0 then
    close_hover_card()
    return
  end
  hover_card.buttons = buttons
  local height = #lines

  local anchor = hover_card.anchor or { row = 4, col = 4 }
  local max_row = math.max(1, vim.o.lines - height - 3)
  local max_col = math.max(1, vim.o.columns - width - 3)
  local row = math.max(1, math.min(max_row, anchor.row))
  local col = math.max(1, math.min(max_col, anchor.col))

  if not hover_card_open() then
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "charm_github_hover"
    local win = vim.api.nvim_open_win(buf, false, {
      relative = "editor",
      row = row,
      col = col,
      width = width,
      height = height,
      style = "minimal",
      border = "rounded",
      focusable = true,
      zindex = 80,
      noautocmd = true,
    })
    vim.wo[win].winhl = "Normal:CharmFloat,FloatBorder:CharmGHHoverBorder,CursorLine:CharmFloat"
    vim.wo[win].wrap = false
    vim.wo[win].cursorline = false
    hover_card.buf = buf
    hover_card.win = win
    bind_hover_card_events(buf)
  else
    pcall(vim.api.nvim_win_set_config, hover_card.win, {
      relative = "editor",
      row = row,
      col = col,
      width = width,
      height = height,
      zindex = 80,
    })
  end

  local buf = hover_card.buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, blank_lines(height))
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, hover_ns, 0, -1)

  for i, line in ipairs(lines) do
    float.render_line_chunks(buf, hover_ns, i - 1, line.chunks, { priority = 150 })
  end
end

local function open_hover_card(target, anchor, focus_card)
  stop_hc_timer("open_timer")
  stop_hc_timer("close_timer")
  hover_card.pending_key = nil
  hover_card.key = target.key
  hover_card.target = target
  hover_card.anchor = anchor
  hover_card.hover_btn_idx = nil
  render_hover_card()
  if focus_card and hover_card_open() then
    pcall(vim.api.nvim_set_current_win, hover_card.win)
  end
end

local function schedule_hover_card(target, anchor)
  if not target then
    stop_hc_timer("open_timer")
    hover_card.pending_key = nil
    schedule_hover_close(220)
    return
  end
  stop_hc_timer("close_timer")
  if hover_card_open() and hover_card.key == target.key then
    return
  end
  if hover_card.pending_key == target.key and hover_card.open_timer then
    return
  end
  stop_hc_timer("open_timer")
  hover_card.pending_key = target.key
  local t = vim.uv.new_timer()
  if not t then
    open_hover_card(target, anchor, false)
    return
  end
  hover_card.open_timer = t
  t:start(260, 0, vim.schedule_wrap(function()
    if hover_card.open_timer == t then
      stop_hc_timer("open_timer")
    end
    if is_open() and hover_card.pending_key == target.key then
      open_hover_card(target, anchor, false)
    end
  end))
end

local function resolve_left_hover_target(idx)
  if not idx or not ui.items[idx] then
    return nil
  end
  if ui.tab ~= "prs" and ui.tab ~= "issues" and ui.tab ~= "discussions" then
    return nil
  end
  local item = ui.items[idx]
  return {
    key = "left:" .. ui.tab .. ":" .. tostring(item.number or idx),
    kind = "list_item",
    tab = ui.tab,
    idx = idx,
    item = item,
  }
end

local function resolve_right_hover_target(ridx, row)
  if not row or not row.meta then
    return nil
  end
  local m = row.meta
  if m.kind == "author" and m.login then
    return {
      key = "author:" .. m.login,
      kind = "author",
      login = m.login,
    }
  elseif m.kind == "disc_comment" and m.login then
    return {
      key = "author:" .. m.login,
      kind = "author",
      login = m.login,
    }
  elseif m.kind == "diff_line" then
    return {
      key = "diff:" .. tostring(m.path) .. ":" .. tostring(m.side) .. ":" .. tostring(m.line),
      kind = "diff_line",
      ridx = ridx,
      meta = m,
    }
  elseif m.kind == "check" or m.kind == "ci_job" then
    return {
      key = m.kind .. ":" .. tostring(m.job_id or m.name or ridx),
      kind = m.kind,
      ridx = ridx,
      meta = m,
    }
  elseif m.kind == "thread" then
    return {
      key = "thread:" .. tostring(m.thread_id or ridx),
      kind = "thread",
      ridx = ridx,
      meta = m,
    }
  end
  return nil
end

local function anchor_for_win_line(win, line1, col_offset)
  if not win or not vim.api.nvim_win_is_valid(win) then
    return { row = 4, col = 4 }
  end
  local pos = vim.api.nvim_win_get_position(win)
  local w = vim.api.nvim_win_get_width(win)
  local screen_row = pos[1] + math.max(1, line1) + 1
  local screen_col = pos[2] + (col_offset or math.min(w - 10, 6))
  return { row = screen_row, col = screen_col }
end

local function close_all()
  if ui.closing then
    return
  end
  ui.closing = true
  close_hover_card()
  stop_timer("spinner_timer")
  stop_timer("repaint_timer")
  stop_timer("hover_timer")
  pcall(vim.api.nvim_clear_autocmds, { group = resize_group })
  local lw, rw, prev = ui.left_win, ui.right_win, ui.prev_win
  ui.left_win, ui.left_buf = nil, nil
  ui.right_win, ui.right_buf = nil, nil
  ui.prev_win = nil
  float.close(rw)
  float.close(lw)
  if prev and vim.api.nvim_win_is_valid(prev) then
    pcall(vim.api.nvim_set_current_win, prev)
  end
  ui.closing = false
end

local function move_left(delta)
  if #ui.items == 0 then
    return
  end
  stop_timer("hover_timer")
  ui.idx = math.max(1, math.min(#ui.items, ui.idx + delta))
  render_left()
  load_detail()
end

local function is_current_item_cached()
  if ui.tab == "overview" then
    return true
  end
  local gh = api()
  local item = current_item()
  if not gh or not gh.get_cached or not item then
    return false
  end
  if ui.tab == "prs" then
    local d = gh.get_cached("pr_detail", item.number)
    return d ~= nil
  elseif ui.tab == "ci" then
    local d = gh.get_cached("run_detail", item.databaseId or item.id)
    return d ~= nil
  elseif ui.tab == "issues" then
    local d = gh.get_cached("issue_detail", item.number)
    return d ~= nil
  elseif ui.tab == "discussions" then
    local d = gh.get_cached("discussion_detail", item.number)
    return d ~= nil
  end
  return false
end

local function schedule_detail_load()
  stop_timer("hover_timer")
  local t = vim.uv.new_timer()
  if not t then
    load_detail()
    return
  end
  ui.hover_timer = t
  local delay = is_current_item_cached() and 40 or 120
  t:start(delay, 0, vim.schedule_wrap(function()
    if ui.hover_timer == t then
      stop_timer("hover_timer")
    end
    if is_open() then
      load_detail()
    end
  end))
end

local function hit_in(hits, col)
  for _, h in ipairs(hits or {}) do
    if col >= h.start_col and col <= h.end_col then
      return h.id
    end
  end
  return nil
end

local function left_row_to_idx(line)
  if not ui.left_win or not vim.api.nvim_win_is_valid(ui.left_win) then
    return nil
  end
  local vis = math.max(1, vim.api.nvim_win_get_height(ui.left_win) - 5)
  local v = line - 3
  if v < 1 or v > vis then
    return nil
  end
  local idx = ui.scroll + v - 1
  if idx >= 1 and idx <= #ui.items then
    return idx
  end
  return nil
end

function M.open(tab)
  ensure_highlights()
  if is_open() then
    if tab then
      switch_tab(tab)
    end
    focus_pane("left")
    return
  end

  ui.prev_win = vim.api.nvim_get_current_win()
  ui.tab = tab or "overview"
  ui.active_pane = "left"
  ui.items = {}
  ui.idx = 1
  ui.scroll = 1
  ui.right_rows = {}
  ui.right_scroll = 1
  ui.right_cursor = 1

  local geom = compute_layout()

  local rbuf, rwin = float.open({
    chrome = false,
    lines = blank_lines(geom.height),
    row = geom.top_row,
    col = geom.right_col,
    width = geom.right_w,
    height = geom.height,
    enter = false,
    scrim = false,
    modifiable = false,
    wrap = false,
    cursorline = true,
    filetype = "charm_github_detail",
    border = "rounded",
    zindex = 50,
  })

  local lbuf, lwin = float.open({
    chrome = false,
    lines = blank_lines(geom.height),
    row = geom.top_row,
    col = geom.left_col,
    width = geom.left_w,
    height = geom.height,
    enter = true,
    scrim = true,
    modifiable = false,
    wrap = false,
    cursorline = false,
    filetype = "charm_github",
    border = "rounded",
    zindex = 52,
  })

  if not lwin or not rwin then
    float.close(rwin)
    float.close(lwin)
    return
  end

  ui.left_buf = lbuf
  ui.left_win = lwin
  ui.right_buf = rbuf
  ui.right_win = rwin
  update_pane_borders()

  local lopts = { buffer = lbuf, nowait = true, silent = true }
  local ropts = { buffer = rbuf, nowait = true, silent = true }

  local function cycle_subtab(delta)
    if ui.tab == "prs" then
      local cur = 1
      for i, st in ipairs(PR_SUBTABS) do
        if st.id == ui.pr_subtab then
          cur = i
          break
        end
      end
      local nxt = ((cur - 1 + delta) % #PR_SUBTABS) + 1
      switch_subtab(PR_SUBTABS[nxt].id)
    elseif ui.tab == "ci" then
      local cur = 1
      for i, st in ipairs(CI_SUBTABS) do
        if st.id == ui.ci_subtab then
          cur = i
          break
        end
      end
      local nxt = ((cur - 1 + delta) % #CI_SUBTABS) + 1
      switch_subtab(CI_SUBTABS[nxt].id)
    end
  end

  -- Shared top tab, sub-tab, and global action bindings on BOTH panes (zero collisions!)
  for _, o in ipairs({ lopts, ropts }) do
    for _, t in ipairs(TABS) do
      vim.keymap.set("n", t.key, function()
        switch_tab(t.id)
      end, o)
    end
    vim.keymap.set("n", "<Tab>", function()
      focus_pane(ui.active_pane == "left" and "right" or "left")
    end, o)
    vim.keymap.set("n", "<S-Tab>", function()
      focus_pane(ui.active_pane == "left" and "right" or "left")
    end, o)
    vim.keymap.set("n", "[", function() cycle_subtab(-1) end, o)
    vim.keymap.set("n", "]", function() cycle_subtab(1) end, o)
    -- Direct sub-tab shortcuts work from EITHER pane (zero collision with j/k/c/r/g)
    vim.keymap.set("n", "a", function()
      if ui.tab == "prs" then switch_subtab("conversation") end
    end, o)
    vim.keymap.set("n", "d", function()
      if ui.tab == "prs" then switch_subtab("diff") end
    end, o)
    vim.keymap.set("n", "s", function()
      if ui.tab == "prs" then switch_subtab("checks") end
    end, o)
    vim.keymap.set("n", "p", function()
      if ui.tab == "prs" then switch_subtab("pending") end
    end, o)
    vim.keymap.set("n", "J", function()
      if ui.tab == "ci" then switch_subtab("jobs") end
    end, o)
    vim.keymap.set("n", "L", function()
      if ui.tab == "ci" then switch_subtab("logs") end
    end, o)
    vim.keymap.set("n", "F", function()
      if ui.tab == "ci" then switch_subtab("failed") end
    end, o)
    vim.keymap.set("n", "f", cycle_filter, o)
    vim.keymap.set("n", "<C-r>", function() load_tab(true, true) end, o)
    vim.keymap.set("n", "r", function()
      if ui.tab == "ci" then action_rerun_ci(true) end
    end, o)
    vim.keymap.set("n", "R", function()
      if ui.tab == "prs" then
        action_submit_review()
      elseif ui.tab == "ci" then
        action_rerun_ci(false)
      end
    end, o)
    vim.keymap.set("n", "O", action_open_web, o)
    vim.keymap.set("n", "n", action_create_new, o)
    vim.keymap.set("n", "M", action_merge_pr, o)
    vim.keymap.set("n", "C", action_checkout_pr, o)
    vim.keymap.set("n", "X", action_close_or_cancel, o)
    vim.keymap.set("n", "H", "<Nop>", o)
    vim.keymap.set("n", "q", close_all, o)
    vim.keymap.set("n", "<Esc>", close_all, o)
  end

  -- Left pane navigation & actions
  vim.keymap.set("n", "j", function() move_left(1) end, lopts)
  vim.keymap.set("n", "<Down>", function() move_left(1) end, lopts)
  vim.keymap.set("n", "k", function() move_left(-1) end, lopts)
  vim.keymap.set("n", "<Up>", function() move_left(-1) end, lopts)
  vim.keymap.set("n", "<PageDown>", function() move_left(10) end, lopts)
  vim.keymap.set("n", "<PageUp>", function() move_left(-10) end, lopts)
  vim.keymap.set("n", "<Home>", function() move_left(-#ui.items) end, lopts)
  vim.keymap.set("n", "<End>", function() move_left(#ui.items) end, lopts)
  vim.keymap.set("n", "g", function() move_left(-#ui.items) end, lopts)
  vim.keymap.set("n", "G", function() move_left(#ui.items) end, lopts)
  vim.keymap.set("n", "<C-l>", function() focus_pane("right") end, lopts)
  vim.keymap.set("n", "<C-h>", "<Nop>", lopts)
  vim.keymap.set("n", "c", function()
    if ui.tab == "prs" or ui.tab == "issues" or ui.tab == "discussions" then
      action_comment(false)
    end
  end, lopts)
  vim.keymap.set("n", "<CR>", function()
    local item = current_item()
    if ui.tab == "overview" and item and (item.id == "prs" or item.id == "ci" or item.id == "issues" or item.id == "discussions") then
      switch_tab(item.id)
      return
    end
    focus_pane("right")
  end, lopts)

  -- Right pane navigation & review actions
  vim.keymap.set("n", "j", function() scroll_right(1) end, ropts)
  vim.keymap.set("n", "<Down>", function() scroll_right(1) end, ropts)
  vim.keymap.set("n", "k", function() scroll_right(-1) end, ropts)
  vim.keymap.set("n", "<Up>", function() scroll_right(-1) end, ropts)
  vim.keymap.set("n", "<C-d>", function() scroll_right(12) end, ropts)
  vim.keymap.set("n", "<C-u>", function() scroll_right(-12) end, ropts)
  vim.keymap.set("n", "<PageDown>", function() scroll_right(18) end, ropts)
  vim.keymap.set("n", "<PageUp>", function() scroll_right(-18) end, ropts)
  vim.keymap.set("n", "<Home>", function()
    ui.right_cursor = 1
    ui.right_scroll = 1
    render_right()
  end, ropts)
  vim.keymap.set("n", "<End>", function()
    ui.right_cursor = math.max(1, #ui.right_rows)
    render_right()
  end, ropts)
  vim.keymap.set("n", "g", function()
    ui.right_cursor = 1
    ui.right_scroll = 1
    render_right()
  end, ropts)
  vim.keymap.set("n", "G", function()
    ui.right_cursor = math.max(1, #ui.right_rows)
    render_right()
  end, ropts)
  vim.keymap.set("n", "<C-h>", function() focus_pane("left") end, ropts)
  vim.keymap.set("n", "<C-l>", "<Nop>", ropts)
  vim.keymap.set("n", "w", function()
    ui.right_wrap = not ui.right_wrap
    ui.right_hscroll = 0
    refresh_right()
    notify("line wrap " .. (ui.right_wrap and "ON" or "OFF"), "info")
  end, ropts)
  vim.keymap.set("n", "h", function()
    if not ui.right_wrap then
      ui.right_hscroll = math.max(0, (ui.right_hscroll or 0) - 12)
      render_right()
    end
  end, ropts)
  vim.keymap.set("n", "l", function()
    if not ui.right_wrap then
      ui.right_hscroll = (ui.right_hscroll or 0) + 12
      render_right()
    end
  end, ropts)
  vim.keymap.set("n", "<Left>", function()
    if not ui.right_wrap then
      ui.right_hscroll = math.max(0, (ui.right_hscroll or 0) - 12)
      render_right()
    end
  end, ropts)
  vim.keymap.set("n", "<Right>", function()
    if not ui.right_wrap then
      ui.right_hscroll = (ui.right_hscroll or 0) + 12
      render_right()
    end
  end, ropts)

  vim.keymap.set("n", "c", function()
    action_comment(false)
  end, ropts)
  vim.keymap.set("x", "c", function()
    action_comment(true)
  end, ropts)
  vim.keymap.set("n", "t", action_reply, ropts)
  vim.keymap.set("n", "x", action_resolve_thread, ropts)
  vim.keymap.set("n", "D", action_delete_pending, ropts)
  vim.keymap.set("n", "<CR>", function()
    local row = ui.right_rows[ui.right_cursor]
    if not row or not row.meta then
      return
    end
    if row.meta.kind == "ci_job" then
      open_job_logs(row.meta.job_id, row.meta.job_name, row.meta.run_id)
    elseif row.meta.kind == "check" and row.meta.url then
      open_url(row.meta.url)
    elseif row.meta.kind == "diff_line" then
      action_comment(false)
    end
  end, ropts)

  vim.keymap.set("n", "K", function()
    local target = resolve_left_hover_target(ui.idx)
    if not target then
      notify("no hover card for this row", "info")
      return
    end
    local win_line = 3 + (ui.idx - ui.scroll + 1)
    open_hover_card(target, anchor_for_win_line(ui.left_win, win_line, 6), true)
  end, lopts)

  vim.keymap.set("n", "K", function()
    local row = ui.right_rows[ui.right_cursor]
    local target = resolve_right_hover_target(ui.right_cursor, row)
    if not target then
      notify("no hover card for this row", "info")
      return
    end
    local has_subtabs = (ui.tab == "prs" or ui.tab == "ci")
    local body_start = has_subtabs and 3 or 2
    local win_line = body_start + (ui.right_cursor - ui.right_scroll)
    open_hover_card(target, anchor_for_win_line(ui.right_win, win_line, 6), true)
  end, ropts)

  -- Mouse interactivity across both panes
  local function handle_mouse_move()
    if not is_open() then
      return
    end
    local pos = vim.fn.getmousepos()
    if not pos then
      return
    end
    if hover_card_open() and pos.winid == hover_card.win then
      stop_hc_timer("close_timer")
      local idx = hover_button_at(pos.line or 0, pos.wincol or pos.column or 0)
      if idx ~= hover_card.hover_btn_idx then
        hover_card.hover_btn_idx = idx
        render_hover_card()
      end
      return
    end
    if hover_card.hover_btn_idx ~= nil then
      hover_card.hover_btn_idx = nil
      if hover_card_open() then
        render_hover_card()
      end
    end
    if pos.winid == ui.left_win then
      if ui.hover_subtab ~= nil then
        ui.hover_subtab = nil
        render_right()
      end
      if pos.line == 2 then
        local hit = hit_in(ui.tab_hits, pos.wincol or pos.column or 0)
        if hit ~= ui.hover_tab then
          ui.hover_tab = hit
          render_left()
        end
        schedule_hover_card(nil)
        return
      end
      if ui.hover_tab ~= nil then
        ui.hover_tab = nil
        render_left()
      end
      local idx = left_row_to_idx(pos.line or 0)
      if idx and idx ~= ui.idx then
        ui.idx = idx
        render_left()
        schedule_detail_load()
      end
      local target = resolve_left_hover_target(idx)
      if target then
        schedule_hover_card(target, { row = (pos.screenrow or 4) + 1, col = (pos.screencol or 4) + 1 })
      else
        schedule_hover_card(nil)
      end
    elseif pos.winid == ui.right_win then
      if ui.hover_tab ~= nil then
        ui.hover_tab = nil
        render_left()
      end
      if pos.line == 2 and (ui.tab == "prs" or ui.tab == "ci") then
        local hit = hit_in(ui.subtab_hits, pos.wincol or pos.column or 0)
        if hit ~= ui.hover_subtab then
          ui.hover_subtab = hit
          render_right()
        end
        schedule_hover_card(nil)
        return
      elseif ui.hover_subtab ~= nil then
        ui.hover_subtab = nil
        render_right()
      end
      local ridx, row = right_row_at_win_line(pos.line or 0)
      local target = resolve_right_hover_target(ridx, row)
      if target then
        schedule_hover_card(target, { row = (pos.screenrow or 4) + 1, col = (pos.screencol or 4) + 1 })
      else
        schedule_hover_card(nil)
      end
    else
      schedule_hover_card(nil)
    end
  end

  local function handle_left_click(double_click)
    if not is_open() then
      return
    end
    local pos = vim.fn.getmousepos()
    if not pos or pos.winid == 0 then
      close_all()
      return
    end
    if hover_card_open() and pos.winid == hover_card.win then
      local _, btn = hover_button_at(pos.line or 0, pos.wincol or pos.column or 0)
      if btn and type(btn.action) == "function" then
        local fn = btn.action
        close_hover_card()
        vim.schedule(fn)
      end
      return
    end
    close_hover_card()
    if pos.winid == ui.left_win then
      focus_pane("left")
      if pos.line == 2 then
        local hit = hit_in(ui.tab_hits, pos.wincol or pos.column or 0)
        if hit and hit ~= ui.tab then
          switch_tab(hit)
        end
        return
      end
      local idx = left_row_to_idx(pos.line or 0)
      if idx then
        if idx ~= ui.idx then
          stop_timer("hover_timer")
          ui.idx = idx
          render_left()
          load_detail()
        end
        if double_click then
          local item = current_item()
          if ui.tab == "overview" and item and (item.id == "prs" or item.id == "ci" or item.id == "issues" or item.id == "discussions") then
            switch_tab(item.id)
          else
            focus_pane("right")
          end
        end
      end
    elseif pos.winid == ui.right_win then
      focus_pane("right")
      if pos.line == 2 and (ui.tab == "prs" or ui.tab == "ci") then
        local hit = hit_in(ui.subtab_hits, pos.wincol or pos.column or 0)
        if hit then
          switch_subtab(hit)
        end
        return
      end
      local ridx, row = right_row_at_win_line(pos.line or 0)
      if ridx then
        ui.right_cursor = ridx
        render_right()
        if row and row.meta then
          if row.meta.kind == "ci_job" then
            open_job_logs(row.meta.job_id, row.meta.job_name, row.meta.run_id)
          elseif double_click and row.meta.kind == "diff_line" then
            action_comment(false)
          end
        end
      end
    else
      close_all()
    end
  end

  local function handle_wheel(delta, default_right)
    if not is_open() then
      return
    end
    local pos = vim.fn.getmousepos()
    if pos and pos.winid == ui.right_win then
      scroll_right(delta)
    elseif pos and pos.winid == ui.left_win then
      move_left(delta)
    elseif default_right then
      scroll_right(delta)
    else
      move_left(delta)
    end
  end

  for _, cfg in ipairs({ { lopts, false }, { ropts, true } }) do
    local o, def_r = cfg[1], cfg[2]
    vim.keymap.set("n", "<MouseMove>", handle_mouse_move, o)
    vim.keymap.set("n", "<LeftMouse>", function() handle_left_click(false) end, o)
    vim.keymap.set("n", "<2-LeftMouse>", function() handle_left_click(true) end, o)
    vim.keymap.set("n", "<ScrollWheelDown>", function() handle_wheel(3, def_r) end, o)
    vim.keymap.set("n", "<ScrollWheelUp>", function() handle_wheel(-3, def_r) end, o)
  end

  -- Lifecycle & resize autocmds
  for _, b in ipairs({ lbuf, rbuf }) do
    vim.api.nvim_create_autocmd("BufWipeout", {
      buffer = b,
      once = true,
      callback = close_all,
    })
  end
  for _, w in ipairs({ lwin, rwin }) do
    vim.api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(w),
      once = true,
      callback = close_all,
    })
  end
  vim.api.nvim_create_autocmd("VimResized", {
    group = resize_group,
    callback = function()
      if not is_open() then
        return
      end
      local g = compute_layout()
      pcall(vim.api.nvim_win_set_config, ui.left_win, {
        relative = "editor",
        row = g.top_row,
        col = g.left_col,
        width = g.left_w,
        height = g.height,
      })
      pcall(vim.api.nvim_win_set_config, ui.right_win, {
        relative = "editor",
        row = g.top_row,
        col = g.right_col,
        width = g.right_w,
        height = g.height,
      })
      render_left()
      refresh_right()
    end,
  })

  load_tab(false)
  prefetch_all()
end

function M.close()
  close_all()
end

function M.prs()
  M.open("prs")
end

function M.ci()
  M.open("ci")
end

function M.issues()
  M.open("issues")
end

function M.discussions()
  M.open("discussions")
end

return M
