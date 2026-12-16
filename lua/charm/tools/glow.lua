local float = require("charm.ui.float")
local layout = require("charm.core.layout")
local palette = require("charm.theme.palette")
local state = require("charm.core.state")
local util = require("charm.core.util")

local M = {}

local ns = vim.api.nvim_create_namespace("charm_glow")
local group = vim.api.nvim_create_augroup("charm_glow", { clear = true })
local render_timer = nil

local TARGET_FT = {
  markdown = true,
  mdx = true,
  charm_crush = true,
  charm_glow = true,
}

local function is_enabled()
  return state.get("ui.glamour") ~= false
end

local function is_target(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  return TARGET_FT[vim.bo[buf].filetype] == true
end

local function stop_render_timer()
  if render_timer then
    pcall(function()
      render_timer:stop()
      if not render_timer:is_closing() then
        render_timer:close()
      end
    end)
    render_timer = nil
  end
end

local function schedule_render(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if not render_timer or render_timer:is_closing() then
    render_timer = vim.uv.new_timer()
  else
    pcall(function()
      render_timer:stop()
    end)
  end
  render_timer:start(60, 0, vim.schedule_wrap(function()
    if vim.api.nvim_buf_is_valid(buf) and is_target(buf) then
      M.render_buf(buf)
    end
  end))
end

local function buf_win_width(buf)
  local wins = vim.fn.win_findbuf(buf)
  if wins and wins[1] and vim.api.nvim_win_is_valid(wins[1]) then
    return math.max(24, vim.api.nvim_win_get_width(wins[1]) - 2)
  end
  return 72
end

local function ensure_conceal(buf)
  local wins = vim.fn.win_findbuf(buf)
  for _, win in ipairs(wins or {}) do
    if vim.api.nvim_win_is_valid(win) then
      if vim.wo[win].conceallevel < 2 then
        vim.wo[win].conceallevel = 2
      end
      if vim.wo[win].concealcursor == "" then
        vim.wo[win].concealcursor = "nc"
      end
    end
  end
end

local function render_inline(buf, row, line)
  local pos = 1
  while true do
    local s, e = line:find("`[^`]+`", pos)
    if not s then
      break
    end
    vim.api.nvim_buf_set_extmark(buf, ns, row, s - 1, {
      end_col = e,
      hl_group = "CharmGlowCode",
      priority = 90,
    })
    pos = e + 1
  end

  pos = 1
  while true do
    local s, e = line:find("%[[^%]]+%]%([^%)]+%)", pos)
    if not s then
      break
    end
    vim.api.nvim_buf_set_extmark(buf, ns, row, s - 1, {
      end_col = e,
      hl_group = "CharmGlowLink",
      priority = 85,
    })
    pos = e + 1
  end
end

function M.render_buf(buf, opts)
  buf = buf or vim.api.nvim_get_current_buf()
  opts = opts or {}
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if not opts.force and not is_target(buf) then
    return
  end

  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)

  if not opts.force and not is_enabled() then
    return
  end

  local count = vim.api.nvim_buf_line_count(buf)
  if count == 0 or count > 4000 then
    return
  end

  ensure_conceal(buf)

  local skip_row = -1
  if not opts.force and vim.api.nvim_get_current_buf() == buf then
    local mode = vim.fn.mode()
    if mode:match("^[iR]") then
      local ok, cur = pcall(vim.api.nvim_win_get_cursor, 0)
      if ok and cur then
        skip_row = cur[1] - 1
      end
    end
  end

  local win_w = buf_win_width(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, count, false)
  local in_code = false
  local fence_char = nil
  local fence_len = 0

  for i, line in ipairs(lines) do
    local row = i - 1

    if in_code then
      vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
        line_hl_group = "CharmGlowCodeBlock",
        priority = 60,
      })
      local close_fence = line:match("^%s*(" .. fence_char .. "+)%s*$")
      if close_fence and #close_fence >= fence_len then
        if row ~= skip_row then
          vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
            virt_text = { { string.rep("─", math.min(win_w, 48)), "CharmGlowRule" } },
            virt_text_pos = "overlay",
            priority = 110,
          })
        end
        in_code = false
        fence_char = nil
        fence_len = 0
      end
    else
      local indent, fence, rest = line:match("^(%s*)(```+)(.*)$")
      if not fence then
        indent, fence, rest = line:match("^(%s*)(~~~+)(.*)$")
      end

      if fence then
        in_code = true
        fence_char = fence:sub(1, 1)
        fence_len = #fence
        vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
          line_hl_group = "CharmGlowCodeBlock",
          priority = 60,
        })
        if row ~= skip_row then
          local lang = vim.trim((rest or ""):match("^([^%s]+)") or "")
          local label = lang ~= "" and (" ◈ " .. lang .. " ") or " ◈ code "
          local pad = math.max(0, #line - util.display_width(label))
          vim.api.nvim_buf_set_extmark(buf, ns, row, #indent, {
            virt_text = {
              { label, "CharmBadge" },
              { string.rep(" ", pad), "CharmGlowCodeBlock" },
            },
            virt_text_pos = "overlay",
            priority = 110,
          })
        end
      elseif row ~= skip_row then
        local hashes, title = line:match("^(#+)%s+(.+)$")
        if hashes and title then
          local level = math.min(#hashes, 6)
          local hl_group = "CharmGlowH" .. level
          if level == 1 then
            vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
              end_col = #hashes + 1,
              conceal = "",
              priority = 95,
            })
            vim.api.nvim_buf_set_extmark(buf, ns, row, #hashes + 1, {
              end_col = #line,
              hl_group = "CharmGlowH1",
              priority = 100,
            })
          else
            vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
              end_col = #hashes,
              hl_group = "CharmFaint",
              priority = 95,
            })
            vim.api.nvim_buf_set_extmark(buf, ns, row, #hashes, {
              end_col = #line,
              hl_group = hl_group,
              priority = 100,
            })
          end
        elseif line:match("^%s*([%-%*_])%s*%1%s*%1[%-%*_%s]*$") then
          local rule = string.rep("─", math.max(20, win_w))
          vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
            virt_text = { { rule, "CharmGlowRule" } },
            virt_text_pos = "overlay",
            priority = 100,
          })
        elseif line:match("^%s*>") then
          local q_indent = line:match("^(%s*)>")
          local col = #q_indent
          vim.api.nvim_buf_set_extmark(buf, ns, row, col, {
            virt_text = { { "│", "CharmRail" } },
            virt_text_pos = "overlay",
            priority = 100,
          })
          if col + 1 < #line then
            vim.api.nvim_buf_set_extmark(buf, ns, row, col + 1, {
              end_col = #line,
              hl_group = "CharmGlowQuote",
              priority = 80,
            })
          end
          render_inline(buf, row, line)
        else
          local cb_prefix = line:match("^(%s*[-*+]%s+%[[ xX]%])%s+")
          if cb_prefix then
            local cb_indent = cb_prefix:match("^(%s*)") or ""
            local col = #cb_indent
            local cb_state = cb_prefix:match("%[([ xX])%]")
            local checked = cb_state == "x" or cb_state == "X"
            local icon = checked and "✓" or "○"
            local hl_group = checked and "CharmGlowCheck" or "CharmMuted"
            local end_col = math.min(#line, #cb_prefix)
            vim.api.nvim_buf_set_extmark(buf, ns, row, col, {
              end_col = end_col,
              conceal = "",
              virt_text = { { icon, hl_group } },
              virt_text_pos = "inline",
              priority = 100,
            })
            if checked and end_col < #line then
              vim.api.nvim_buf_set_extmark(buf, ns, row, end_col, {
                end_col = #line,
                hl_group = "CharmMuted",
                priority = 75,
              })
            end
            render_inline(buf, row, line)
          else
            local li_indent = line:match("^(%s*)[%-%*]%s+")
            if li_indent then
              local col = #li_indent
              vim.api.nvim_buf_set_extmark(buf, ns, row, col, {
                virt_text = { { "•", "CharmSecondary" } },
                virt_text_pos = "overlay",
                priority = 100,
              })
            end
            render_inline(buf, row, line)
          end
        end
      end
    end
  end
end

local function refresh_all()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and is_target(buf) then
      M.render_buf(buf)
    end
  end
end

function M.toggle()
  local next_val = state.toggle("ui.glamour")
  refresh_all()
  pcall(function()
    require("charm.ui.notify").push("glamour markdown " .. (next_val and "enabled" or "disabled"), "info")
  end)
  return next_val
end

local function open_external_glow(path)
  if not path or path == "" or not util.executable("glow") then
    return
  end
  local width = math.floor(vim.o.columns * 0.82)
  local height = math.floor(vim.o.lines * 0.85)
  local style = palette.current().light and "light" or "dark"
  local term_buf = vim.api.nvim_create_buf(false, true)
  local buf, win = float.open({
    buf = term_buf,
    keep_buftype = true,
    title = "glow · " .. vim.fn.fnamemodify(path, ":t"),
    width = width,
    height = height,
    scrim = true,
    enter = true,
    modifiable = true,
    filetype = "charm_glow",
    hints = {
      { "j/k", "scroll" },
      { "q", "close" },
    },
  })
  if not buf or not win then
    return
  end
  local cmd = { "glow", "-p", "-s", style, "-w", tostring(math.max(40, width - 2)), path }
  vim.api.nvim_win_call(win, function()
    vim.fn.jobstart(cmd, {
      term = true,
      on_exit = function()
        vim.schedule(function()
          float.close(win)
        end)
      end,
    })
  end)
  vim.keymap.set("n", "q", function()
    float.close(win)
  end, { buffer = buf, nowait = true, silent = true })
  vim.cmd("startinsert")
end

function M.read(path_or_buf)
  if not util.has_ui() then
    return
  end

  local lines
  local file_path
  local label = "glow"

  if type(path_or_buf) == "string" and path_or_buf ~= "" then
    file_path = vim.fn.fnamemodify(path_or_buf, ":p")
    if vim.fn.filereadable(file_path) == 0 then
      require("charm.ui.notify").push("cannot read file: " .. path_or_buf, "fail")
      return
    end
    lines = vim.fn.readfile(file_path)
    label = "glow · " .. vim.fn.fnamemodify(file_path, ":t")
  else
    local src = type(path_or_buf) == "number" and path_or_buf or vim.api.nvim_get_current_buf()
    if not vim.api.nvim_buf_is_valid(src) then
      return
    end
    lines = vim.api.nvim_buf_get_lines(src, 0, -1, false)
    local name = vim.api.nvim_buf_get_name(src)
    if name ~= "" then
      file_path = vim.fn.fnamemodify(name, ":p")
      label = "glow · " .. vim.fn.fnamemodify(file_path, ":t")
    end
  end

  if not lines or #lines == 0 then
    lines = { "" }
  end

  local has_glow = file_path ~= nil and util.executable("glow")
  local hints = {
    { "j/k", "scroll" },
    { "/", "search" },
    { "e", "edit" },
  }
  if has_glow then
    hints[#hints + 1] = { "g", "glow" }
  end
  hints[#hints + 1] = { "q", "close" }

  local width = math.floor(vim.o.columns * 0.82)
  local height = math.floor(vim.o.lines * 0.85)
  local buf, win = float.open({
    title = label,
    lines = lines,
    width = width,
    height = height,
    scrim = true,
    enter = true,
    wrap = true,
    modifiable = false,
    filetype = "charm_glow",
    hints = hints,
  })

  vim.wo[win].conceallevel = 2
  vim.wo[win].concealcursor = "nvic"
  vim.wo[win].linebreak = true
  pcall(vim.treesitter.start, buf, "markdown")
  M.render_buf(buf, { force = true })

  local function map(lhs, rhs)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true })
  end

  map("q", function()
    float.close(win)
  end)
  map("<Esc>", function()
    float.close(win)
  end)
  map("j", "gj")
  map("k", "gk")
  map("e", function()
    float.close(win)
    if file_path then
      layout.open_file(file_path, "edit")
    end
  end)
  if has_glow then
    map("g", function()
      float.close(win)
      open_external_glow(file_path)
    end)
  end
end

function M.stash()
  local root = require("charm.tools.git").root() or vim.fn.getcwd()
  local cmd
  if util.executable("rg") then
    cmd = {
      "rg",
      "--files",
      "--glob",
      "*.md",
      "--glob",
      "*.mdx",
      "--glob",
      "!.git",
      "--glob",
      "!**/.git/**",
      "--glob",
      "!**/node_modules/**",
      "--color",
      "never",
    }
  elseif util.executable("fd") then
    cmd = {
      "fd",
      "--type",
      "f",
      "-e",
      "md",
      "-e",
      "mdx",
      "--exclude",
      ".git",
      "--exclude",
      "node_modules",
    }
  else
    cmd = {
      "find",
      ".",
      "-type",
      "f",
      "(",
      "-name",
      "*.md",
      "-o",
      "-name",
      "*.mdx",
      ")",
      "-not",
      "-path",
      "*/.git/*",
      "-not",
      "-path",
      "*/node_modules/*",
    }
  end

  local picker = require("charm.ui.picker").open({
    title = "glow stash",
    loading = true,
    hints = {
      { "enter", "read" },
      { "c-v", "vsplit" },
      { "c-x", "split" },
      { "esc", "close" },
    },
    format = function(item)
      if item.ago and item.ago ~= "" then
        return item.rel .. "  " .. item.ago
      end
      return item.rel
    end,
    preview = function(item)
      if not item or not item.full or vim.fn.filereadable(item.full) == 0 then
        return { "" }, "markdown"
      end
      local lines = vim.fn.readfile(item.full, "", 80)
      return lines, "markdown"
    end,
    on_close = function(res)
      if not res or not res.item then
        return
      end
      local full = res.item.full
      if res.how == "vsplit" or res.how == "split" or res.how == "tab" then
        layout.open_file(full, res.how)
      else
        M.read(full)
      end
    end,
  })
  if not picker then
    return
  end

  picker.job = vim.system(cmd, { cwd = root, text = true }, function(obj)
    vim.schedule(function()
      if picker.closed then
        return
      end
      local items = {}
      local stdout = obj.stdout or ""
      for line in stdout:gmatch("[^\r\n]+") do
        local rel = line:gsub("^%./", "")
        if rel ~= "" then
          local full = root .. "/" .. rel
          local st = vim.uv.fs_stat(full)
          local mtime = st and st.mtime and st.mtime.sec or 0
          items[#items + 1] = {
            text = rel,
            path = rel,
            rel = rel,
            full = full,
            mtime = mtime,
            ago = util.relative_time(mtime),
          }
        end
      end
      table.sort(items, function(a, b)
        if a.mtime == b.mtime then
          return a.rel < b.rel
        end
        return a.mtime > b.mtime
      end)
      picker:set_items(items)
    end)
  end)
end

M.open = M.read

function M.setup()
  vim.api.nvim_create_autocmd({
    "BufEnter",
    "BufWritePost",
    "TextChanged",
    "InsertEnter",
    "InsertLeave",
  }, {
    group = group,
    callback = function(ev)
      if is_target(ev.buf) then
        M.render_buf(ev.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "TextChangedI", "CursorMovedI" }, {
    group = group,
    callback = function(ev)
      if is_target(ev.buf) then
        schedule_render(ev.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = stop_render_timer,
  })

  state.on("ui.glamour", function()
    vim.schedule(refresh_all)
  end)
end

return M
