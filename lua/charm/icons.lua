local M = {}

local GLYPH = {
  file = "\u{f15b}",
  folder = "\u{f07b}",
  folder_open = "\u{f07c}",
  assembly = "\u{e6ab}",
  audio = "\u{f001}",
  binary = "\u{f471}",
  c = "\u{e61e}",
  ["c-header"] = "\u{f0fd}",
  config = "\u{e615}",
  cpp = "\u{e61d}",
  cs = "\u{f81a}",
  css = "\u{e749}",
  csv = "\u{f1c3}",
  dart = "\u{e798}",
  database = "\u{e706}",
  docker = "\u{f308}",
  eslint = "\u{e60e}",
  font = "\u{f031}",
  git = "\u{f1d3}",
  go = "\u{e627}",
  ["go-mod"] = "\u{e627}",
  html = "\u{e736}",
  image = "\u{f1c5}",
  java = "\u{e738}",
  javascript = "\u{e74e}",
  json = "\u{e60b}",
  julia = "\u{e624}",
  key = "\u{f084}",
  kotlin = "\u{e634}",
  license = "\u{f1f9}",
  lock = "\u{f023}",
  lua = "\u{e620}",
  markdown = "\u{e73e}",
  makefile = "\u{e673}",
  nix = "\u{f313}",
  node = "\u{e718}",
  pdf = "\u{f1c1}",
  perl = "\u{e769}",
  php = "\u{e73d}",
  powershell = "\u{e7c5}",
  python = "\u{e606}",
  react = "\u{e7ba}",
  ["react-typescript"] = "\u{e7ba}",
  readme = "\u{e73e}",
  ruby = "\u{e739}",
  rust = "\u{e7a8}",
  shell = "\u{f489}",
  svelte = "\u{e697}",
  svg = "\u{f1c5}",
  swift = "\u{e755}",
  terraform = "\u{f1bb}",
  text = "\u{f15c}",
  toml = "\u{e6b2}",
  typescript = "\u{e628}",
  ["typescript-config"] = "\u{e628}",
  ["typescript-def"] = "\u{e628}",
  video = "\u{f03d}",
  vue = "\u{e6a0}",
  xml = "\u{f1c9}",
  yaml = "\u{e6a8}",
  zig = "\u{e6a9}",
  zip = "\u{f1c6}",
  vim = "\u{e62b}",
  test = "\u{f45c}",
}

local COLOR = {
  file = "#7E7E92",
  folder = "#7E7E92",
  folder_open = "#7E7E92",
  assembly = "#7E7E92",
  audio = "#FF845B",
  binary = "#7E7E92",
  c = "#5CBAFD",
  ["c-header"] = "#5CBAFD",
  config = "#7E7E92",
  cpp = "#5CBAFD",
  cs = "#5D80FF",
  css = "#5CBAFD",
  csv = "#FFAD4C",
  dart = "#5CBAFD",
  database = "#FFAD4C",
  docker = "#5CBAFD",
  eslint = "#5D80FF",
  font = "#7E7E92",
  git = "#FF845B",
  go = "#5CBAFD",
  ["go-mod"] = "#5CBAFD",
  html = "#FF845B",
  image = "#FFAD4C",
  java = "#FF845B",
  javascript = "#FFAD4C",
  json = "#FFAD4C",
  julia = "#5D80FF",
  key = "#FFAD4C",
  kotlin = "#5D80FF",
  license = "#7E7E92",
  lock = "#7E7E92",
  lua = "#5D80FF",
  markdown = "#7E7E92",
  makefile = "#7E7E92",
  nix = "#5CBAFD",
  node = "#FFAD4C",
  pdf = "#FF845B",
  perl = "#5CBAFD",
  php = "#5D80FF",
  powershell = "#5CBAFD",
  python = "#FFAD4C",
  react = "#5CBAFD",
  ["react-typescript"] = "#5D80FF",
  readme = "#7E7E92",
  ruby = "#FF845B",
  rust = "#FF845B",
  shell = "#FFAD4C",
  svelte = "#FF845B",
  svg = "#FFAD4C",
  swift = "#FF845B",
  terraform = "#5D80FF",
  text = "#7E7E92",
  toml = "#7E7E92",
  typescript = "#5D80FF",
  ["typescript-config"] = "#5D80FF",
  ["typescript-def"] = "#5D80FF",
  video = "#FF845B",
  vue = "#FFAD4C",
  xml = "#FFAD4C",
  yaml = "#FFAD4C",
  zig = "#FFAD4C",
  zip = "#7E7E92",
  vim = "#FFAD4C",
  test = "#5CBAFD",
}

local NAMES = {
  ["go.mod"] = "go-mod",
  ["go.sum"] = "go-mod",
  ["go.work"] = "go-mod",
  ["package.json"] = "node",
  ["package-lock.json"] = "lock",
  ["cargo.toml"] = "rust",
  ["cargo.lock"] = "lock",
  ["pyproject.toml"] = "python",
  ["requirements.txt"] = "python",
  ["dockerfile"] = "docker",
  ["docker-compose.yml"] = "docker",
  ["docker-compose.yaml"] = "docker",
  ["compose.yml"] = "docker",
  ["compose.yaml"] = "docker",
  ["readme.md"] = "readme",
  ["readme"] = "readme",
  ["license"] = "license",
  ["license.md"] = "license",
  ["makefile"] = "makefile",
  [".gitignore"] = "git",
  [".gitattributes"] = "git",
  [".gitmodules"] = "git",
  [".gitconfig"] = "git",
  ["tsconfig.json"] = "typescript-config",
  ["jsconfig.json"] = "javascript",
  ["tailwind.config.js"] = "css",
  ["tailwind.config.ts"] = "css",
  ["vite.config.ts"] = "javascript",
  ["vite.config.js"] = "javascript",
}

local EXT = {
  lua = "lua",
  luau = "lua",
  go = "go",
  py = "python",
  rs = "rust",
  ts = "typescript",
  tsx = "react-typescript",
  mts = "typescript",
  cts = "typescript",
  js = "javascript",
  jsx = "react",
  mjs = "javascript",
  cjs = "javascript",
  json = "json",
  jsonc = "json",
  md = "markdown",
  mdx = "markdown",
  rst = "markdown",
  yml = "yaml",
  yaml = "yaml",
  toml = "toml",
  html = "html",
  htm = "html",
  css = "css",
  scss = "css",
  sass = "css",
  c = "c",
  h = "c-header",
  cpp = "cpp",
  cc = "cpp",
  hpp = "cpp",
  cs = "cs",
  java = "java",
  kt = "kotlin",
  rb = "ruby",
  php = "php",
  sh = "shell",
  bash = "shell",
  zsh = "shell",
  fish = "shell",
  vim = "vim",
  svg = "svg",
  png = "image",
  jpg = "image",
  jpeg = "image",
  gif = "image",
  webp = "image",
  ico = "image",
  pdf = "pdf",
  zip = "zip",
  gz = "zip",
  tar = "zip",
  tgz = "zip",
  ["7z"] = "zip",
  sql = "database",
  db = "database",
  xml = "xml",
  vue = "vue",
  svelte = "svelte",
  dart = "dart",
  swift = "swift",
  zig = "zig",
  nix = "nix",
  tf = "terraform",
  lock = "lock",
  pem = "key",
  key = "key",
  pub = "key",
  csv = "csv",
  tsv = "csv",
  mp3 = "audio",
  wav = "audio",
  mp4 = "video",
  mov = "video",
  txt = "text",
  ini = "config",
  conf = "config",
  env = "config",
  makefile = "makefile",
  mk = "makefile",
  dockerfile = "docker",
  patch = "git",
  diff = "git",
  ["d.ts"] = "typescript-def",
  ["spec.ts"] = "test",
  ["spec.tsx"] = "test",
  ["spec.js"] = "test",
  ["spec.jsx"] = "test",
  ["test.ts"] = "test",
  ["test.tsx"] = "test",
  ["test.js"] = "test",
  ["test.jsx"] = "test",
  ["test.go"] = "test",
}

local FT = {
  lua = "lua",
  python = "python",
  go = "go",
  rust = "rust",
  typescript = "typescript",
  typescriptreact = "react-typescript",
  javascript = "javascript",
  javascriptreact = "react",
  json = "json",
  jsonc = "json",
  markdown = "markdown",
  yaml = "yaml",
  toml = "toml",
  html = "html",
  css = "css",
  scss = "css",
  sh = "shell",
  bash = "shell",
  zsh = "shell",
  vim = "vim",
  git = "git",
  gitcommit = "git",
  gitrebase = "git",
  diff = "git",
  dockerfile = "docker",
  ruby = "ruby",
  php = "php",
  java = "java",
  c = "c",
  cpp = "cpp",
  cs = "cs",
  xml = "xml",
  vue = "vue",
  zig = "zig",
  sql = "database",
}

local FOLDERS = {
  [".git"] = "git",
  [".github"] = "git",
  github = "git",
  test = "test",
  tests = "test",
  spec = "test",
  specs = "test",
  __tests__ = "test",
  doc = "markdown",
  docs = "markdown",
  config = "config",
  configs = "config",
  script = "shell",
  scripts = "shell",
  src = "folder",
  source = "folder",
  lib = "folder",
  node_modules = "node",
  vendor = "lock",
  dist = "zip",
  build = "zip",
  target = "zip",
  assets = "image",
  images = "image",
  img = "image",
  static = "image",
}

local function group_name(id)
  return "CharmIcon" .. (id or "file"):gsub("[^%w]", "")
end

local function spec(id)
  id = id or "file"
  if not GLYPH[id] then
    id = "file"
  end
  return {
    id = id,
    glyph = GLYPH[id],
    color = COLOR[id] or COLOR.file,
    group = group_name(id),
  }
end

function M.apply()
  local seen = {}
  for id, color in pairs(COLOR) do
    local name = group_name(id)
    if not seen[name] then
      seen[name] = true
      vim.api.nvim_set_hl(0, name, { fg = color })
    end
  end
end

function M.for_name(name, ft)
  name = tostring(name or "")
  local base = name:match("([^/\\]+)$") or name
  local lower = base:lower()
  if NAMES[lower] then
    return spec(NAMES[lower])
  end
  local best, best_len
  local start = 1
  while true do
    local dot = lower:find(".", start, true)
    if not dot then
      break
    end
    local suffix = lower:sub(dot + 1)
    if EXT[suffix] and (not best_len or #suffix > best_len) then
      best = EXT[suffix]
      best_len = #suffix
    end
    start = dot + 1
  end
  if best then
    return spec(best)
  end
  if ft and FT[ft] then
    return spec(FT[ft])
  end
  return spec("file")
end

function M.for_path(path, ft)
  return M.for_name(path, ft)
end

function M.for_buf(buf)
  buf = buf or 0
  local name = vim.api.nvim_buf_get_name(buf)
  local ft = vim.bo[buf].filetype
  if name == "" then
    return spec(FT[ft] or "file")
  end
  return M.for_path(name, ft)
end

function M.folder(open, name)
  local id = FOLDERS[(name or ""):lower()] or "folder"
  local glyph = open and GLYPH.folder_open or GLYPH.folder
  local color_id = id == "folder" and "folder" or id
  return {
    id = id,
    glyph = glyph,
    color = COLOR[color_id] or COLOR.folder,
    group = group_name(color_id),
  }
end

return M
