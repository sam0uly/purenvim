local float = require("charm.float")

local M = {}

local STATIC = {
  { title = "move", rows = {
    { "h j k l", "left down up right" },
    { "gd", "definition" },
    { "gr", "references" },
    { "K", "hover" },
    { "]d  [d", "next / prev diagnostic" },
    { "]c  [c", "next / prev hunk" },
    { "spc k", "crush" },
    { "y a n", "allow session deny" },
    { "gcc", "comment line" },
    { "alt-j  alt-k", "move line" },
  } },
}

function M.open()
  local keys = require("charm.keys").registry()
  local lines = { "" }
  local marks = {}
  local function add(text, group, key_w)
    lines[#lines + 1] = text
    marks[#marks + 1] = { row = #lines, group = group, key_w = key_w }
  end
  add("  neovim, glamorous.", "CharmSecondary", 0)
  add("  pepper · charple · dolly", "CharmFaint", 0)
  add("", nil, 0)
  local groups = {}
  for _, action in ipairs(keys) do
    groups[action.group] = groups[action.group] or {}
    table.insert(groups[action.group], action)
  end
  for _, name in ipairs({ "find", "code", "git", "file", "meta" }) do
    local rows = groups[name]
    if rows then
      add("  " .. name, "CharmSection", 0)
      for _, action in ipairs(rows) do
        local key = "spc " .. action.key
        add(string.format("  %-12s %s", key, action.desc), "CharmHintKey", 14)
      end
      add("", nil, 0)
    end
  end
  for _, section in ipairs(STATIC) do
    add("  " .. section.title, "CharmSection", 0)
    for _, row in ipairs(section.rows) do
      add(string.format("  %-12s %s", row[1], row[2]), "CharmHintKey", 14)
    end
    add("", nil, 0)
  end
  add("  esc closes this. space opens the menu.", "CharmFaint", 0)
  local height = math.min(#lines, math.max(12, vim.o.lines - 6))
  local buf, win = float.open({
    title = "help",
    lines = lines,
    width = math.min(62, vim.o.columns - 6),
    height = height,
    filetype = "charm_help",
    zindex = 65,
    hints = {
      { "j/k", "scroll" },
      { "q", "close" },
    },
  })
  float.scrim_push()
  local ns = vim.api.nvim_create_namespace("charm_help")
  for _, mark in ipairs(marks) do
    if mark.group and mark.key_w and mark.key_w > 0 then
      local line = lines[mark.row] or ""
      local end_col = math.min(mark.key_w, #line)
      if end_col > 0 then
        vim.api.nvim_buf_set_extmark(buf, ns, mark.row - 1, 0, {
          end_col = end_col,
          hl_group = mark.group,
        })
      end
    elseif mark.group then
      vim.api.nvim_buf_set_extmark(buf, ns, mark.row - 1, 0, {
        end_row = mark.row,
        hl_group = mark.group,
      })
    end
  end
  local function close()
    float.close(win)
    float.scrim_pop()
  end
  vim.keymap.set("n", "q", close, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<esc>", close, { buffer = buf, nowait = true })
end

return M
