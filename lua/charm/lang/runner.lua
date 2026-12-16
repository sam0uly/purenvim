local layout = require("charm.core.layout")
local state = require("charm.core.state")
local util = require("charm.core.util")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_runner")

local panel = {
  buf = nil,
  win = nil,
  job = nil,
  last = nil,
  status = "idle",
  exit_code = nil,
  elapsed = 0,
  started_at = 0,
  cmd_label = "",
}

local function notify(msg, level)
  pcall(function()
    require("charm.ui.notify").push(msg, level or "info")
  end)
end

local function strip_ansi(str)
  return (tostring(str or ""):gsub("\27%[[0-9;?]*[A-Za-z]", ""):gsub("\r", ""))
end

local function shell_cmd(str)
  return { "sh", "-c", str }
end

local function format_cmd(cmd)
  if type(cmd) == "string" then
    return cmd
  end
  if type(cmd) == "table" then
    if cmd[1] == "sh" and cmd[2] == "-c" and cmd[3] then
      return cmd[3]
    end
    return table.concat(cmd, " ")
  end
  return tostring(cmd or "")
end

local function line_hl(line)
  if
    line:match("^%s*---%s*FAIL")
    or line:match("^%s*FAIL%f[%W]")
    or line:match("%f[%w]FAILED%f[%W]")
    or line:match("%f[%w]Error%f[%W]")
    or line:match("%f[%w]ERROR%f[%W]")
    or line:match("panic:")
    or line:match("AssertionError")
    or line:match("fatal:")
    or line:match("^%s*×")
  then
    return "CharmError"
  end
  if
    line:match("^%s*---%s*PASS")
    or line:match("^%s*PASS%f[%W]")
    or line:match("^%s*ok%s+")
    or line:match("%f[%w]passed%f[%W]")
    or line:match("^%s*✓")
  then
    return "CharmSuccess"
  end
  if
    line:match("^%s*---%s*SKIP")
    or line:match("%f[%w]SKIP%f[%W]")
    or line:match("%f[%w]WARN%f[%W]")
    or line:match("%f[%w]WARNING%f[%W]")
  then
    return "CharmWarn"
  end
  if line:match("^%s*===%s*RUN") or line:match("^%s*running %d+ test") then
    return "CharmInfo"
  end
  return nil
end

local function render_header()
  if not panel.buf or not vim.api.nvim_buf_is_valid(panel.buf) then
    return
  end
  local width = 72
  if panel.win and vim.api.nvim_win_is_valid(panel.win) then
    width = math.max(32, vim.api.nvim_win_get_width(panel.win))
  end

  local pill_text, pill_hl
  if panel.status == "running" then
    pill_text = " ⋯ RUNNING "
    pill_hl = "CharmHey"
  elseif panel.status == "passed" then
    pill_text = string.format(" ✓ PASSED (%.2fs) ", panel.elapsed)
    pill_hl = "CharmOkay"
  elseif panel.status == "failed" then
    pill_text = string.format(" × FAILED (exit %d) ", panel.exit_code or 1)
    pill_hl = "CharmOops"
  else
    pill_text = " IDLE "
    pill_hl = "CharmPill"
  end

  local max_cmd = math.max(12, width - util.display_width(pill_text) - 5)
  local header_line = " $ " .. util.truncate(panel.cmd_label, max_cmd)
  local divider = string.rep("─", width)

  vim.bo[panel.buf].modifiable = true
  vim.api.nvim_buf_set_lines(panel.buf, 0, 2, false, { header_line, divider })
  vim.bo[panel.buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(panel.buf, ns, 0, 2)
  vim.api.nvim_buf_set_extmark(panel.buf, ns, 0, 0, {
    end_col = math.min(3, #header_line),
    hl_group = "CharmPrompt",
    priority = 90,
  })
  if #header_line > 3 then
    vim.api.nvim_buf_set_extmark(panel.buf, ns, 0, 3, {
      end_col = #header_line,
      hl_group = "CharmFile",
      priority = 85,
    })
  end
  vim.api.nvim_buf_set_extmark(panel.buf, ns, 0, 0, {
    virt_text = { { pill_text, pill_hl } },
    virt_text_pos = "right_align",
    priority = 100,
  })
  vim.api.nvim_buf_set_extmark(panel.buf, ns, 1, 0, {
    end_col = #divider,
    hl_group = "CharmGlowRule",
    priority = 80,
  })
end

local function append_lines(new_lines)
  if not panel.buf or not vim.api.nvim_buf_is_valid(panel.buf) or #new_lines == 0 then
    return
  end
  local start_row = vim.api.nvim_buf_line_count(panel.buf)
  local follow = false
  if panel.win and vim.api.nvim_win_is_valid(panel.win) then
    local cur = vim.api.nvim_win_get_cursor(panel.win)[1]
    follow = cur >= start_row - 1
  end

  vim.bo[panel.buf].modifiable = true
  vim.api.nvim_buf_set_lines(panel.buf, start_row, start_row, false, new_lines)
  vim.bo[panel.buf].modifiable = false

  for idx, line in ipairs(new_lines) do
    local hl = line_hl(line)
    if hl then
      vim.api.nvim_buf_set_extmark(panel.buf, ns, start_row + idx - 1, 0, {
        end_col = #line,
        hl_group = hl,
        priority = 80,
      })
    end
  end

  if follow and panel.win and vim.api.nvim_win_is_valid(panel.win) then
    local last_line = vim.api.nvim_buf_line_count(panel.buf)
    pcall(vim.api.nvim_win_set_cursor, panel.win, { last_line, 0 })
  end
end

local function kill_running()
  if panel.job then
    pcall(function()
      panel.job:kill(9)
    end)
    panel.job = nil
  end
  if panel.last and panel.last.cleanup then
    pcall(os.remove, panel.last.cleanup)
  end
end

local function close_panel()
  if panel.win and vim.api.nvim_win_is_valid(panel.win) then
    pcall(vim.api.nvim_win_close, panel.win, true)
  end
  panel.win = nil
end

local function ensure_buf()
  if panel.buf and vim.api.nvim_buf_is_valid(panel.buf) then
    return panel.buf
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "charm_runner"
  vim.bo[buf].modifiable = false
  panel.buf = buf

  local function map(lhs, rhs)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true })
  end
  map("q", close_panel)
  map("<Esc>", close_panel)
  map("r", function()
    if panel.last then
      M._execute(panel.last)
    else
      notify("nothing to re-run yet", "warn")
    end
  end)
  map("c", function()
    if panel.job then
      kill_running()
      panel.status = "failed"
      panel.exit_code = 130
      render_header()
      append_lines({ "", "× cancelled by user" })
    end
  end)

  return buf
end

local function open_panel(focus)
  local prev_win = vim.api.nvim_get_current_win()
  local buf = ensure_buf()
  if panel.win and vim.api.nvim_win_is_valid(panel.win) then
    vim.api.nvim_win_set_buf(panel.win, buf)
  else
    if layout.is_float_win(prev_win) then
      prev_win = layout.ensure_editor_win()
    end
    vim.cmd("botright 15split")
    panel.win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(panel.win, buf)
  end
  vim.wo[panel.win].number = false
  vim.wo[panel.win].relativenumber = false
  vim.wo[panel.win].signcolumn = "no"
  vim.wo[panel.win].wrap = true
  vim.wo[panel.win].winfixheight = true
  vim.wo[panel.win].winhighlight = "WinSeparator:CharmBorderFocus,Normal:Normal"
  vim.wo[panel.win].winbar = table.concat({
    "%#CharmTitle# runner ",
    "%#CharmSlash2#╱%#CharmSlash5#╱%#CharmSlash8#╱ ",
    "%#CharmHintKey#r %#CharmHintDesc#re-run ",
    "%#CharmSep#• ",
    "%#CharmHintKey#c %#CharmHintDesc#cancel ",
    "%#CharmSep#• ",
    "%#CharmHintKey#q %#CharmHintDesc#close",
  })
  if focus then
    vim.api.nvim_set_current_win(panel.win)
  elseif prev_win and vim.api.nvim_win_is_valid(prev_win) then
    vim.api.nvim_set_current_win(prev_win)
  end
end

local function make_stream_consumer(on_lines)
  local rest = ""
  local function feed(_, data)
    if not data or data == "" then
      return
    end
    rest = rest .. strip_ansi(data)
    local out = {}
    local pos = 1
    while true do
      local nl = rest:find("\n", pos, true)
      if not nl then
        break
      end
      out[#out + 1] = rest:sub(pos, nl - 1)
      pos = nl + 1
    end
    rest = rest:sub(pos)
    if #out > 0 then
      vim.schedule(function()
        on_lines(out)
      end)
    end
  end
  local function flush()
    if rest ~= "" then
      local tail = rest
      rest = ""
      vim.schedule(function()
        on_lines({ tail })
      end)
    end
  end
  return feed, flush
end

function M._execute(spec)
  kill_running()
  panel.last = spec
  panel.status = "running"
  panel.exit_code = nil
  panel.elapsed = 0
  panel.started_at = vim.uv.hrtime()
  panel.cmd_label = spec.label or format_cmd(spec.cmd)

  open_panel(false)
  vim.bo[panel.buf].modifiable = true
  vim.api.nvim_buf_set_lines(panel.buf, 0, -1, false, { "", "" })
  vim.bo[panel.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(panel.buf, ns, 0, -1)
  render_header()

  local out_feed, out_flush = make_stream_consumer(append_lines)
  local err_feed, err_flush = make_stream_consumer(append_lines)

  local ok, job_or_err = pcall(vim.system, spec.cmd, {
    cwd = spec.cwd or vim.fn.getcwd(),
    text = true,
    stdout = out_feed,
    stderr = err_feed,
  }, function(obj)
    vim.schedule(function()
      if spec.cleanup then
        pcall(os.remove, spec.cleanup)
      end
      out_flush()
      err_flush()
      panel.job = nil
      panel.elapsed = (vim.uv.hrtime() - panel.started_at) / 1e9
      panel.exit_code = obj.code or 0
      panel.status = panel.exit_code == 0 and "passed" or "failed"
      render_header()
    end)
  end)

  if not ok then
    panel.status = "failed"
    panel.exit_code = 1
    render_header()
    append_lines({ "Error: " .. tostring(job_or_err) })
    return
  end

  panel.job = job_or_err
end

local function save_if_modified()
  if vim.bo.modified and vim.bo.buftype == "" and vim.api.nvim_buf_get_name(0) ~= "" then
    pcall(vim.cmd, "silent write")
  end
end

local function find_up(names, path)
  local found = vim.fs.find(names, { upward = true, path = path })
  return found and found[1] or nil
end

local function compile_and_run_spec(compiler, file, dir)
  local bin = vim.fn.tempname()
  local qfile = vim.fn.shellescape(file)
  local qbin = vim.fn.shellescape(bin)
  local script = string.format("(%s %s -o %s && %s); rc=$?; rm -f %s; exit $rc", compiler, qfile, qbin, qbin, qbin)
  return {
    cmd = shell_cmd(script),
    cwd = dir,
    cleanup = bin,
    label = compiler .. " " .. vim.fn.fnamemodify(file, ":t"),
  }
end

local function build_run_spec(file, ft)
  local dir = vim.fn.fnamemodify(file, ":h")

  if ft == "go" then
    return { cmd = { "go", "run", file }, cwd = dir }
  elseif ft == "rust" then
    local cargo = find_up({ "Cargo.toml" }, dir)
    if cargo then
      return { cmd = { "cargo", "run" }, cwd = vim.fn.fnamemodify(cargo, ":h") }
    end
    return compile_and_run_spec("rustc", file, dir)
  elseif ft == "lua" then
    if util.executable("nvim") then
      return { cmd = { "nvim", "-l", file }, cwd = dir }
    end
    return { cmd = { "lua", file }, cwd = dir }
  elseif ft == "python" then
    local py = util.executable("python3") and "python3" or "python"
    return { cmd = { py, file }, cwd = dir }
  elseif ft == "javascript" or ft == "javascriptreact" then
    if util.executable("bun") then
      return { cmd = { "bun", "run", file }, cwd = dir }
    end
    return { cmd = { "node", file }, cwd = dir }
  elseif ft == "typescript" or ft == "typescriptreact" then
    if util.executable("bun") then
      return { cmd = { "bun", "run", file }, cwd = dir }
    end
    return { cmd = { "npx", "tsx", file }, cwd = dir }
  elseif ft == "c" then
    return compile_and_run_spec("gcc -Wall -O2", file, dir)
  elseif ft == "cpp" then
    return compile_and_run_spec("g++ -std=c++23 -Wall -O2", file, dir)
  elseif ft == "sh" or ft == "bash" or ft == "zsh" or ft == "fish" then
    return { cmd = { ft, file }, cwd = dir }
  elseif ft == "ruby" then
    return { cmd = { "ruby", file }, cwd = dir }
  elseif ft == "php" then
    return { cmd = { "php", file }, cwd = dir }
  elseif ft == "perl" then
    return { cmd = { "perl", file }, cwd = dir }
  elseif ft == "java" then
    return { cmd = { "java", file }, cwd = dir }
  elseif ft == "zig" then
    return { cmd = { "zig", "run", file }, cwd = dir }
  end

  return nil
end

function M.run_file()
  save_if_modified()
  local file = vim.api.nvim_buf_get_name(0)
  local ft = vim.bo.filetype
  if file == "" then
    notify("save the buffer to a file before running", "warn")
    return
  end
  local spec = build_run_spec(file, ft)
  if not spec then
    notify("no code runner configured for filetype: " .. (ft ~= "" and ft or "none"), "warn")
    return
  end
  M._execute(spec)
end

local function nearest_go_test(buf, row)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, row, false)
  for i = #lines, 1, -1 do
    local name = lines[i]:match("^func%s+(Test[%w_]+)%s*%(")
      or lines[i]:match("^func%s+(Benchmark[%w_]+)%s*%(")
      or lines[i]:match("^func%s+(Example[%w_]+)%s*%(")
    if name then
      return name
    end
  end
  return nil
end

local function nearest_rust_test(buf, row)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, row, false)
  for i = #lines, 1, -1 do
    local name = lines[i]:match("^%s*async%s+fn%s+([%w_]+)%s*%(")
      or lines[i]:match("^%s*fn%s+([%w_]+)%s*%(")
    if name then
      local prev = lines[i - 1] or ""
      local prev2 = lines[i - 2] or ""
      if
        name:match("^test_")
        or prev:match("#%[.*test")
        or prev2:match("#%[.*test")
      then
        return name
      end
    end
  end
  return nil
end

local function nearest_js_test(buf, row)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, row, false)
  local keywords = { "it", "test", "describe" }
  for i = #lines, 1, -1 do
    for _, kw in ipairs(keywords) do
      local name = lines[i]:match("%f[%w]" .. kw .. "%s*%(%s*['\"`]([^'\"`]+)['\"`]")
      if name then
        return name
      end
    end
  end
  return nil
end

local function nearest_python_test(buf, row)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, row, false)
  local fn_name
  local cls_name
  for i = #lines, 1, -1 do
    if not fn_name then
      local m = lines[i]:match("^%s*async%s+def%s+(test_[%w_]+)%s*%(")
        or lines[i]:match("^%s*def%s+(test_[%w_]+)%s*%(")
      if m then
        fn_name = m
      end
    else
      local c = lines[i]:match("^class%s+(Test[%w_]+)")
      if c then
        cls_name = c
        break
      end
    end
  end
  if fn_name and cls_name then
    return cls_name .. "::" .. fn_name
  end
  return fn_name
end

local function detect_js_runner(root)
  if
    find_up({ "vitest.config.ts", "vitest.config.js", "vitest.config.mjs", "vitest.config.mts" }, root)
    or vim.fn.filereadable(root .. "/node_modules/.bin/vitest") == 1
  then
    return "vitest"
  end
  local pkg = util.read_json(root .. "/package.json")
  if type(pkg) == "table" then
    local deps = vim.tbl_extend("force", pkg.dependencies or {}, pkg.devDependencies or {})
    if deps.vitest then
      return "vitest"
    end
    if deps.jest then
      return "jest"
    end
  end
  if
    vim.fn.filereadable(root .. "/bun.lockb") == 1
    or vim.fn.filereadable(root .. "/bun.lock") == 1
    or util.executable("bun")
  then
    return "bun"
  end
  if
    find_up({ "jest.config.ts", "jest.config.js", "jest.config.mjs" }, root)
    or vim.fn.filereadable(root .. "/node_modules/.bin/jest") == 1
  then
    return "jest"
  end
  return "npm"
end

local function build_test_spec(scope)
  local buf = vim.api.nvim_get_current_buf()
  local file = vim.api.nvim_buf_get_name(buf)
  local ft = vim.bo[buf].filetype
  local dir = file ~= "" and vim.fn.fnamemodify(file, ":h") or vim.fn.getcwd()
  local row = vim.api.nvim_win_get_cursor(0)[1]

  local go_mod = find_up({ "go.mod" }, dir)
  if ft == "go" or (ft == "" and go_mod) then
    local root = go_mod and vim.fn.fnamemodify(go_mod, ":h") or dir
    local rel_dir = util.relpath(dir, root)
    local pkg = (rel_dir == "" or rel_dir == ".") and "." or ("./" .. rel_dir)
    if scope == "all" then
      return { cmd = { "go", "test", "-v", "./..." }, cwd = root }
    elseif scope == "nearest" and ft == "go" then
      local name = nearest_go_test(buf, row)
      if name then
        return { cmd = { "go", "test", "-v", "-run", "^" .. name .. "$", pkg }, cwd = root }
      end
    end
    return { cmd = { "go", "test", "-v", pkg }, cwd = root }
  end

  local cargo = find_up({ "Cargo.toml" }, dir)
  if ft == "rust" or (ft == "" and cargo) then
    local root = cargo and vim.fn.fnamemodify(cargo, ":h") or dir
    if scope == "nearest" and ft == "rust" then
      local name = nearest_rust_test(buf, row)
      if name then
        return { cmd = { "cargo", "test", name, "--", "--nocapture" }, cwd = root }
      end
    end
    return { cmd = { "cargo", "test" }, cwd = root }
  end

  local pkg_json = find_up({ "package.json" }, dir)
  if
    ft == "javascript"
    or ft == "typescript"
    or ft == "javascriptreact"
    or ft == "typescriptreact"
    or ft == "vue"
    or (ft == "" and pkg_json)
  then
    local root = pkg_json and vim.fn.fnamemodify(pkg_json, ":h") or dir
    local tool = detect_js_runner(root)
    local rel_file = file ~= "" and util.relpath(file, root) or nil
    local test_name = scope == "nearest" and nearest_js_test(buf, row) or nil

    if tool == "vitest" then
      if scope == "all" or not rel_file then
        return { cmd = { "npx", "vitest", "run" }, cwd = root }
      elseif test_name then
        return { cmd = { "npx", "vitest", "run", rel_file, "-t", test_name }, cwd = root }
      else
        return { cmd = { "npx", "vitest", "run", rel_file }, cwd = root }
      end
    elseif tool == "bun" then
      if scope == "all" or not rel_file then
        return { cmd = { "bun", "test" }, cwd = root }
      elseif test_name then
        return { cmd = { "bun", "test", rel_file, "-t", test_name }, cwd = root }
      else
        return { cmd = { "bun", "test", rel_file }, cwd = root }
      end
    elseif tool == "jest" then
      if scope == "all" or not rel_file then
        return { cmd = { "npx", "jest" }, cwd = root }
      elseif test_name then
        return { cmd = { "npx", "jest", rel_file, "-t", test_name }, cwd = root }
      else
        return { cmd = { "npx", "jest", rel_file }, cwd = root }
      end
    else
      return { cmd = { "npm", "test" }, cwd = root }
    end
  end

  local py_root_file = find_up({ "pytest.ini", "pyproject.toml", "setup.cfg" }, dir)
  if ft == "python" or (ft == "" and py_root_file) then
    local root = py_root_file and vim.fn.fnamemodify(py_root_file, ":h") or dir
    local base = util.executable("pytest") and { "pytest" } or { "python3", "-m", "pytest" }
    if scope == "all" or file == "" then
      return { cmd = base, cwd = root }
    end
    local target = file
    if scope == "nearest" then
      local node = nearest_python_test(buf, row)
      if node then
        target = file .. "::" .. node
      end
    end
    local cmd = vim.deepcopy(base)
    cmd[#cmd + 1] = target
    return { cmd = cmd, cwd = root }
  end

  if ft == "lua" and file ~= "" then
    return { cmd = { "nvim", "--headless", "-u", "NONE", "-l", file }, cwd = dir }
  end

  return nil
end

function M.run_test(scope)
  scope = scope or "nearest"
  if scope == "last" then
    local last = state.get("runner.last_test")
    if not last then
      notify("no previous test run recorded", "warn")
      return
    end
    M._execute(last)
    return
  end

  save_if_modified()
  local spec = build_test_spec(scope)
  if not spec then
    notify("could not detect a test runner for this project", "warn")
    return
  end
  state.set("runner.last_test", spec)
  M._execute(spec)
end

function M.run_nearest()
  return M.run_test("nearest")
end

function M.run_file_tests()
  return M.run_test("file")
end

function M.run_all_tests()
  return M.run_test("all")
end

function M.run_last()
  return M.run_test("last")
end

function M.toggle_output()
  if panel.win and vim.api.nvim_win_is_valid(panel.win) then
    close_panel()
    return
  end
  open_panel(true)
  render_header()
end

function M.setup()
  vim.api.nvim_create_user_command("CharmRun", function()
    M.run_file()
  end, { desc = "Run current file" })

  vim.api.nvim_create_user_command("CharmTest", function(opts)
    local scope = opts.args ~= "" and opts.args or "nearest"
    M.run_test(scope)
  end, {
    nargs = "?",
    complete = function()
      return { "nearest", "file", "all", "last" }
    end,
    desc = "Run tests (nearest|file|all|last)",
  })

  vim.api.nvim_create_user_command("CharmRunnerToggle", function()
    M.toggle_output()
  end, { desc = "Toggle runner output panel" })
end

return M
