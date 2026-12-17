local util = require("charm.core.util")
local state = require("charm.core.state")

local M = {}

local discovered_dirs = {}
local stacks = {}

local FUNCTION_NODES = {
  function_declaration = true,
  function_definition = true,
  method_declaration = true,
  function_item = true,
  arrow_function = true,
  function_expression = true,
}

local CLASS_NODES = {
  class_declaration = true,
  class_definition = true,
  struct_specifier = true,
  type_declaration = true,
  struct_item = true,
  impl_item = true,
}

local PARAM_NODES = {
  parameter_declaration = true,
  formal_parameter = true,
  argument = true,
}

local BODY_TYPES = {
  block = true,
  compound_statement = true,
  statement_block = true,
  function_body = true,
  class_body = true,
  declaration_list = true,
  field_declaration_list = true,
  struct_body = true,
  body = true,
}

local function ast_enabled()
  return state.get("lang.treesitter_ast") ~= false
end

local function syntax_engine()
  local eng = state.get("lang.syntax_engine")
  if eng == "crayon" or eng == "treesitter" or eng == "builtin" or eng == "auto" then
    return eng
  end
  return "auto"
end

local function should_ts_highlight()
  local engine = syntax_engine()
  if engine == "treesitter" then
    return true
  end
  if engine == "crayon" or engine == "builtin" then
    return false
  end
  -- "auto": highlight with Treesitter only when Crayon is unavailable
  local ok, crayon = pcall(require, "charm.lang.crayon")
  if ok and type(crayon.available) == "function" and crayon.available() then
    return false
  end
  return true
end

local function add_rtp_if_exists(dir)
  if not dir or dir == "" or vim.fn.isdirectory(dir) == 0 then
    return false
  end
  local real = vim.uv.fs_realpath(dir) or dir
  for _, existing in ipairs(vim.api.nvim_list_runtime_paths()) do
    local er = vim.uv.fs_realpath(existing) or existing
    if er == real then
      discovered_dirs[#discovered_dirs + 1] = real
      return true
    end
  end
  vim.opt.runtimepath:append(real)
  discovered_dirs[#discovered_dirs + 1] = real
  return true
end

local function discover_parser_dirs()
  discovered_dirs = {}
  local home = vim.env.HOME or vim.fn.expand("~")
  local candidates = {
    vim.fn.stdpath("data") .. "/site",
    home .. "/.local/share/nvim/site",
    home .. "/.local/share/nvim/lazy/nvim-treesitter",
  }
  if vim.env.XDG_DATA_HOME and vim.env.XDG_DATA_HOME ~= "" then
    candidates[#candidates + 1] = vim.env.XDG_DATA_HOME .. "/nvim/site"
    candidates[#candidates + 1] = vim.env.XDG_DATA_HOME .. "/nvim/lazy/nvim-treesitter"
  end

  local seen = {}
  for _, dir in ipairs(candidates) do
    local key = vim.uv.fs_realpath(dir) or dir
    if not seen[key] then
      seen[key] = true
      add_rtp_if_exists(dir)
    end
  end
end

local function same_range(a, b)
  if not a or not b then
    return false
  end
  local asr, asc, aer, aec = a:range()
  local bsr, bsc, ber, bec = b:range()
  return asr == bsr and asc == bsc and aer == ber and aec == bec
end

local function clamp_pos(buf, row0, col0)
  local line_count = math.max(1, vim.api.nvim_buf_line_count(buf))
  local row1 = math.max(1, math.min(row0 + 1, line_count))
  local line = vim.api.nvim_buf_get_lines(buf, row1 - 1, row1, false)[1] or ""
  local max_col = math.max(0, #line - 1)
  local col = math.max(0, math.min(col0, max_col))
  return row1, col
end

local function select_range(buf, sr, sc, er, ec)
  local end_row0, end_col0 = er, ec
  if end_col0 == 0 and end_row0 > sr then
    end_row0 = end_row0 - 1
    local prev_line = vim.api.nvim_buf_get_lines(buf, end_row0, end_row0 + 1, false)[1] or ""
    end_col0 = math.max(0, #prev_line - 1)
  else
    end_col0 = math.max(0, end_col0 - 1)
  end

  local srow, scol = clamp_pos(buf, sr, sc)
  local erow, ecol = clamp_pos(buf, end_row0, end_col0)

  local mode = vim.api.nvim_get_mode().mode
  if mode == "v" or mode == "V" or mode == "\22" then
    local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
    vim.api.nvim_feedkeys(esc, "nx", false)
  end

  vim.fn.setpos("'<", { 0, srow, scol + 1, 0 })
  vim.fn.setpos("'>", { 0, erow, ecol + 1, 0 })
  vim.api.nvim_win_set_cursor(0, { srow, scol })
  vim.cmd("normal! v")
  vim.api.nvim_win_set_cursor(0, { erow, ecol })
end

local function select_node(buf, node)
  if not node then
    return
  end
  local sr, sc, er, ec = node:range()
  select_range(buf, sr, sc, er, ec)
end

local function find_ancestor(node, types)
  local cur = node
  while cur do
    if types[cur:type()] then
      return cur
    end
    cur = cur:parent()
  end
  return nil
end

local function find_body_node(node)
  local body = node:field("body")
  if type(body) == "table" and body[1] then
    return body[1]
  end
  for child in node:iter_children() do
    if child:named() and BODY_TYPES[child:type()] then
      return child
    end
  end
  return nil
end

local function inner_body_range(node)
  local body = find_body_node(node)
  if not body then
    return node:range()
  end
  local first, last
  for child in body:iter_children() do
    if child:named() then
      if not first then
        first = child
      end
      last = child
    end
  end
  if first and last then
    local sr, sc = first:start()
    local er, ec = last:end_()
    return sr, sc, er, ec
  end
  local sr, sc, er, ec = body:range()
  local line = vim.api.nvim_buf_get_lines(0, sr, sr + 1, false)[1] or ""
  if line:sub(sc + 1, sc + 1) == "{" and (er > sr or ec > sc + 2) then
    return sr, sc + 1, er, math.max(0, ec - 1)
  end
  return sr, sc, er, ec
end

local function get_node_at_cursor(buf)
  local ok, node = pcall(vim.treesitter.get_node, { bufnr = buf, ignore_injections = false })
  if ok and node then
    return node
  end
  local ok2, node2 = pcall(vim.treesitter.get_node, { bufnr = buf })
  if ok2 and node2 then
    return node2
  end
  return nil
end

local function select_textobject(kind, inner)
  if not ast_enabled() then
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  local node = get_node_at_cursor(buf)
  if not node then
    return
  end
  local types = kind == "function" and FUNCTION_NODES
    or kind == "class" and CLASS_NODES
    or PARAM_NODES
  local target = find_ancestor(node, types)
  if not target then
    return
  end

  local sr, sc, er, ec = target:range()
  if inner then
    if kind == "function" or kind == "class" then
      sr, sc, er, ec = inner_body_range(target)
    end
  elseif kind == "param" then
    local next_sib = target:next_sibling()
    if next_sib and not next_sib:named() and next_sib:type() == "," then
      er, ec = next_sib:end_()
    else
      local prev_sib = target:prev_sibling()
      if prev_sib and not prev_sib:named() and prev_sib:type() == "," then
        sr, sc = prev_sib:start()
      end
    end
  end

  select_range(buf, sr, sc, er, ec)
end

local function get_visual_node(buf)
  local ok_parser, parser = pcall(vim.treesitter.get_parser, buf)
  if not ok_parser or not parser then
    return get_node_at_cursor(buf)
  end
  local s = vim.fn.getpos("v")
  local e = vim.fn.getpos(".")
  local sr, sc = s[2] - 1, s[3] - 1
  local er, ec = e[2] - 1, e[3]
  if sr > er or (sr == er and sc > ec) then
    sr, sc, er, ec = er, math.max(0, ec - 1), sr, sc + 1
  end
  local ok, node = pcall(function()
    return parser:named_node_for_range({ sr, sc, er, ec }, { ignore_injections = false })
  end)
  if ok and node then
    return node
  end
  return get_node_at_cursor(buf)
end

function M.init_selection()
  local buf = vim.api.nvim_get_current_buf()
  local node = get_node_at_cursor(buf)
  if not node then
    require("charm.ui.notify").push("no treesitter node at cursor", "info")
    return
  end
  stacks[buf] = { node }
  select_node(buf, node)
end

function M.node_incremental()
  local mode = vim.api.nvim_get_mode().mode
  if mode ~= "v" and mode ~= "V" and mode ~= "\22" then
    M.init_selection()
    return
  end

  local buf = vim.api.nvim_get_current_buf()
  local stack = stacks[buf]
  local cur = stack and stack[#stack] or nil
  if not cur then
    cur = get_visual_node(buf)
    if not cur then
      return
    end
    stack = { cur }
    stacks[buf] = stack
  end

  local parent = cur:parent()
  while parent and same_range(parent, cur) do
    parent = parent:parent()
  end

  if not parent then
    return
  end

  stack[#stack + 1] = parent
  select_node(buf, parent)
end

function M.node_decremental()
  local buf = vim.api.nvim_get_current_buf()
  local stack = stacks[buf]
  if not stack or #stack <= 1 then
    return
  end
  table.remove(stack)
  local prev = stack[#stack]
  if prev then
    select_node(buf, prev)
  end
end

local function list_installed_parsers()
  local found = {}
  local names = {}
  for _, rtp in ipairs(vim.api.nvim_list_runtime_paths()) do
    local pdir = rtp .. "/parser"
    if vim.fn.isdirectory(pdir) == 1 then
      local handle = vim.uv.fs_scandir(pdir)
      if handle then
        while true do
          local name, ftype = vim.uv.fs_scandir_next(handle)
          if not name then
            break
          end
          if ftype == "file" or ftype == "link" then
            local lang = name:match("^(.+)%.so$") or name:match("^(.+)%.dylib$") or name:match("^(.+)%.dll$")
            if lang and not found[lang] then
              found[lang] = pdir .. "/" .. name
              names[#names + 1] = lang
            end
          end
        end
      end
    end
  end
  table.sort(names)
  return names, found
end

function M.info()
  local cur_buf = vim.api.nvim_get_current_buf()
  local ft = vim.bo[cur_buf].filetype
  local lang = ft ~= "" and (vim.treesitter.language.get_lang(ft) or ft) or ""
  local active = vim.treesitter.highlighter and vim.treesitter.highlighter.active[cur_buf] ~= nil
  local ok_p, parser = pcall(vim.treesitter.get_parser, cur_buf)
  local parser_attached = ok_p and parser ~= nil
  local win = vim.api.nvim_get_current_win()
  local fold_method = vim.wo[win].foldmethod
  local fold_expr = vim.wo[win].foldexpr

  local parsers, paths = list_installed_parsers()

  local lines = {}
  local function add(s)
    lines[#lines + 1] = s
  end

  add("  Active Buffer #" .. cur_buf)
  add("  " .. string.rep("─", 60))
  add("  filetype:    " .. (ft ~= "" and ft or "(none)"))
  add("  language:    " .. (lang ~= "" and lang or "(none)"))
  add("  engine:      " .. syntax_engine())
  add("  ast:         " .. (ast_enabled() and (parser_attached and "● attached" or "○ no parser") or "○ disabled"))
  add("  highlighter: " .. (active and "● active" or "○ inactive"))
  add("  folding:     " .. fold_method .. (fold_method == "expr" and (" (" .. fold_expr .. ")") or ""))
  add("")

  add("  Discovered Parser Paths (" .. #discovered_dirs .. ")")
  add("  " .. string.rep("─", 60))
  if #discovered_dirs == 0 then
    add("  (none found)")
  else
    for _, dir in ipairs(discovered_dirs) do
      add("  • " .. util.relpath(dir))
    end
  end
  add("")

  add("  Installed Parsers (" .. #parsers .. ")")
  add("  " .. string.rep("─", 60))
  if #parsers == 0 then
    add("  No compiled parsers found in runtimepath.")
  else
    -- Group in tidy 4-column rows
    local cols = 4
    local col_w = 15
    for i = 1, #parsers, cols do
      local row = { "  " }
      for c = 0, cols - 1 do
        local name = parsers[i + c]
        if name then
          local mark = (name == lang and active) and "● " or "  "
          row[#row + 1] = util.pad(mark .. name, col_w)
        end
      end
      add(table.concat(row))
    end
    if lang ~= "" and paths[lang] then
      add("")
      add("  active parser binary: " .. paths[lang])
    end
  end

  require("charm.ui.modal").viewer({
    title = "treesitter",
    lines = lines,
    width = math.min(72, vim.o.columns - 6),
    wrap = false,
    hints = {
      { "j/k", "scroll" },
      { "y", "yank" },
      { "q / esc", "close" },
    },
  })
end

local function set_ts_folding(buf, enable)
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
      if enable then
        vim.wo[win].foldmethod = "expr"
        vim.wo[win].foldexpr = "v:lua.vim.treesitter.foldexpr()"
      elseif vim.wo[win].foldexpr == "v:lua.vim.treesitter.foldexpr()" then
        vim.wo[win].foldmethod = "indent"
        vim.wo[win].foldexpr = "0"
      end
    end
  end
end

local function enable_for_buffer(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if vim.bo[buf].buftype ~= "" then
    return
  end
  local ft = vim.bo[buf].filetype
  if ft == "" or ft:sub(1, 6) == "charm_" then
    return
  end

  local want_hl = should_ts_highlight()
  local want_ast = ast_enabled()

  if want_hl then
    local ok = pcall(vim.treesitter.start, buf)
    if ok then
      set_ts_folding(buf, want_ast)
    else
      set_ts_folding(buf, false)
      pcall(function()
        vim.bo[buf].syntax = ft
      end)
    end
    return
  end

  -- Crayon or builtin owns highlighting: stop Treesitter highlighter if active
  if vim.treesitter.highlighter and vim.treesitter.highlighter.active[buf] then
    pcall(vim.treesitter.stop, buf)
  end

  -- If builtin engine is explicitly selected, ensure built-in syntax is active
  if syntax_engine() == "builtin" and vim.bo[buf].syntax == "" then
    pcall(function()
      vim.bo[buf].syntax = ft
    end)
  end

  -- Structural AST features only (without starting the highlighter)
  if want_ast then
    local ok, parser = pcall(vim.treesitter.get_parser, buf)
    if ok and parser then
      set_ts_folding(buf, true)
    else
      set_ts_folding(buf, false)
    end
  else
    set_ts_folding(buf, false)
  end
end

function M.refresh_all()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      enable_for_buffer(buf)
    end
  end
end

local function register_textobjects()
  local textobjects = {
    { "af", "function", false, "Treesitter around function" },
    { "if", "function", true, "Treesitter inside function" },
    { "ac", "class", false, "Treesitter around class/struct" },
    { "ic", "class", true, "Treesitter inside class/struct" },
    { "aa", "param", false, "Treesitter around parameter/argument" },
    { "ia", "param", true, "Treesitter inside parameter/argument" },
  }
  for _, item in ipairs(textobjects) do
    local lhs, kind, inner, desc = item[1], item[2], item[3], item[4]
    vim.keymap.set({ "o", "x" }, lhs, function()
      select_textobject(kind, inner)
    end, { desc = desc, silent = true })
  end
end

function M.setup()
  discover_parser_dirs()

  local group = vim.api.nvim_create_augroup("charm_treesitter", { clear = true })

  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    callback = function(args)
      enable_for_buffer(args.buf)
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(args)
      stacks[args.buf] = nil
    end,
  })

  -- Incremental AST node selection keymaps
  vim.keymap.set("n", "<C-space>", function()
    M.init_selection()
  end, { desc = "Treesitter init selection", silent = true })

  vim.keymap.set("x", "<C-space>", function()
    M.node_incremental()
  end, { desc = "Treesitter expand selection", silent = true })

  vim.keymap.set("x", "<BS>", function()
    M.node_decremental()
  end, { desc = "Treesitter shrink selection", silent = true })

  -- Structural AST textobjects (af/if, ac/ic, aa/ia)
  register_textobjects()

  -- Enable immediately for any already-loaded file buffers
  M.refresh_all()
end

return M
