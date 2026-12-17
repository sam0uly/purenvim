local state = require("charm.core.state")

local M = {}

-- Discord IPC Opcodes
local OP_HANDSHAKE = 0
local OP_FRAME = 1
local OP_CLOSE = 2
local OP_PING = 3
local OP_PONG = 4

local DEFAULT_CLIENT_ID = "1219918880005165137"
local DEBOUNCE_MS = 1500
local IDLE_CHECK_MS = 15000
local BACKOFF_STEPS = { 5000, 10000, 20000, 40000, 60000 }
local MAX_FRAME_LEN = 4 * 1024 * 1024

local augroup = vim.api.nvim_create_augroup("charm_presence", { clear = true })

local session_start = os.time()
local nonce_seq = 0

local runtime = {
  setup_done = false,
  pipe = nil,
  socket_path = nil,
  connected = false,
  connecting = false,
  shutting_down = false,
  username = nil,
  user_id = nil,
  recv_buf = "",
  backoff_idx = 1,
  reconnect_timer = nil,
  debounce_timer = nil,
  idle_timer = nil,
  last_active = os.time(),
  is_idle = false,
  last_payload_json = nil,
  last_activity = nil,
  git_cache = {},
  unsubs = {},
}

-- Pure-Lua little-endian uint32 pack/unpack (100% LuaJIT safe)
local function pack_u32_le(n)
  n = math.floor(n) % 4294967296
  local b1 = n % 256
  local b2 = math.floor(n / 256) % 256
  local b3 = math.floor(n / 65536) % 256
  local b4 = math.floor(n / 16777216) % 256
  return string.char(b1, b2, b3, b4)
end

local function unpack_u32_le(s, offset)
  offset = offset or 1
  local b1, b2, b3, b4 = s:byte(offset, offset + 3)
  if not b4 then
    return nil
  end
  return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

local function encode_frame(op, payload)
  local body
  if type(payload) == "string" then
    body = payload
  elseif type(payload) == "table" then
    body = vim.json.encode(payload)
  else
    body = "{}"
  end
  return pack_u32_le(op) .. pack_u32_le(#body) .. body
end

local function notify(msg, kind)
  local ok, n = pcall(require, "charm.ui.notify")
  if ok and type(n.push) == "function" then
    n.push(msg, kind or "info")
  else
    vim.notify(msg, vim.log.levels.INFO)
  end
end

local function resolve_client_id()
  local g_id = vim.g.charm_discord_client_id
  if type(g_id) == "string" and g_id ~= "" then
    return g_id
  end
  local s_id = state.get("presence.client_id")
  if type(s_id) == "string" and s_id ~= "" then
    return s_id
  end
  return DEFAULT_CLIENT_ID
end

local function next_nonce()
  nonce_seq = nonce_seq + 1
  return tostring(vim.fn.getpid()) .. "-" .. tostring(nonce_seq)
end

local function clamp_text(s, max_len)
  if type(s) ~= "string" then
    return nil
  end
  s = s:gsub("[%c]+", " ")
  if #s == 0 then
    return nil
  end
  if #s == 1 then
    s = s .. " "
  end
  if #s > max_len then
    return s:sub(1, max_len - 3) .. "..."
  end
  return s
end

-- 65+ Filetype -> { asset, label } mappings
local FILETYPE_MAP = {
  lua = { asset = "lua", label = "Lua" },
  go = { asset = "go", label = "Go" },
  gomod = { asset = "go", label = "Go Module" },
  gosum = { asset = "go", label = "Go Sum" },
  rust = { asset = "rust", label = "Rust" },
  typescript = { asset = "typescript", label = "TypeScript" },
  typescriptreact = { asset = "tsx", label = "TypeScript React" },
  javascript = { asset = "javascript", label = "JavaScript" },
  javascriptreact = { asset = "jsx", label = "JavaScript React" },
  vue = { asset = "vue", label = "Vue" },
  svelte = { asset = "svelte", label = "Svelte" },
  python = { asset = "python", label = "Python" },
  c = { asset = "c", label = "C" },
  cpp = { asset = "cpp", label = "C++" },
  objc = { asset = "c", label = "Objective-C" },
  zig = { asset = "zig", label = "Zig" },
  nix = { asset = "nix", label = "Nix" },
  markdown = { asset = "markdown", label = "Markdown" },
  mdx = { asset = "markdown", label = "MDX" },
  json = { asset = "json", label = "JSON" },
  jsonc = { asset = "json", label = "JSONC" },
  yaml = { asset = "yaml", label = "YAML" },
  toml = { asset = "toml", label = "TOML" },
  sh = { asset = "shell", label = "Shell" },
  bash = { asset = "shell", label = "Bash" },
  zsh = { asset = "shell", label = "Zsh" },
  fish = { asset = "shell", label = "Fish" },
  html = { asset = "html", label = "HTML" },
  css = { asset = "css", label = "CSS" },
  scss = { asset = "scss", label = "SCSS" },
  sass = { asset = "scss", label = "Sass" },
  less = { asset = "css", label = "Less" },
  sql = { asset = "sql", label = "SQL" },
  dockerfile = { asset = "docker", label = "Dockerfile" },
  gitcommit = { asset = "git", label = "Git Commit" },
  gitrebase = { asset = "git", label = "Git Rebase" },
  gitconfig = { asset = "git", label = "Git Config" },
  gitignore = { asset = "git", label = "Git Ignore" },
  haskell = { asset = "haskell", label = "Haskell" },
  ocaml = { asset = "ocaml", label = "OCaml" },
  elixir = { asset = "elixir", label = "Elixir" },
  erlang = { asset = "erlang", label = "Erlang" },
  ruby = { asset = "ruby", label = "Ruby" },
  php = { asset = "php", label = "PHP" },
  java = { asset = "java", label = "Java" },
  kotlin = { asset = "kotlin", label = "Kotlin" },
  swift = { asset = "swift", label = "Swift" },
  dart = { asset = "dart", label = "Dart" },
  cs = { asset = "csharp", label = "C#" },
  fsharp = { asset = "fsharp", label = "F#" },
  vim = { asset = "vim", label = "Vimscript" },
  make = { asset = "makefile", label = "Makefile" },
  cmake = { asset = "cmake", label = "CMake" },
  terraform = { asset = "terraform", label = "Terraform" },
  hcl = { asset = "terraform", label = "HCL" },
  graphql = { asset = "graphql", label = "GraphQL" },
  proto = { asset = "protobuf", label = "Protobuf" },
  prisma = { asset = "prisma", label = "Prisma" },
  astro = { asset = "astro", label = "Astro" },
  gleam = { asset = "gleam", label = "Gleam" },
  odin = { asset = "odin", label = "Odin" },
  scala = { asset = "scala", label = "Scala" },
  clojure = { asset = "clojure", label = "Clojure" },
  r = { asset = "r", label = "R" },
  julia = { asset = "julia", label = "Julia" },
  perl = { asset = "perl", label = "Perl" },
  nim = { asset = "nim", label = "Nim" },
  v = { asset = "v", label = "V" },
  crystal = { asset = "crystal", label = "Crystal" },
  solidity = { asset = "solidity", label = "Solidity" },
  wgsl = { asset = "wgsl", label = "WGSL" },
  glsl = { asset = "glsl", label = "GLSL" },
  asm = { asset = "assembly", label = "Assembly" },
  tex = { asset = "latex", label = "LaTeX" },
  latex = { asset = "latex", label = "LaTeX" },
  typst = { asset = "typst", label = "Typst" },
  org = { asset = "org", label = "Org Mode" },
  xml = { asset = "xml", label = "XML" },
  svg = { asset = "svg", label = "SVG" },
  csv = { asset = "csv", label = "CSV" },
  ini = { asset = "config", label = "INI" },
  dosini = { asset = "config", label = "INI" },
  conf = { asset = "config", label = "Config" },
  dotenv = { asset = "env", label = "Env" },
  diff = { asset = "git", label = "Diff" },
  log = { asset = "text", label = "Log" },
  help = { asset = "neovim", label = "Neovim Help" },
  man = { asset = "shell", label = "Man Page" },
  checkhealth = { asset = "neovim", label = "Health Check" },
  text = { asset = "text", label = "Plain Text" },
}

local EXT_MAP = {
  lua = "lua",
  go = "go",
  rs = "rust",
  ts = "typescript",
  tsx = "typescriptreact",
  js = "javascript",
  jsx = "javascriptreact",
  mjs = "javascript",
  cjs = "javascript",
  vue = "vue",
  svelte = "svelte",
  py = "python",
  c = "c",
  h = "c",
  cpp = "cpp",
  cc = "cpp",
  cxx = "cpp",
  hpp = "cpp",
  zig = "zig",
  nix = "nix",
  md = "markdown",
  mdx = "mdx",
  json = "json",
  jsonc = "jsonc",
  yaml = "yaml",
  yml = "yaml",
  toml = "toml",
  sh = "sh",
  bash = "bash",
  zsh = "zsh",
  fish = "fish",
  html = "html",
  htm = "html",
  css = "css",
  scss = "scss",
  sass = "sass",
  less = "less",
  sql = "sql",
  hs = "haskell",
  ml = "ocaml",
  mli = "ocaml",
  ex = "elixir",
  exs = "elixir",
  erl = "erlang",
  rb = "ruby",
  php = "php",
  java = "java",
  kt = "kotlin",
  kts = "kotlin",
  swift = "swift",
  dart = "dart",
  cs = "cs",
  fs = "fsharp",
  vim = "vim",
  tf = "terraform",
  tfvars = "terraform",
  hcl = "hcl",
  gql = "graphql",
  graphql = "graphql",
  proto = "proto",
  prisma = "prisma",
  astro = "astro",
  gleam = "gleam",
  odin = "odin",
  scala = "scala",
  clj = "clojure",
  jl = "julia",
  pl = "perl",
  nim = "nim",
  cr = "crystal",
  sol = "solidity",
  wgsl = "wgsl",
  glsl = "glsl",
  asm = "asm",
  tex = "tex",
  typ = "typst",
  org = "org",
  xml = "xml",
  svg = "svg",
  csv = "csv",
  ini = "ini",
  conf = "conf",
  env = "dotenv",
  diff = "diff",
  patch = "diff",
  log = "log",
  txt = "text",
}

local FILENAME_MAP = {
  dockerfile = "dockerfile",
  makefile = "make",
  gnumakefile = "make",
  ["cmakelists.txt"] = "cmake",
  ["go.mod"] = "gomod",
  ["go.sum"] = "gosum",
  [".gitignore"] = "gitignore",
  [".gitconfig"] = "gitconfig",
  [".env"] = "dotenv",
}

local function resolve_filetype(ft, filename)
  if type(ft) == "string" and ft ~= "" then
    local entry = FILETYPE_MAP[ft:lower()]
    if entry then
      return entry
    end
  end
  if type(filename) == "string" and filename ~= "" then
    local lower_name = filename:lower()
    local by_name = FILENAME_MAP[lower_name]
    if by_name and FILETYPE_MAP[by_name] then
      return FILETYPE_MAP[by_name]
    end
    local ext = lower_name:match("%.([%w_]+)$")
    if ext then
      local by_ext = EXT_MAP[ext]
      if by_ext and FILETYPE_MAP[by_ext] then
        return FILETYPE_MAP[by_ext]
      end
    end
  end
  return { asset = "neovim", label = "Neovim" }
end

-- Smart Git remote URL parser
local function parse_remote_url(raw)
  if type(raw) ~= "string" then
    return nil
  end
  local url = vim.trim(raw)
  if url == "" then
    return nil
  end

  -- Strip trailing .git and slashes
  local function clean(u)
    u = u:gsub("%.git$", "")
    u = u:gsub("/+$", "")
    if u:match("^https?://[%w%.%-]+/.+") then
      return u
    end
    return nil
  end

  -- https:// or http:// (strip optional credentials)
  if url:match("^https?://") then
    url = url:gsub("^(https?://)[^/@]+@", "%1")
    return clean(url)
  end

  -- ssh://git@host[:port]/owner/repo.git
  local ssh_host, ssh_path = url:match("^ssh://[^@]+@([^:/]+):?%d*/(.+)$")
  if ssh_host and ssh_path then
    return clean("https://" .. ssh_host .. "/" .. ssh_path)
  end

  -- git://host/owner/repo.git
  local git_host, git_path = url:match("^git://([^/]+)/(.+)$")
  if git_host and git_path then
    return clean("https://" .. git_host .. "/" .. git_path)
  end

  -- SCP-like: git@github.com:owner/repo.git
  local scp_host, scp_path = url:match("^[^@]+@([^:]+):(.+)$")
  if scp_host and scp_path then
    return clean("https://" .. scp_host .. "/" .. scp_path)
  end

  return nil
end

local function read_file_text(path)
  local fd = vim.uv.fs_open(path, "r", 438)
  if not fd then
    return nil
  end
  local stat = vim.uv.fs_fstat(fd)
  if not stat or stat.size <= 0 or stat.size > 1024 * 1024 then
    vim.uv.fs_close(fd)
    return nil
  end
  local content = vim.uv.fs_read(fd, stat.size, 0)
  vim.uv.fs_close(fd)
  return content
end

local function resolve_git_dir(git_entry)
  local st = vim.uv.fs_stat(git_entry)
  if not st then
    return nil
  end
  if st.type == "directory" then
    return git_entry
  end
  if st.type == "file" then
    local content = read_file_text(git_entry)
    local target = content and content:match("gitdir:%s*(.-)%s*$")
    if target and target ~= "" then
      if target:sub(1, 1) == "/" then
        return target
      end
      local parent = vim.fn.fnamemodify(git_entry, ":h")
      return parent .. "/" .. target
    end
  end
  return nil
end

local function read_origin_url(git_dir)
  local cfg = read_file_text(git_dir .. "/config")
  if not cfg then
    return nil
  end
  local in_origin = false
  for line in cfg:gmatch("[^\r\n]+") do
    local section = line:match("^%s*%[(.-)%]%s*$")
    if section then
      in_origin = (section == 'remote "origin"')
    elseif in_origin then
      local raw = line:match("^%s*url%s*=%s*(.-)%s*$")
      if raw then
        return parse_remote_url(raw)
      end
    end
  end
  return nil
end

local function read_git_branch_fallback(git_dir)
  if not git_dir then
    return ""
  end
  local head = read_file_text(git_dir .. "/HEAD")
  if not head then
    return ""
  end
  local ref = head:match("ref:%s*refs/heads/([^\r\n]+)")
  if ref then
    return vim.trim(ref)
  end
  local sha = vim.trim(head)
  if #sha >= 7 then
    return sha:sub(1, 7)
  end
  return ""
end

local function get_workspace_info()
  local cwd = vim.fn.getcwd()
  local cached = runtime.git_cache[cwd]
  if cached then
    return cached
  end

  local info = {
    name = vim.fn.fnamemodify(cwd, ":t"),
    git_dir = nil,
    repo_url = nil,
  }
  if info.name == "" then
    info.name = cwd
  end

  local found = vim.fs.find(".git", { path = cwd, upward = true })
  if found and found[1] then
    local root = vim.fn.fnamemodify(found[1], ":h")
    local root_name = vim.fn.fnamemodify(root, ":t")
    if root_name ~= "" then
      info.name = root_name
    end
    local git_dir = resolve_git_dir(found[1])
    if git_dir then
      info.git_dir = git_dir
      info.repo_url = read_origin_url(git_dir)
    end
  end

  runtime.git_cache[cwd] = info
  return info
end

-- Multi-platform Unix socket discovery
local function find_sockets()
  local dirs = {}
  local xdg = vim.env.XDG_RUNTIME_DIR
  if xdg and xdg ~= "" then
    dirs[#dirs + 1] = xdg
    dirs[#dirs + 1] = xdg .. "/app/com.discordapp.Discord"
    dirs[#dirs + 1] = xdg .. "/snap.discord"
    dirs[#dirs + 1] = xdg .. "/.flatpak/com.discordapp.Discord/xdg-run"
  end
  local tmpdir = vim.env.TMPDIR
  if tmpdir and tmpdir ~= "" then
    dirs[#dirs + 1] = tmpdir:gsub("/+$", "")
  end
  dirs[#dirs + 1] = "/tmp"

  local seen = {}
  local sockets = {}
  for _, dir in ipairs(dirs) do
    for i = 0, 9 do
      local path = dir .. "/discord-ipc-" .. i
      if not seen[path] then
        seen[path] = true
        local st = vim.uv.fs_stat(path)
        if st and st.type == "socket" then
          sockets[#sockets + 1] = path
        end
      end
    end
  end
  return sockets
end

local function close_timer(t)
  if t and not t:is_closing() then
    pcall(t.stop, t)
    pcall(t.close, t)
  end
end

local function cancel_reconnect()
  close_timer(runtime.reconnect_timer)
  runtime.reconnect_timer = nil
end

local function cancel_debounce()
  close_timer(runtime.debounce_timer)
  runtime.debounce_timer = nil
end

local function close_pipe()
  local p = runtime.pipe
  runtime.pipe = nil
  runtime.socket_path = nil
  runtime.recv_buf = ""
  if p and not p:is_closing() then
    pcall(p.read_stop, p)
    pcall(p.close, p)
  end
end

local function schedule_reconnect()
  if runtime.shutting_down or state.get("presence.enabled") ~= true then
    return
  end
  if runtime.connected or runtime.connecting or runtime.reconnect_timer then
    return
  end
  local delay = BACKOFF_STEPS[runtime.backoff_idx] or BACKOFF_STEPS[#BACKOFF_STEPS]
  if runtime.backoff_idx < #BACKOFF_STEPS then
    runtime.backoff_idx = runtime.backoff_idx + 1
  end

  local t = vim.uv.new_timer()
  runtime.reconnect_timer = t
  t:start(delay, 0, function()
    close_timer(t)
    if runtime.reconnect_timer == t then
      runtime.reconnect_timer = nil
    end
    vim.schedule(function()
      if not runtime.shutting_down and state.get("presence.enabled") == true and not runtime.connected then
        M.connect()
      end
    end)
  end)
end

local function handle_disconnect(should_reconnect)
  close_pipe()
  runtime.connected = false
  runtime.connecting = false
  runtime.username = nil
  runtime.user_id = nil
  runtime.last_payload_json = nil
  if should_reconnect then
    schedule_reconnect()
  end
end

local function send_raw(frame, cb)
  local p = runtime.pipe
  if not p or p:is_closing() then
    if cb then
      cb("not connected")
    end
    return false
  end
  local ok, err = pcall(function()
    p:write(frame, function(write_err)
      if write_err then
        vim.schedule(function()
          handle_disconnect(true)
        end)
      end
      if cb then
        cb(write_err)
      end
    end)
  end)
  if not ok then
    vim.schedule(function()
      handle_disconnect(true)
    end)
    if cb then
      cb(err)
    end
    return false
  end
  return true
end

local function build_activity()
  local privacy = state.get("presence.privacy") == true
  local show_repo = state.get("presence.show_repo") ~= false
  local show_line = state.get("presence.show_line") == true
  local ws = get_workspace_info()

  local branch = state.get("git.branch")
  if type(branch) ~= "string" or branch == "" then
    branch = read_git_branch_fallback(ws.git_dir)
  end

  local workspace_state
  if privacy then
    workspace_state = "Working on a private project"
  else
    workspace_state = "Workspace: " .. ws.name
    if branch ~= "" then
      workspace_state = workspace_state .. " (" .. branch .. ")"
    end
  end

  local details
  local large_image = "neovim"
  local large_text = "Charm Neovim"
  local small_image = "neovim"
  local small_text = "Neovim"

  if runtime.is_idle then
    details = "Idling in Neovim"
    large_image = "neovim"
    large_text = "Idle"
  else
    local buf = vim.api.nvim_get_current_buf()
    local ft = vim.bo[buf].filetype or ""
    local bt = vim.bo[buf].buftype or ""
    local full_name = vim.api.nvim_buf_get_name(buf)
    local filename = full_name ~= "" and vim.fn.fnamemodify(full_name, ":t") or "[No Name]"

    if ft == "charm_dashboard" then
      details = "Idling on Dashboard"
      large_image = "neovim"
      large_text = "Charm Neovim"
    elseif ft == "charm_explorer" then
      details = "Browsing files"
      large_image = "neovim"
      large_text = "File Explorer"
    elseif ft == "charm_crush" or ft == "charm_crush_input" then
      details = "Chatting with Crush AI"
      large_image = "neovim"
      large_text = "Crush AI"
    elseif ft == "charm_forge" then
      details = "Reviewing Git"
      large_image = "git"
      large_text = "Soft-Forge Git"
    elseif ft == "charm_dap" or ft:match("^charm_dap") then
      details = "Debugging"
      large_image = "neovim"
      large_text = "DAP Debugger"
    elseif ft == "charm_glow" then
      details = "Reading Markdown"
      large_image = "markdown"
      large_text = "Glow Reader"
    elseif ft == "charm_browser" then
      details = "Browsing the web"
      large_image = "neovim"
      large_text = "Web Browser"
    elseif bt == "terminal" then
      details = "In terminal"
      large_image = "shell"
      large_text = "Terminal"
    else
      local readonly = vim.bo[buf].readonly or not vim.bo[buf].modifiable
      local verb = readonly and "Viewing" or "Editing"
      if privacy then
        details = verb .. " a file"
        large_image = "neovim"
        large_text = "Neovim"
      else
        local ft_info = resolve_filetype(ft, filename)
        large_image = ft_info.asset
        large_text = ft_info.label
        details = verb .. " " .. filename
        if show_line then
          local ok_pos, pos = pcall(vim.api.nvim_win_get_cursor, 0)
          if ok_pos and type(pos) == "table" then
            details = details .. string.format(" (Ln %d:%d)", pos[1], pos[2] + 1)
          end
        end
      end
    end
  end

  local activity = {
    details = clamp_text(details, 128),
    state = clamp_text(workspace_state, 128),
    timestamps = {
      start = session_start,
    },
    assets = {
      large_image = large_image,
      large_text = clamp_text(large_text, 128),
      small_image = small_image,
      small_text = small_text,
    },
  }

  if show_repo and not privacy and ws.repo_url then
    activity.buttons = {
      {
        label = "View Repository",
        url = ws.repo_url,
      },
    }
  end

  return activity
end

local function handle_frame(op, body)
  if op == OP_PING then
    send_raw(encode_frame(OP_PONG, body))
    return
  end

  if op == OP_CLOSE then
    vim.schedule(function()
      handle_disconnect(true)
    end)
    return
  end

  if op == OP_FRAME then
    local ok, msg = pcall(vim.json.decode, body)
    if not ok or type(msg) ~= "table" then
      return
    end
    if msg.evt == "READY" then
      vim.schedule(function()
        local user = type(msg.data) == "table" and msg.data.user or nil
        if type(user) == "table" then
          runtime.username = user.username or user.global_name or "Discord User"
          runtime.user_id = user.id
        end
        runtime.connected = true
        runtime.connecting = false
        runtime.backoff_idx = 1
        runtime.last_payload_json = nil
        M.update(true)
      end)
    elseif msg.evt == "ERROR" then
      -- Ignore transient activity validation errors without dropping the connection
      return
    end
  end
end

local function on_read(err, chunk)
  if err or not chunk then
    vim.schedule(function()
      handle_disconnect(true)
    end)
    return
  end

  runtime.recv_buf = runtime.recv_buf .. chunk
  while #runtime.recv_buf >= 8 do
    local op = unpack_u32_le(runtime.recv_buf, 1)
    local len = unpack_u32_le(runtime.recv_buf, 5)
    if not op or not len or len > MAX_FRAME_LEN then
      vim.schedule(function()
        handle_disconnect(true)
      end)
      return
    end
    if #runtime.recv_buf < 8 + len then
      break
    end
    local body = runtime.recv_buf:sub(9, 8 + len)
    runtime.recv_buf = runtime.recv_buf:sub(9 + len)
    handle_frame(op, body)
  end
end

local function try_sockets(sockets, idx)
  if runtime.shutting_down or state.get("presence.enabled") ~= true then
    runtime.connecting = false
    return
  end

  local path = sockets[idx]
  if not path then
    runtime.connecting = false
    schedule_reconnect()
    return
  end

  local pipe = vim.uv.new_pipe(false)
  if not pipe then
    runtime.connecting = false
    schedule_reconnect()
    return
  end

  pipe:connect(path, function(err)
    if err then
      if not pipe:is_closing() then
        pcall(pipe.close, pipe)
      end
      vim.schedule(function()
        try_sockets(sockets, idx + 1)
      end)
      return
    end

    vim.schedule(function()
      if runtime.shutting_down or state.get("presence.enabled") ~= true then
        if not pipe:is_closing() then
          pcall(pipe.close, pipe)
        end
        runtime.connecting = false
        return
      end

      runtime.pipe = pipe
      runtime.socket_path = path
      runtime.recv_buf = ""

      pipe:read_start(on_read)

      local handshake = encode_frame(OP_HANDSHAKE, {
        v = 1,
        client_id = resolve_client_id(),
      })
      send_raw(handshake)
    end)
  end)
end

local function schedule_update()
  if not runtime.connected or state.get("presence.enabled") ~= true then
    return
  end
  cancel_debounce()
  local t = vim.uv.new_timer()
  runtime.debounce_timer = t
  t:start(DEBOUNCE_MS, 0, function()
    close_timer(t)
    if runtime.debounce_timer == t then
      runtime.debounce_timer = nil
    end
    vim.schedule(function()
      M.update(false)
    end)
  end)
end

local function mark_active()
  runtime.last_active = os.time()
  if runtime.is_idle then
    runtime.is_idle = false
    M.update(true)
  end
end

local function start_idle_watcher()
  close_timer(runtime.idle_timer)
  local t = vim.uv.new_timer()
  runtime.idle_timer = t
  t:start(IDLE_CHECK_MS, IDLE_CHECK_MS, function()
    vim.schedule(function()
      if not runtime.connected or state.get("presence.enabled") ~= true then
        return
      end
      local timeout = tonumber(state.get("presence.idle_timeout")) or 300
      if timeout <= 0 then
        return
      end
      if not runtime.is_idle and (os.time() - runtime.last_active) >= timeout then
        runtime.is_idle = true
        M.update(true)
      end
    end)
  end)
end

function M.update(force)
  if not runtime.connected or state.get("presence.enabled") ~= true then
    return false
  end

  local activity = build_activity()
  local ok_enc, activity_json = pcall(vim.json.encode, activity)
  if not ok_enc then
    return false
  end

  if not force and activity_json == runtime.last_payload_json then
    return false
  end

  runtime.last_payload_json = activity_json
  runtime.last_activity = activity

  local payload = {
    cmd = "SET_ACTIVITY",
    args = {
      pid = vim.fn.getpid(),
      activity = activity,
    },
    nonce = next_nonce(),
  }
  return send_raw(encode_frame(OP_FRAME, payload))
end

function M.connect()
  if runtime.shutting_down or state.get("presence.enabled") ~= true then
    return false
  end
  if runtime.connected or runtime.connecting then
    return true
  end

  cancel_reconnect()
  runtime.connecting = true

  local sockets = find_sockets()
  if #sockets == 0 then
    runtime.connecting = false
    schedule_reconnect()
    return false
  end

  try_sockets(sockets, 1)
  return true
end

function M.disconnect()
  cancel_reconnect()
  cancel_debounce()

  local p = runtime.pipe
  if p and not p:is_closing() and runtime.connected then
    local clear_frame = encode_frame(OP_FRAME, {
      cmd = "SET_ACTIVITY",
      args = {
        pid = vim.fn.getpid(),
        activity = vim.NIL,
      },
      nonce = next_nonce(),
    })
    local close_frame = encode_frame(OP_CLOSE, {})
    pcall(function()
      p:write(clear_frame .. close_frame, function()
        if not p:is_closing() then
          pcall(p.close, p)
        end
      end)
    end)
    runtime.pipe = nil
    runtime.socket_path = nil
    runtime.recv_buf = ""
  else
    close_pipe()
  end

  runtime.connected = false
  runtime.connecting = false
  runtime.username = nil
  runtime.user_id = nil
  runtime.last_payload_json = nil
end

function M.reconnect()
  M.disconnect()
  runtime.backoff_idx = 1
  if state.get("presence.enabled") ~= true then
    state.set("presence.enabled", true)
  end
  M.connect()
  notify("Discord presence reconnecting...", "info")
end

function M.toggle()
  local enabled = state.toggle("presence.enabled")
  if enabled then
    runtime.backoff_idx = 1
    M.connect()
    notify("Discord presence ON", "okay")
  else
    M.disconnect()
    notify("Discord presence OFF", "info")
  end
  return enabled
end

function M.toggle_privacy()
  local privacy = state.toggle("presence.privacy")
  M.update(true)
  notify(privacy and "Presence privacy ON" or "Presence privacy OFF", "info")
  return privacy
end

function M.is_connected()
  return runtime.connected == true
end

function M.status()
  local enabled = state.get("presence.enabled") == true
  local privacy = state.get("presence.privacy") == true
  local summary
  if not enabled then
    summary = "Discord Presence: OFF"
  elseif runtime.connected then
    local who = runtime.username and (" as " .. runtime.username) or ""
    local priv = privacy and " (privacy)" or ""
    summary = "Discord Presence: connected" .. who .. priv
  elseif runtime.connecting then
    summary = "Discord Presence: connecting..."
  else
    summary = "Discord Presence: waiting for Discord"
  end

  return {
    enabled = enabled,
    connected = runtime.connected,
    connecting = runtime.connecting,
    username = runtime.username,
    user_id = runtime.user_id,
    socket = runtime.socket_path,
    privacy = privacy,
    idle = runtime.is_idle,
    activity = runtime.last_activity,
    summary = summary,
  }
end

function M.setup()
  if runtime.setup_done then
    return
  end
  runtime.setup_done = true
  runtime.shutting_down = false

  vim.api.nvim_create_autocmd({ "BufEnter", "BufWinEnter", "FileType", "BufWritePost" }, {
    group = augroup,
    callback = function()
      mark_active()
      schedule_update()
    end,
  })

  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "InsertEnter", "TextChanged", "TextChangedI" }, {
    group = augroup,
    callback = function()
      mark_active()
      if state.get("presence.show_line") == true then
        schedule_update()
      end
    end,
  })

  vim.api.nvim_create_autocmd("DirChanged", {
    group = augroup,
    callback = function()
      runtime.git_cache = {}
      schedule_update()
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = augroup,
    callback = function()
      runtime.shutting_down = true
      close_timer(runtime.idle_timer)
      runtime.idle_timer = nil
      M.disconnect()
    end,
  })

  runtime.unsubs[#runtime.unsubs + 1] = state.on("git.branch", function()
    schedule_update()
  end)

  runtime.unsubs[#runtime.unsubs + 1] = state.on("presence", function(key, val)
    if key == "presence.enabled" then
      if val == true then
        runtime.backoff_idx = 1
        M.connect()
      else
        M.disconnect()
      end
    else
      M.update(true)
    end
  end)

  start_idle_watcher()

  if state.get("presence.enabled") == true then
    vim.defer_fn(function()
      if not runtime.shutting_down and state.get("presence.enabled") == true then
        M.connect()
      end
    end, 150)
  end
end

return M
