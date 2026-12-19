local state = require("charm.core.state")
local util = require("charm.core.util")

local M = {}

local function call(mod, fn, ...)
  local args = { ... }
  return function()
    local ok, m = pcall(require, mod)
    if not ok or type(m[fn]) ~= "function" then
      require("charm.ui.notify").push(mod .. "." .. fn .. " unavailable", "warn")
      return
    end
    m[fn](unpack(args))
  end
end

local function write_file()
  local ok, err = pcall(vim.cmd.write)
  if not ok then
    local msg = tostring(err):gsub("^Vim%(write%):", "")
    local notify = require("charm.ui.notify")
    if type(notify.error) == "function" then
      notify.error(msg)
    else
      notify.push(msg, "fail")
    end
    return
  end
  local name = vim.fn.expand("%:t")
  require("charm.ui.notify").push("wrote " .. (name ~= "" and name or "buffer"), "okay")
end

local function close_other_buffers()
  local ok, edit = pcall(require, "charm.core.edit")
  if ok and type(edit.close_others) == "function" then
    edit.close_others()
    return
  end
  local cur = vim.api.nvim_get_current_buf()
  local closed = 0
  for _, info in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
    if info.bufnr ~= cur and not vim.bo[info.bufnr].modified then
      pcall(vim.api.nvim_buf_delete, info.bufnr, { force = false })
      closed = closed + 1
    end
  end
  require("charm.ui.notify").push("closed " .. closed .. " buffer" .. (closed == 1 and "" or "s"), "info")
end

local function toggle_wrap()
  local val = state.toggle("ui.wrap")
  vim.o.wrap = val
  vim.wo.wrap = val
  require("charm.ui.notify").push(val and "wrap ON" or "wrap OFF", "info")
end

local function toggle_relativenumber()
  local val = state.toggle("ui.relativenumber")
  vim.o.relativenumber = val
  vim.wo.relativenumber = val
  require("charm.ui.notify").push(val and "relativenumber ON" or "relativenumber OFF", "info")
end

local function grep_word()
  local ok, picker = pcall(require, "charm.ui.picker")
  if not ok then
    return
  end
  if type(picker.grep_word) == "function" then
    picker.grep_word()
  elseif type(picker.grep) == "function" then
    picker.grep(vim.fn.expand("<cword>"))
  end
end

local function format_state(val)
  if type(val) == "boolean" then
    return val and "ON" or "OFF"
  end
  if type(val) == "string" and val ~= "" then
    return val
  end
  return nil
end

local GROUPS = {
  f = "+find",
  s = "+search",
  b = "+buffer",
  w = "+window",
  c = "+code",
  d = "+debug",
  g = "+git",
  t = "+terminal",
  T = "+test",
  a = "+crush",
  m = "+glow",
  u = "+ui",
  q = "+session",
}

local registry = {
  -- Files & Search
  { key = "ff", desc = "find files", group = "find", run = call("charm.ui.picker", "files") },
  { key = "fr", desc = "recent files", group = "find", run = call("charm.ui.picker", "recent") },
  { key = "fp", desc = "projects", group = "find", run = call("charm.ui.picker", "projects") },
  { key = "fn", desc = "new file", group = "find", run = call("charm.core.layout", "new_file") },
  { key = "fs", desc = "save file", group = "find", run = write_file },
  { key = "/", alias = { "sg" }, desc = "live grep", group = "search", run = call("charm.ui.picker", "grep") },
  { key = "sw", desc = "grep word", group = "search", run = grep_word },
  { key = "sr", desc = "resume picker", group = "search", run = call("charm.ui.picker", "resume") },
  { key = "sR", desc = "find & replace project", group = "search", run = call("charm.ui.replace", "open_project") },
  { key = "sb", desc = "find & replace buffer", group = "search", run = call("charm.ui.replace", "open_buffer") },
  { key = "sW", desc = "replace word under cursor", group = "search", run = call("charm.ui.replace", "open_word") },
  { key = "ss", desc = "document symbols", group = "search", run = call("charm.lang.lsp", "symbols") },
  { key = "sS", desc = "workspace symbols", group = "search", run = call("charm.lang.lsp", "workspace_symbols") },
  { key = "sd", desc = "buffer diagnostics", group = "search", run = call("charm.ui.picker", "diagnostics", { bufnr = 0 }) },
  { key = "sD", desc = "workspace diagnostics", group = "search", run = call("charm.ui.picker", "diagnostics") },
  { key = "sk", desc = "keymaps", group = "search", run = call("charm.ui.picker", "keymaps") },
  { key = "sc", desc = "commands", group = "search", run = call("charm.ui.picker", "commands") },
  { key = "sh", desc = "highlights", group = "search", run = call("charm.ui.picker", "highlights") },
  { key = "sm", desc = "marks", group = "search", run = call("charm.ui.picker", "marks") },
  { key = "sj", desc = "jumps", group = "search", run = call("charm.ui.picker", "jumps") },
  { key = "sn", desc = "notification history", group = "search", run = call("charm.ui.notify", "view_history") },

  -- Explorer
  { key = "e", desc = "toggle file tree", group = "explorer", run = call("charm.ui.explorer", "toggle") },
  {
    key = "E",
    desc = "reveal file in tree",
    group = "explorer",
    run = function()
      local ok, exp = pcall(require, "charm.ui.explorer")
      if not ok then
        return
      end
      if type(exp.reveal) == "function" then
        exp.reveal()
      elseif type(exp.open) == "function" then
        exp.open()
      end
    end,
  },

  -- Windows
  { key = "-", alias = { "ws" }, desc = "horizontal split", group = "window", run = call("charm.core.layout", "split_h") },
  { key = "|", alias = { "wv" }, desc = "vertical split", group = "window", run = call("charm.core.layout", "split_v") },
  { key = "wh", desc = "window left", group = "window", run = call("charm.core.layout", "nav", "h") },
  { key = "wj", desc = "window down", group = "window", run = call("charm.core.layout", "nav", "j") },
  { key = "wk", desc = "window up", group = "window", run = call("charm.core.layout", "nav", "k") },
  { key = "wl", desc = "window right", group = "window", run = call("charm.core.layout", "nav", "l") },
  { key = "wH", desc = "move window left", group = "window", run = call("charm.core.layout", "move", "h") },
  { key = "wJ", desc = "move window down", group = "window", run = call("charm.core.layout", "move", "j") },
  { key = "wK", desc = "move window up", group = "window", run = call("charm.core.layout", "move", "k") },
  { key = "wL", desc = "move window right", group = "window", run = call("charm.core.layout", "move", "l") },
  { key = "wx", desc = "swap with next window", group = "window", run = call("charm.core.layout", "swap", 1) },
  { key = "wX", desc = "swap with prev window", group = "window", run = call("charm.core.layout", "swap", -1) },
  { key = "wr", desc = "rotate windows", group = "window", run = call("charm.core.layout", "rotate") },
  { key = "w+", desc = "taller window", group = "window", run = call("charm.core.layout", "resize", "up", 4) },
  { key = "w-", desc = "shorter window", group = "window", run = call("charm.core.layout", "resize", "down", 4) },
  { key = "w>", desc = "wider window", group = "window", run = call("charm.core.layout", "resize", "right", 6) },
  { key = "w<", desc = "narrower window", group = "window", run = call("charm.core.layout", "resize", "left", 6) },
  { key = "wp", desc = "pick window", group = "window", run = call("charm.core.layout", "pick_win") },
  { key = "wd", desc = "close window", group = "window", run = call("charm.core.layout", "close_win") },
  { key = "wo", desc = "close other windows", group = "window", run = call("charm.core.layout", "close_others") },
  { key = "wt", desc = "break window to tab", group = "window", run = call("charm.core.layout", "break_to_tab") },
  { key = "wm", desc = "zoom / restore window", group = "window", run = call("charm.core.layout", "zoom") },
  { key = "w=", desc = "equalize splits", group = "window", run = call("charm.core.layout", "equalize") },
  { key = "ww", desc = "switch window", group = "window", run = function() vim.cmd("wincmd w") end },

  -- Buffers & Sessions
  { key = "bb", alias = { "," }, desc = "buffers", group = "buffer", run = call("charm.ui.picker", "buffers") },
  { key = "bd", desc = "close buffer", group = "buffer", run = call("charm.core.edit", "close") },
  { key = "bo", desc = "close other buffers", group = "buffer", run = close_other_buffers },
  { key = "qs", desc = "restore session", group = "session", run = call("charm.core.session", "restore") },
  { key = "qS", desc = "select session", group = "session", run = call("charm.core.session", "pick") },
  { key = "qq", desc = "quit all", group = "session", run = function() vim.cmd("qa") end },

  -- Code & LSP
  { key = "ca", desc = "code action", group = "code", run = function() vim.lsp.buf.code_action() end },
  { key = "cr", desc = "rename symbol", group = "code", run = function() vim.lsp.buf.rename() end },
  { key = "cf", desc = "format buffer", group = "code", run = call("charm.core.edit", "format") },
  { key = "cl", desc = "lint buffer", group = "code", run = call("charm.core.edit", "lint") },
  { key = "cd", desc = "line diagnostics", group = "code", run = function() vim.diagnostic.open_float() end },
  { key = "ci", desc = "LSP info", group = "code", run = call("charm.lang.lsp", "info") },
  { key = "cp", desc = "context menu", group = "code", run = call("charm.ui.menu", "open") },
  { key = "cT", desc = "treesitter info", group = "code", run = call("charm.lang.treesitter", "info") },
  { key = "cx", desc = "run current file", group = "code", run = call("charm.lang.runner", "run_file") },

  -- Debug (DAP)
  { key = "db", desc = "toggle breakpoint", group = "debug", run = call("charm.lang.dap", "toggle_breakpoint") },
  { key = "dB", desc = "conditional breakpoint", group = "debug", run = call("charm.lang.dap", "conditional_breakpoint") },
  { key = "dc", desc = "continue / start debug", group = "debug", run = call("charm.lang.dap", "continue") },
  { key = "di", desc = "step into", group = "debug", run = call("charm.lang.dap", "step_into") },
  { key = "do", desc = "step out", group = "debug", run = call("charm.lang.dap", "step_out") },
  { key = "dO", desc = "step over", group = "debug", run = call("charm.lang.dap", "step_over") },
  { key = "dC", desc = "run to cursor", group = "debug", run = call("charm.lang.dap", "run_to_cursor") },
  { key = "de", desc = "evaluate expression", group = "debug", run = call("charm.lang.dap", "eval") },
  { key = "dh", desc = "debug hover value", group = "debug", run = call("charm.lang.dap", "hover") },
  { key = "dw", desc = "add watch expression", group = "debug", run = call("charm.lang.dap", "add_watch") },
  { key = "du", desc = "toggle debug UI", group = "debug", run = call("charm.lang.dap", "toggle_ui") },
  { key = "dt", desc = "terminate debug", group = "debug", run = call("charm.lang.dap", "terminate") },
  { key = "dr", desc = "restart debug", group = "debug", run = call("charm.lang.dap", "restart") },
  { key = "dx", desc = "clear breakpoints", group = "debug", run = call("charm.lang.dap", "clear_breakpoints") },

  -- Git
  { key = "G", alias = { "gg" }, desc = "git", group = "git", run = call("charm.tools.forge", "open") },
  { key = "gt", desc = "twig diff viewer", group = "git", run = call("charm.tools.forge", "twig") },
  { key = "gG", desc = "lazygit float", group = "git", run = call("charm.tools.forge", "lazygit") },
  { key = "gs", desc = "git status", group = "git", run = call("charm.ui.picker", "git_status") },
  { key = "gl", desc = "git log", group = "git", run = call("charm.ui.picker", "git_log") },
  { key = "gp", desc = "preview hunk", group = "git", run = call("charm.tools.git", "preview_hunk") },
  { key = "gS", desc = "stage hunk", group = "git", run = call("charm.tools.git", "stage_hunk") },
  { key = "gr", desc = "reset hunk", group = "git", run = call("charm.tools.git", "reset_hunk") },
  { key = "gb", desc = "blame line", group = "git", run = call("charm.tools.git", "blame_line") },
  { key = "gh", desc = "github dashboard", group = "git", run = call("charm.tools.github", "open") },
  { key = "gP", desc = "github pull requests", group = "git", run = call("charm.tools.github", "prs") },
  { key = "gI", desc = "github issues", group = "git", run = call("charm.tools.github", "issues") },
  { key = "gC", desc = "github CI actions", group = "git", run = call("charm.tools.github", "ci") },
  { key = "gD", desc = "github discussions", group = "git", run = call("charm.tools.github", "discussions") },

  -- Terminal
  { key = "tt", desc = "toggle floating terminal", group = "term", run = call("charm.tools.terminal", "toggle_float") },
  { key = "th", desc = "new horizontal terminal", group = "term", run = call("charm.tools.terminal", "new_horizontal") },
  { key = "tv", desc = "new vertical terminal", group = "term", run = call("charm.tools.terminal", "new_vertical") },
  { key = "tH", desc = "hide all terminals", group = "term", run = call("charm.tools.terminal", "hide_all") },
  { key = "tV", desc = "toggle vertical terminal", group = "term", run = call("charm.tools.terminal", "toggle_vertical") },
  { key = "tn", desc = "new terminal", group = "term", run = call("charm.tools.terminal", "new") },
  { key = "tl", desc = "cycle terminal layout", group = "term", run = call("charm.tools.terminal", "cycle_layout") },
  { key = "tr", desc = "rename terminal", group = "term", run = call("charm.tools.terminal", "rename") },
  { key = "tz", desc = "zoom terminal", group = "term", run = call("charm.tools.terminal", "zoom") },
  { key = "tx", desc = "run command in terminal", group = "term", run = call("charm.tools.terminal", "send_prompt") },
  { key = "tL", desc = "send line to terminal", group = "term", run = call("charm.tools.terminal", "send_line") },
  { key = "tS", mode = "v", desc = "send selection to terminal", group = "term", run = call("charm.tools.terminal", "send_selection") },
  {
    key = "ts",
    desc = "select terminal",
    group = "term",
    run = function()
      local ok, term = pcall(require, "charm.tools.terminal")
      if not ok then
        return
      end
      if type(term.pick) == "function" then
        term.pick()
      elseif type(term.select) == "function" then
        term.select()
      end
    end,
  },
  { key = "tk", desc = "kill terminal", group = "term", run = call("charm.tools.terminal", "kill") },

  -- Tests
  { key = "Tr", desc = "run nearest test", group = "test", run = call("charm.lang.runner", "run_test", "nearest") },
  { key = "Tt", desc = "run file tests", group = "test", run = call("charm.lang.runner", "run_test", "file") },
  { key = "Ta", desc = "run all tests", group = "test", run = call("charm.lang.runner", "run_test", "all") },
  { key = "Tl", desc = "re-run last test", group = "test", run = call("charm.lang.runner", "run_test", "last") },
  { key = "To", desc = "toggle test output", group = "test", run = call("charm.lang.runner", "toggle_output") },

  -- AI / Crush
  { key = "k", alias = { "ac" }, desc = "toggle crush sidebar", group = "crush", run = call("charm.tools.crush", "toggle") },
  { key = "aF", desc = "toggle crush float", group = "crush", run = call("charm.tools.crush", "toggle_float") },
  { key = "ap", desc = "prompt crush", group = "crush", run = call("charm.tools.crush", "prompt") },
  { key = "am", desc = "toggle agent mode (coder/plan)", group = "crush", run = call("charm.tools.crush", "toggle_mode") },
  { key = "aP", desc = "cycle permission mode", group = "crush", run = call("charm.tools.crush", "cycle_permission_mode") },
  { key = "ax", desc = "cancel crush run", group = "crush", run = call("charm.tools.crush", "cancel") },
  { key = "an", desc = "new crush session", group = "crush", run = call("charm.tools.crush", "new_session") },
  { key = "as", desc = "switch crush session", group = "crush", run = call("charm.tools.crush", "sessions") },
  { key = "af", desc = "send file to crush", group = "crush", run = call("charm.tools.crush", "send_file") },
  { key = "av", mode = "v", desc = "send selection to crush", group = "crush", run = call("charm.tools.crush", "send_selection") },
  { key = "ad", desc = "send diagnostics to crush", group = "crush", run = call("charm.tools.crush", "send_diagnostics") },

  -- Markdown / Glow & Browser
  { key = "B", desc = "web browser", group = "tools", run = call("charm.tools.browser", "open") },
  { key = "M", alias = { "mr" }, desc = "glow reader", group = "glow", run = call("charm.tools.glow", "read") },
  { key = "ms", desc = "glow markdown stash", group = "glow", run = call("charm.tools.glow", "stash") },
  {
    key = "mm",
    desc = "toggle inline glamour",
    group = "glow",
    run = call("charm.tools.glow", "toggle"),
    state = function()
      return state.get("ui.glamour") == true
    end,
  },

  -- Stateful UI Toggles
  {
    key = "ut",
    desc = "cycle theme",
    group = "ui",
    run = call("charm.theme.theme", "toggle"),
    state = function()
      return require("charm.theme.palette").current().label
    end,
  },
  {
    key = "uT",
    desc = "theme picker",
    group = "ui",
    run = call("charm.theme.theme", "pick"),
    state = function()
      return require("charm.theme.palette").current().label
    end,
  },
  { key = "up", desc = "charmtone swatches", group = "ui", run = call("charm.theme.theme", "swatches") },
  {
    key = "uz",
    desc = "zen mode",
    group = "ui",
    run = call("charm.ui.chrome", "zen"),
    state = function()
      return state.get("ui.zen") == true
    end,
  },
  {
    key = "uf",
    desc = "format on save",
    group = "ui",
    run = call("charm.core.edit", "toggle_format"),
    state = function()
      return state.get("edit.format_on_save") == true
    end,
  },
  {
    key = "uh",
    desc = "inlay hints",
    group = "ui",
    run = call("charm.lang.lsp", "toggle_inlay_hints"),
    state = function()
      return state.get("lsp.inlay_hints") == true
    end,
  },
  {
    key = "ud",
    desc = "diagnostics",
    group = "ui",
    run = call("charm.lang.lsp", "toggle_diagnostics"),
    state = function()
      return state.get("lsp.diagnostics") == true
    end,
  },
  {
    key = "ub",
    desc = "inline git blame",
    group = "ui",
    run = call("charm.tools.git", "toggle_blame"),
    state = function()
      return state.get("ui.blame") == true
    end,
  },
  {
    key = "uw",
    desc = "line wrap",
    group = "ui",
    run = toggle_wrap,
    state = function()
      return state.get("ui.wrap") == true
    end,
  },
  {
    key = "un",
    desc = "relative numbers",
    group = "ui",
    run = toggle_relativenumber,
    state = function()
      return state.get("ui.relativenumber") == true
    end,
  },
  { key = "uu", desc = "undo tree", group = "ui", run = call("charm.core.edit", "undo") },
  { key = "uy", desc = "yank relative path", group = "ui", run = call("charm.core.edit", "yank_path") },
  {
    key = "uP",
    desc = "discord presence",
    group = "ui",
    run = call("charm.tools.presence", "toggle"),
    state = function()
      return state.get("presence.enabled") == true
    end,
  },
  {
    key = "uR",
    desc = "presence privacy",
    group = "ui",
    run = call("charm.tools.presence", "toggle_privacy"),
    state = function()
      return state.get("presence.privacy") == true
    end,
  },
  { key = "uD", desc = "dashboard", group = "ui", run = call("charm.ui.dashboard", "open") },
  { key = "uS", desc = "settings dashboard", group = "ui", run = call("charm.ui.settings", "open") },

  -- Help
  { key = "?", desc = "help", group = "help", run = call("charm.ui.help", "open") },
}

function M.groups()
  return GROUPS
end

function M.registry()
  return registry
end

function M.menu()
  local items = {}
  for _, action in ipairs(registry) do
    local st
    if type(action.state) == "function" then
      local ok, val = pcall(action.state)
      if ok then
        st = format_state(val)
      end
    end
    local key_col = util.pad(action.key, 5)
    local left = key_col .. action.desc
    local pill = st and ("[" .. st .. "]") or ""
    local sub = action.group .. (pill ~= "" and ("  " .. pill) or "")
    local text = util.pad(left, 34) .. (pill ~= "" and pill or action.group)
    items[#items + 1] = {
      label = left,
      text = text,
      sub = sub,
      badge = pill,
      key = action.key,
      group = action.group,
      run = action.run,
    }
  end
  local ran = false
  local function execute(item)
    if ran or not item or type(item.run) ~= "function" then
      return
    end
    ran = true
    item.run()
  end
  require("charm.ui.picker").open({
    title = "command palette",
    items = items,
    hints = {
      { "enter", "run" },
      { "esc", "close" },
    },
    on_select = execute,
    on_close = function(res)
      if res and res.item then
        execute(res.item)
      end
    end,
  })
end

function M.run(key)
  for _, action in ipairs(registry) do
    if action.key == key then
      action.run()
      return true
    end
  end
  return false
end

function M.setup()
  -- Non-normal mode leader maps (normal-mode <leader> is dispatched via whichkey with nowait)
  for _, action in ipairs(registry) do
    local mode = action.mode or "n"
    if mode ~= "n" then
      vim.keymap.set(mode, "<leader>" .. action.key, action.run, { silent = true, desc = action.desc })
      if action.alias then
        for _, al in ipairs(action.alias) do
          vim.keymap.set(mode, "<leader>" .. al, action.run, { silent = true, desc = action.desc })
        end
      end
    end
  end

  -- Command palette
  vim.keymap.set("n", "<C-p>", M.menu, { silent = true, desc = "command palette" })

  -- Instant save
  vim.keymap.set({ "n", "i", "v" }, "<C-s>", function()
    if vim.fn.mode() == "i" then
      vim.cmd("stopinsert")
    end
    write_file()
  end, { silent = true, desc = "save file" })

  -- Effortless Help
  vim.keymap.set("n", "g?", call("charm.ui.help", "open"), { silent = true, desc = "help" })
  vim.keymap.set("n", "<F1>", call("charm.ui.help", "open"), { silent = true, desc = "help" })

  -- Debug function keys (Normal mode)
  vim.keymap.set("n", "<F5>", call("charm.lang.dap", "continue"), { silent = true, desc = "debug: continue / start" })
  vim.keymap.set("n", "<F9>", call("charm.lang.dap", "toggle_breakpoint"), { silent = true, desc = "debug: toggle breakpoint" })
  vim.keymap.set("n", "<F10>", call("charm.lang.dap", "step_over"), { silent = true, desc = "debug: step over" })
  vim.keymap.set("n", "<F11>", call("charm.lang.dap", "step_into"), { silent = true, desc = "debug: step into" })
  vim.keymap.set("n", "<S-F11>", call("charm.lang.dap", "step_out"), { silent = true, desc = "debug: step out" })

  -- Window navigation & resize
  vim.keymap.set("n", "<C-h>", call("charm.core.layout", "nav", "h"), { silent = true, desc = "window left" })
  vim.keymap.set("n", "<C-j>", call("charm.core.layout", "nav", "j"), { silent = true, desc = "window down" })
  vim.keymap.set("n", "<C-k>", call("charm.core.layout", "nav", "k"), { silent = true, desc = "window up" })
  vim.keymap.set("n", "<C-l>", call("charm.core.layout", "nav", "l"), { silent = true, desc = "window right" })
  vim.keymap.set("n", "<C-Up>", "<cmd>resize +2<CR>", { silent = true, desc = "increase window height" })
  vim.keymap.set("n", "<C-Down>", "<cmd>resize -2<CR>", { silent = true, desc = "decrease window height" })
  vim.keymap.set("n", "<C-Left>", "<cmd>vertical resize -2<CR>", { silent = true, desc = "decrease window width" })
  vim.keymap.set("n", "<C-Right>", "<cmd>vertical resize +2<CR>", { silent = true, desc = "increase window width" })

  -- Buffer navigation
  vim.keymap.set("n", "<S-h>", function()
    if require("charm.core.layout").is_float_win(0) then
      return
    end
    require("charm.core.layout").prev_buf()
  end, { silent = true, desc = "prev buffer" })
  vim.keymap.set("n", "<S-l>", function()
    if require("charm.core.layout").is_float_win(0) then
      return
    end
    require("charm.core.layout").next_buf()
  end, { silent = true, desc = "next buffer" })
  vim.keymap.set("n", "[b", call("charm.core.layout", "prev_buf"), { silent = true, desc = "prev buffer" })
  vim.keymap.set("n", "]b", call("charm.core.layout", "next_buf"), { silent = true, desc = "next buffer" })

  -- Diagnostic & git hunk navigation
  vim.keymap.set("n", "]d", function()
    vim.diagnostic.jump({ count = 1, float = true })
  end, { silent = true, desc = "next diagnostic" })
  vim.keymap.set("n", "[d", function()
    vim.diagnostic.jump({ count = -1, float = true })
  end, { silent = true, desc = "prev diagnostic" })
  vim.keymap.set("n", "]c", call("charm.tools.git", "jump", 1), { silent = true, desc = "next git hunk" })
  vim.keymap.set("n", "[c", call("charm.tools.git", "jump", -1), { silent = true, desc = "prev git hunk" })

  -- Clear search highlight & LSP references
  vim.keymap.set("n", "<Esc>", function()
    vim.cmd.nohlsearch()
    pcall(vim.lsp.buf.clear_references)
  end, { silent = true, desc = "clear search highlight" })

  -- Focus/toggle Crush panel from normal, insert, and terminal modes
  vim.keymap.set({ "n", "i", "t" }, "<C-.>", function()
    local mode = vim.fn.mode()
    if mode == "t" then
      vim.cmd("stopinsert")
    end
    vim.schedule(function()
      require("charm.tools.crush").focus()
    end)
  end, { silent = true, desc = "focus/toggle crush panel" })

  -- User commands
  vim.api.nvim_create_user_command("Charm", M.menu, {})
  vim.api.nvim_create_user_command("CharmFiles", call("charm.ui.picker", "files"), {})
  vim.api.nvim_create_user_command("CharmGrep", function(o)
    local ok, picker = pcall(require, "charm.ui.picker")
    if ok and type(picker.grep) == "function" then
      picker.grep(o.args)
    end
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("CharmTheme", function(o)
    if o.args ~= "" then
      require("charm.theme.theme").set(o.args)
    else
      require("charm.theme.theme").pick()
    end
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("CharmPalette", call("charm.theme.theme", "swatches"), {})
  vim.api.nvim_create_user_command("CharmHelp", call("charm.ui.help", "open"), {})
  vim.api.nvim_create_user_command("CharmExplorer", call("charm.ui.explorer", "toggle"), {})
  vim.api.nvim_create_user_command("CharmForge", call("charm.tools.forge", "open"), {})
  vim.api.nvim_create_user_command("CharmGitHub", function(o)
    local ok, gh = pcall(require, "charm.tools.github")
    if ok and type(gh.open) == "function" then
      gh.open(o.args ~= "" and o.args or nil)
    end
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("CharmGlow", function(o)
    if o.args == "stash" then
      call("charm.tools.glow", "stash")()
    else
      call("charm.tools.glow", "read")()
    end
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("CharmDashboard", call("charm.ui.dashboard", "open"), {})
  vim.api.nvim_create_user_command("CharmRun", call("charm.lang.runner", "run_file"), {})
  vim.api.nvim_create_user_command("CharmTest", function(o)
    local scope = o.args ~= "" and o.args or "nearest"
    call("charm.lang.runner", "run_test", scope)()
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("CharmSession", function(o)
    if o.args == "save" then
      require("charm.core.session").save()
    elseif o.args == "restore" then
      require("charm.core.session").restore()
    else
      require("charm.core.session").pick()
    end
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("CharmNotifications", call("charm.ui.notify", "view_history"), {})
  vim.api.nvim_create_user_command("CharmDebug", call("charm.lang.dap", "toggle_ui"), {})
  vim.api.nvim_create_user_command("CharmMenu", call("charm.ui.menu", "open"), {})
  vim.api.nvim_create_user_command("CharmBrowse", function(o)
    local ok, browser = pcall(require, "charm.tools.browser")
    if ok and type(browser.open) == "function" then
      browser.open(o.args ~= "" and o.args or nil)
    end
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("CharmTSInfo", call("charm.lang.treesitter", "info"), {})
  vim.api.nvim_create_user_command("CharmSettings", function(o)
    local ok, settings = pcall(require, "charm.ui.settings")
    if ok and type(settings.open) == "function" then
      settings.open(o.args ~= "" and o.args or nil)
    end
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("CharmPresence", function(o)
    local ok, presence = pcall(require, "charm.tools.presence")
    if not ok or type(presence) ~= "table" then
      return
    end
    local arg = vim.trim(o.args or "")
    if arg == "toggle" then
      presence.toggle()
    elseif arg == "on" then
      state.set("presence.enabled", true)
      presence.connect()
    elseif arg == "off" then
      state.set("presence.enabled", false)
      presence.disconnect()
    elseif arg == "privacy" then
      presence.toggle_privacy()
    elseif arg == "reconnect" then
      presence.reconnect()
    else
      local st = presence.status()
      require("charm.ui.notify").push(st.summary or "Discord Presence", st.connected and "okay" or "info")
    end
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("CharmPresenceToggle", call("charm.tools.presence", "toggle"), {})
  vim.api.nvim_create_user_command("CharmPresencePrivacy", call("charm.tools.presence", "toggle_privacy"), {})
  vim.api.nvim_create_user_command("CharmPresenceStatus", function()
    local ok, presence = pcall(require, "charm.tools.presence")
    if ok and type(presence.status) == "function" then
      local st = presence.status()
      require("charm.ui.notify").push(st.summary or "Discord Presence", st.connected and "okay" or "info")
    end
  end, {})
  vim.api.nvim_create_user_command("CharmPresenceReconnect", call("charm.tools.presence", "reconnect"), {})

  -- LazyVim-style Crush Which-Key dispatcher (owns Normal-mode <leader> with nowait)
  require("charm.ui.whichkey").setup(GROUPS, registry, { menu = M.menu })
end

return M
