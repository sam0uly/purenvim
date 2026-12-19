local M = {}

local repo_cache = {}
local quick_repo_cache = {}
local response_cache = {}
local inflight = {}

local TTL = {
  repo_info = 5 * 60 * 1000,
  readme = 5 * 60 * 1000,
  list_prs = 30 * 1000,
  list_runs = 30 * 1000,
  list_issues = 30 * 1000,
  list_discussions = 30 * 1000,
  pr_detail = 60 * 1000,
  pr_diff = 60 * 1000,
  pr_checks = 60 * 1000,
  run_detail = 60 * 1000,
  issue_detail = 60 * 1000,
  discussion_detail = 60 * 1000,
  job_logs = 2 * 60 * 1000,
  user_profile = 10 * 60 * 1000,
}

local function now_ms()
  local uv = vim.uv or vim.loop
  if uv and uv.now then
    return uv.now()
  end
  return os.time() * 1000
end

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

--- Strip ANSI escape sequences and carriage returns from text (e.g. CI logs).
---@param str string|nil
---@return string
function M.strip_ansi(str)
  if type(str) ~= "string" then
    return ""
  end
  -- CSI sequences: ESC [ ... final byte
  local s = str:gsub("\27%[[%d;?]*[%a~]", "")
  -- OSC sequences: ESC ] ... (BEL or ST)
  s = s:gsub("\27%][^\7\27]*\7", "")
  s = s:gsub("\27%][^\27]*\27\\", "")
  -- Other 2-byte ESC sequences
  s = s:gsub("\27[@-Z\\-_]", "")
  -- Carriage returns
  s = s:gsub("\r", "")
  return s
end

--- Convert an ISO-8601 UTC timestamp ("YYYY-MM-DDTHH:MM:SSZ") into a relative string.
---@param iso_str string|nil
---@return string
function M.reltime(iso_str)
  if type(iso_str) ~= "string" or iso_str == "" then
    return ""
  end
  local y, mo, d, h, mi, sec = iso_str:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)")
  if not y then
    return iso_str
  end
  local t_utc = os.time({
    year = tonumber(y),
    month = tonumber(mo),
    day = tonumber(d),
    hour = tonumber(h),
    min = tonumber(mi),
    sec = tonumber(sec),
  })
  -- Compute local offset relative to UTC so os.time() compares accurately
  local now = os.time()
  local utc_now = os.time(os.date("!*t", now))
  local tz_offset = os.difftime(now, utc_now)
  local diff = math.floor(os.difftime(now, t_utc + tz_offset))

  if diff < 0 then
    diff = 0
  end
  if diff < 60 then
    return diff <= 5 and "just now" or (diff .. "s ago")
  elseif diff < 3600 then
    return math.floor(diff / 60) .. "m ago"
  elseif diff < 86400 then
    return math.floor(diff / 3600) .. "h ago"
  elseif diff < 2592000 then
    return math.floor(diff / 86400) .. "d ago"
  elseif diff < 31536000 then
    return math.floor(diff / 2592000) .. "mo ago"
  else
    return math.floor(diff / 31536000) .. "y ago"
  end
end

--- Decode a base64 string (supports whitespace/newlines as returned by GitHub API).
---@param b64 string
---@return string
local function base64_decode(b64)
  if type(b64) ~= "string" then
    return ""
  end
  local cleaned = b64:gsub("%s+", "")
  if vim.base64 and vim.base64.decode then
    local ok, decoded = pcall(vim.base64.decode, cleaned)
    if ok and type(decoded) == "string" then
      return decoded
    end
  end
  -- Pure-Lua fallback
  local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  cleaned = cleaned:gsub("[^" .. alphabet .. "=]", "")
  return (
    cleaned
      :gsub(".", function(x)
        if x == "=" then
          return ""
        end
        local r, f = "", (alphabet:find(x, 1, true) - 1)
        for i = 6, 1, -1 do
          r = r .. (f % 2 ^ i - f % 2 ^ (i - 1) > 0 and "1" or "0")
        end
        return r
      end)
      :gsub("%d%d%d?%d?%d?%d?%d?%d?", function(x)
        if #x ~= 8 then
          return ""
        end
        local c = 0
        for i = 1, 8 do
          c = c + (x:sub(i, i) == "1" and 2 ^ (8 - i) or 0)
        end
        return string.char(c)
      end)
  )
end

local function trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function normalize_err(stderr, stdout, code)
  local msg = trim(stderr)
  if msg == "" then
    msg = trim(stdout)
  end
  if msg == "" then
    msg = "gh exited with code " .. tostring(code)
  end
  if
    msg:match("not logged into any GitHub hosts")
    or msg:match("To get started with GitHub CLI")
    or msg:match("HTTP 401")
    or msg:match("Bad credentials")
  then
    return "GitHub CLI is not authenticated. Run `gh auth login`."
  end
  return msg
end

local function get_cwd()
  return vim.fn.getcwd()
end

--------------------------------------------------------------------------------
-- Cache, In-Flight Deduplication & Instant Local Repo Resolution
--------------------------------------------------------------------------------

local function make_key(cwd, endpoint)
  return (cwd or get_cwd()) .. "|" .. endpoint
end

local function cache_get(key, ttl_ms, stale_ok)
  local entry = response_cache[key]
  if not entry then
    return nil, false
  end
  local age = now_ms() - entry.ts
  if stale_ok or age <= ttl_ms then
    return entry.data, (age <= ttl_ms)
  end
  return nil, false
end

local function cache_set(key, data)
  response_cache[key] = {
    data = data,
    ts = now_ms(),
  }
end

--- Invalidate cached responses matching `prefix` (or clear all caches if omitted).
---@param prefix? string
function M.invalidate(prefix)
  if not prefix or prefix == "" then
    response_cache = {}
    repo_cache = {}
    return
  end
  for k in pairs(response_cache) do
    local ep = k:match("|(.*)$") or k
    if ep:sub(1, #prefix) == prefix or k:sub(1, #prefix) == prefix then
      response_cache[k] = nil
    end
  end
  if prefix == "repo_info" then
    repo_cache = {}
  end
end

--- Synchronously peek at the cache for a given endpoint kind.
---@param kind string
---@param arg1? any
---@param arg2? any
---@param stale_ok? boolean
---@return any|nil data, boolean is_fresh
function M.get_cached(kind, arg1, arg2, stale_ok)
  local cwd = get_cwd()
  local ep = kind
  if kind == "list_prs" or kind == "list_issues" then
    ep = kind .. ":" .. tostring(arg1 or "open")
  elseif kind == "pr_detail" or kind == "pr_diff" or kind == "pr_checks" or kind == "run_detail" or kind == "issue_detail" or kind == "discussion_detail" then
    if arg1 == nil then
      return nil, false
    end
    ep = kind .. ":" .. tostring(arg1)
  elseif kind == "job_logs" then
    if arg1 == nil then
      return nil, false
    end
    ep = string.format("job_logs:%s:%s:%s", tostring(arg1), tostring(arg2 or ""), "false")
  elseif kind == "user_profile" then
    if arg1 == nil or arg1 == "" then
      return nil, false
    end
    local safe = tostring(arg1):gsub("[^%w%-%._]", "")
    return cache_get("global|user_profile:" .. safe, TTL.user_profile, stale_ok == true)
  end
  local ttl = TTL[kind] or 30000
  return cache_get(make_key(cwd, ep), ttl, stale_ok == true)
end

--- Execute an async fetcher with TTL caching and in-flight request deduplication.
---@param key string
---@param ttl_ms number
---@param opts? { force?: boolean }
---@param fetcher fun(done: fun(err: string|nil, data: any))
---@param cb fun(err: string|nil, data: any)
local function cached_call(key, ttl_ms, opts, fetcher, cb)
  local force = type(opts) == "table" and opts.force == true
  if not force then
    local hit, fresh = cache_get(key, ttl_ms, false)
    if fresh then
      cb(nil, hit)
      return
    end
    if inflight[key] then
      inflight[key][#inflight[key] + 1] = cb
      return
    end
  end

  local queue = { cb }
  inflight[key] = queue

  fetcher(function(err, data)
    local waiters = inflight[key]
    if waiters == queue then
      inflight[key] = nil
    else
      waiters = queue
    end
    if not err then
      cache_set(key, data)
    end
    for _, fn in ipairs(waiters) do
      pcall(fn, err, data)
    end
  end)
end

local function parse_github_remote_url(url)
  if type(url) ~= "string" or url == "" then
    return nil, nil
  end
  local u = trim(url)
  -- Strip trailing slashes and .git suffix
  u = u:gsub("/+$", ""):gsub("%.git$", "")
  -- Match github.com[:/]owner/repo (handles https://, http://, ssh://git@, git@)
  local owner, name = u:match("github%.com[:/]([^/%s]+)/([^/%s]+)$")
  if not owner or not name then
    -- Fallback for custom SSH host aliases like git@github-work:owner/repo
    owner, name = u:match("^git@[^:%s]+:([^/%s]+)/([^/%s]+)$")
  end
  if owner and name and owner ~= "" and name ~= "" then
    return owner, name
  end
  return nil, nil
end

local function find_git_config_path(start_dir)
  local dir = start_dir or get_cwd()
  local uv = vim.uv or vim.loop
  for _ = 1, 32 do
    if not dir or dir == "" then
      break
    end
    local git_entry = dir .. "/.git"
    local st = uv and uv.fs_stat and uv.fs_stat(git_entry) or nil
    if st then
      if st.type == "directory" then
        return git_entry .. "/config"
      elseif st.type == "file" then
        local f = io.open(git_entry, "r")
        if f then
          local line = f:read("*l") or ""
          f:close()
          local gitdir = trim(line:match("^gitdir:%s*(.+)$") or "")
          if gitdir ~= "" then
            if not gitdir:match("^/") and not gitdir:match("^%a:[/\\]") then
              gitdir = dir .. "/" .. gitdir
            end
            return gitdir .. "/config"
          end
        end
      end
    end
    local parent = dir:match("^(.+)/[^/]+$")
    if not parent or parent == dir then
      break
    end
    dir = parent
  end
  return nil
end

--- Instant (0ms, pure-Lua) owner/repo resolution by reading `.git/config` directly.
---@param cwd? string
---@return { owner: string, name: string, full_name: string }|nil
function M.quick_repo(cwd)
  local dir = cwd or get_cwd()
  local cached = quick_repo_cache[dir]
  if cached ~= nil then
    return cached or nil
  end

  local cfg_path = find_git_config_path(dir)
  if not cfg_path then
    quick_repo_cache[dir] = false
    return nil
  end

  local f = io.open(cfg_path, "r")
  if not f then
    quick_repo_cache[dir] = false
    return nil
  end
  local content = f:read("*a") or ""
  f:close()

  local origin_url = nil
  local fallback_url = nil
  local cur_remote = nil

  for line in content:gmatch("[^\r\n]+") do
    local sec = line:match("^%s*%[(.+)%]%s*$")
    if sec then
      cur_remote = sec:match('^remote%s+"([^"]+)"$')
    elseif cur_remote then
      local u = line:match("^%s*url%s*=%s*(.+)$")
      if u then
        u = trim(u)
        if cur_remote == "origin" then
          origin_url = u
          break
        elseif not fallback_url then
          fallback_url = u
        end
      end
    end
  end

  local owner, name = parse_github_remote_url(origin_url or fallback_url)
  if not owner or not name then
    quick_repo_cache[dir] = false
    return nil
  end

  local info = {
    owner = owner,
    name = name,
    full_name = owner .. "/" .. name,
  }
  quick_repo_cache[dir] = info
  return info
end

--------------------------------------------------------------------------------
-- Async gh runner
--------------------------------------------------------------------------------

--- Run a `gh` command asynchronously via `vim.system`.
---@param args string[]
---@param opts? { cwd?: string, stdin?: string, allow_exit_codes?: table<number, boolean> }
---@param cb fun(err: string|nil, stdout: string|nil, code?: number)
local function run_gh(args, opts, cb)
  if type(opts) == "function" then
    cb = opts
    opts = {}
  end
  opts = opts or {}

  if vim.fn.executable("gh") ~= 1 then
    vim.schedule(function()
      cb("GitHub CLI (`gh`) is not installed or not in PATH.", nil)
    end)
    return
  end

  local cmd = { "gh" }
  for _, a in ipairs(args) do
    cmd[#cmd + 1] = tostring(a)
  end

  local sys_opts = {
    cwd = opts.cwd or get_cwd(),
    text = true,
  }
  if opts.stdin ~= nil then
    sys_opts.stdin = opts.stdin
  end

  vim.system(cmd, sys_opts, function(res)
    vim.schedule(function()
      local ok_code = (res.code == 0)
        or (opts.allow_exit_codes and opts.allow_exit_codes[res.code] == true)
      if ok_code then
        cb(nil, res.stdout or "", res.code)
      else
        cb(normalize_err(res.stderr, res.stdout, res.code), nil, res.code)
      end
    end)
  end)
end

--- Run a `gh` command and decode stdout as JSON.
---@param args string[]
---@param opts? table
---@param cb fun(err: string|nil, data: any)
local function run_gh_json(args, opts, cb)
  if type(opts) == "function" then
    cb = opts
    opts = {}
  end
  run_gh(args, opts, function(err, stdout)
    if err then
      cb(err, nil)
      return
    end
    local raw = trim(stdout)
    if raw == "" then
      cb(nil, {})
      return
    end
    local ok, decoded = pcall(vim.json.decode, raw)
    if not ok then
      cb("Failed to decode GitHub JSON response: " .. tostring(decoded), nil)
      return
    end
    cb(nil, decoded)
  end)
end

--- Execute a GitHub GraphQL query/mutation via `gh api graphql --input -`.
---@param query string
---@param variables? table
---@param cb fun(err: string|nil, data: table|nil)
local function run_graphql(query, variables, cb)
  local payload = { query = query }
  if variables and next(variables) ~= nil then
    payload.variables = variables
  end
  local ok_enc, body = pcall(vim.json.encode, payload)
  if not ok_enc then
    vim.schedule(function()
      cb("Failed to encode GraphQL payload: " .. tostring(body), nil)
    end)
    return
  end
  run_gh_json({ "api", "graphql", "--input", "-" }, { stdin = body }, function(err, res)
    if err then
      cb(err, nil)
      return
    end
    if type(res) == "table" and type(res.errors) == "table" and #res.errors > 0 then
      local msgs = {}
      for _, e in ipairs(res.errors) do
        if type(e) == "table" and e.message then
          msgs[#msgs + 1] = e.message
        end
      end
      if #msgs > 0 and not res.data then
        cb(table.concat(msgs, "; "), nil)
        return
      end
    end
    cb(nil, type(res) == "table" and res.data or res)
  end)
end

--- Resolve owner/name for the current repository instantly (0ms local `.git/config`
--- parser first, falling back to `M.repo_info` only if unavailable).
---@param cb fun(err: string|nil, info: table|nil)
local function ensure_repo(cb)
  local cwd = get_cwd()
  local quick = M.quick_repo(cwd)
  if quick and quick.owner ~= "" and quick.name ~= "" then
    cb(nil, quick)
    return
  end
  local entry = repo_cache[cwd]
  if entry and (now_ms() - entry.ts) <= TTL.repo_info then
    cb(nil, entry.info)
    return
  end
  M.repo_info(cb)
end

--------------------------------------------------------------------------------
-- Diff Parser
--------------------------------------------------------------------------------

--- Parse a unified git diff into structured file/line entries with exact
--- `old_line`, `new_line`, `side`, and `position` metadata for GitHub inline reviews.
---@param raw_diff string|nil
---@return { raw: string, files: table[] }
function M.parse_diff(raw_diff)
  local raw = type(raw_diff) == "string" and raw_diff:gsub("\r", "") or ""
  local files = {}
  local cur_file = nil
  local old_line = 0
  local new_line = 0
  local position = 0
  local in_hunk = false

  local raw_lines = vim.split(raw, "\n", { plain = true })
  -- Drop trailing empty element produced by final newline
  if #raw_lines > 0 and raw_lines[#raw_lines] == "" then
    raw_lines[#raw_lines] = nil
  end

  local function push_line(entry)
    if cur_file then
      cur_file.lines[#cur_file.lines + 1] = entry
    end
  end

  for _, line in ipairs(raw_lines) do
    local a_path, b_path = line:match("^diff %-%-git a/(.-) b/(.+)$")
    if a_path and b_path then
      cur_file = {
        path = b_path,
        old_path = a_path,
        status = "modified",
        additions = 0,
        deletions = 0,
        lines = {},
      }
      files[#files + 1] = cur_file
      old_line = 0
      new_line = 0
      position = 0
      in_hunk = false
      push_line({
        text = line,
        kind = "file",
        old_line = nil,
        new_line = nil,
        side = nil,
        position = nil,
      })
    elseif cur_file then
      if not in_hunk and line:match("^new file mode") then
        cur_file.status = "added"
        push_line({ text = line, kind = "meta", old_line = nil, new_line = nil, side = nil, position = nil })
      elseif not in_hunk and line:match("^deleted file mode") then
        cur_file.status = "deleted"
        push_line({ text = line, kind = "meta", old_line = nil, new_line = nil, side = nil, position = nil })
      elseif not in_hunk and line:match("^rename from (.+)$") then
        cur_file.status = "renamed"
        cur_file.old_path = line:match("^rename from (.+)$")
        push_line({ text = line, kind = "meta", old_line = nil, new_line = nil, side = nil, position = nil })
      elseif not in_hunk and line:match("^rename to (.+)$") then
        cur_file.status = "renamed"
        cur_file.path = line:match("^rename to (.+)$")
        push_line({ text = line, kind = "meta", old_line = nil, new_line = nil, side = nil, position = nil })
      elseif not in_hunk and (
        line:match("^index ")
        or line:match("^old mode ")
        or line:match("^new mode ")
        or line:match("^similarity index ")
        or line:match("^dissimilarity index ")
        or line:match("^copy from ")
        or line:match("^copy to ")
        or line:match("^%-%-%- ")
        or line:match("^%+%+%+ ")
        or line:match("^Binary files ")
        or line:match("^GIT binary patch")
      ) then
        if line:match("^%-%-%- /dev/null") then
          cur_file.status = "added"
        elseif line:match("^%+%+%+ /dev/null") then
          cur_file.status = "deleted"
        end
        push_line({ text = line, kind = "meta", old_line = nil, new_line = nil, side = nil, position = nil })
      elseif line:match("^@@ ") then
        local o_start, n_start = line:match("^@@ %-(%d+),?%d* %+(%d+),?%d* @@")
        old_line = tonumber(o_start) or 0
        new_line = tonumber(n_start) or 0
        if in_hunk then
          position = position + 1
        end
        in_hunk = true
        push_line({
          text = line,
          kind = "hunk",
          old_line = nil,
          new_line = nil,
          side = nil,
          position = nil,
        })
      elseif in_hunk then
        local prefix = line:sub(1, 1)
        if prefix == "+" then
          position = position + 1
          cur_file.additions = cur_file.additions + 1
          push_line({
            text = line,
            kind = "add",
            old_line = nil,
            new_line = new_line,
            side = "RIGHT",
            position = position,
          })
          new_line = new_line + 1
        elseif prefix == "-" then
          position = position + 1
          cur_file.deletions = cur_file.deletions + 1
          push_line({
            text = line,
            kind = "del",
            old_line = old_line,
            new_line = nil,
            side = "LEFT",
            position = position,
          })
          old_line = old_line + 1
        elseif prefix == "\\" then
          -- "\ No newline at end of file"
          position = position + 1
          push_line({
            text = line,
            kind = "meta",
            old_line = nil,
            new_line = nil,
            side = nil,
            position = position,
          })
        else
          -- Context line (leading space or empty line inside hunk)
          position = position + 1
          push_line({
            text = line,
            kind = "ctx",
            old_line = old_line,
            new_line = new_line,
            side = "RIGHT",
            position = position,
          })
          old_line = old_line + 1
          new_line = new_line + 1
        end
      else
        push_line({ text = line, kind = "meta", old_line = nil, new_line = nil, side = nil, position = nil })
      end
    end
  end

  return { raw = raw, files = files }
end

--------------------------------------------------------------------------------
-- Repository
--------------------------------------------------------------------------------

--- Fetch current repository metadata (cached 5 min per cwd, in-flight deduped).
---@param cb fun(err: string|nil, info: table|nil)
---@param opts? { force?: boolean }
function M.repo_info(cb, opts)
  if type(cb) == "table" and type(opts) == "function" then
    cb, opts = opts, cb
  end
  local cwd = get_cwd()
  local key = make_key(cwd, "repo_info")

  cached_call(key, TTL.repo_info, opts, function(done)
    local fields = table.concat({
      "id",
      "name",
      "owner",
      "nameWithOwner",
      "description",
      "url",
      "stargazerCount",
      "forkCount",
      "defaultBranchRef",
      "isPrivate",
      "hasIssuesEnabled",
      "hasDiscussionsEnabled",
    }, ",")

    local quick = M.quick_repo(cwd)
    local info_res = nil
    local info_err = nil
    local issues_count = 0
    local pending = quick and 2 or 1

    local function finish()
      pending = pending - 1
      if pending > 0 then
        return
      end
      if info_err or not info_res then
        done(info_err or "Failed to fetch repository info", nil)
        return
      end
      info_res.open_issues_count = issues_count
      repo_cache[cwd] = { info = info_res, ts = now_ms() }
      done(nil, info_res)
    end

    if quick then
      run_gh({ "api", string.format("repos/%s/%s", quick.owner, quick.name), "--jq", ".open_issues_count" }, { cwd = cwd }, function(e2, out2)
        if not e2 then
          issues_count = tonumber(trim(out2)) or 0
        end
        finish()
      end)
    end

    run_gh_json({ "repo", "view", "--json", fields }, { cwd = cwd }, function(err, data)
      if err then
        info_err = err
        finish()
        return
      end
      local owner_login = type(data.owner) == "table" and data.owner.login or tostring(data.owner or "")
      local default_branch = type(data.defaultBranchRef) == "table" and data.defaultBranchRef.name or "main"
      info_res = {
        id = data.id,
        owner = owner_login,
        name = data.name or "",
        full_name = data.nameWithOwner or (owner_login ~= "" and (owner_login .. "/" .. (data.name or "")) or ""),
        description = data.description or "",
        url = data.url or "",
        stars = data.stargazerCount or 0,
        forks = data.forkCount or 0,
        default_branch = default_branch,
        is_private = data.isPrivate == true,
        has_issues = data.hasIssuesEnabled == true,
        has_discussions = data.hasDiscussionsEnabled == true,
        open_issues_count = issues_count,
      }

      if not quick and info_res.owner ~= "" and info_res.name ~= "" then
        pending = pending + 1
        run_gh({ "api", string.format("repos/%s/%s", info_res.owner, info_res.name), "--jq", ".open_issues_count" }, { cwd = cwd }, function(e2, out2)
          if not e2 then
            issues_count = tonumber(trim(out2)) or 0
          end
          finish()
        end)
      end
      finish()
    end)
  end, cb)
end

--- Fetch the repository README markdown content (cached 5 min).
---@param cb fun(err: string|nil, markdown: string|nil)
---@param opts? { force?: boolean }
function M.readme(cb, opts)
  if type(cb) == "table" and type(opts) == "function" then
    cb, opts = opts, cb
  end
  local cwd = get_cwd()
  local key = make_key(cwd, "readme")

  cached_call(key, TTL.readme, opts, function(done)
    ensure_repo(function(err, info)
      if err then
        done(err, nil)
        return
      end
      local endpoint = string.format("repos/%s/%s/readme", info.owner, info.name)
      run_gh({ "api", endpoint, "--jq", ".content" }, { cwd = cwd }, function(api_err, stdout)
        if not api_err and trim(stdout) ~= "" then
          done(nil, base64_decode(stdout))
          return
        end
        -- Fallback to `gh repo view`
        run_gh({ "repo", "view" }, { cwd = cwd }, function(view_err, view_out)
          if view_err then
            done(api_err or view_err, nil)
            return
          end
          done(nil, view_out or "")
        end)
      end)
    end)
  end, cb)
end

--------------------------------------------------------------------------------
-- Pull Requests
--------------------------------------------------------------------------------

--- List pull requests for the current repository (cached 30s).
---@param state? "open"|"closed"|"merged"|"all"
---@param cb fun(err: string|nil, prs: table[]|nil)
---@param opts? { force?: boolean }
function M.list_prs(state, cb, opts)
  if type(state) == "function" then
    opts = cb
    cb = state
    state = "open"
  end
  state = state or "open"
  local cwd = get_cwd()
  local key = make_key(cwd, "list_prs:" .. tostring(state))

  cached_call(key, TTL.list_prs, opts, function(done)
    local fields = table.concat({
      "number",
      "title",
      "state",
      "isDraft",
      "author",
      "headRefName",
      "baseRefName",
      "labels",
      "reviewDecision",
      "statusCheckRollup",
      "additions",
      "deletions",
      "changedFiles",
      "createdAt",
      "updatedAt",
      "url",
      "body",
      "comments",
    }, ",")

    run_gh_json({ "pr", "list", "--state", state, "--limit", "50", "--json", fields }, { cwd = cwd }, function(err, data)
      if err then
        done(err, nil)
        return
      end
      done(nil, type(data) == "table" and data or {})
    end)
  end, cb)
end

local PR_DETAIL_QUERY = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      number
      title
      body
      state
      isDraft
      mergeable
      reviewDecision
      author { login }
      headRefName
      baseRefName
      headRefOid
      additions
      deletions
      changedFiles
      url
      createdAt
      updatedAt
      labels(first: 30) {
        nodes { name color }
      }
      comments(first: 100) {
        nodes {
          id
          databaseId
          author { login }
          body
          createdAt
          updatedAt
        }
      }
      reviews(first: 50) {
        nodes {
          id
          author { login }
          state
          body
          submittedAt
        }
      }
      reviewThreads(first: 100) {
        nodes {
          id
          isResolved
          isOutdated
          path
          line
          originalLine
          startLine
          diffSide
          comments(first: 50) {
            nodes {
              id
              databaseId
              author { login }
              body
              createdAt
              diffHunk
            }
          }
        }
      }
    }
  }
}
]]

--- Fetch detailed PR information including comments, reviews, and review threads via GraphQL (cached 60s).
---@param num number|string
---@param cb fun(err: string|nil, pr: table|nil)
---@param opts? { force?: boolean }
function M.pr_detail(num, cb, opts)
  local pr_num = tonumber(num)
  if not pr_num then
    vim.schedule(function()
      cb("Invalid PR number: " .. tostring(num), nil)
    end)
    return
  end

  local cwd = get_cwd()
  local key = make_key(cwd, "pr_detail:" .. tostring(pr_num))

  cached_call(key, TTL.pr_detail, opts, function(done)
    ensure_repo(function(err, info)
      if err then
        done(err, nil)
        return
      end
      run_graphql(PR_DETAIL_QUERY, {
        owner = info.owner,
        name = info.name,
        number = pr_num,
      }, function(gql_err, data)
        if gql_err then
          done(gql_err, nil)
          return
        end
        local pr = data and data.repository and data.repository.pullRequest
        if not pr then
          done("Pull request #" .. tostring(pr_num) .. " not found.", nil)
          return
        end

        local labels = {}
        if pr.labels and type(pr.labels.nodes) == "table" then
          for _, l in ipairs(pr.labels.nodes) do
            labels[#labels + 1] = { name = l.name, color = l.color }
          end
        end

        local comments = {}
        if pr.comments and type(pr.comments.nodes) == "table" then
          for _, c in ipairs(pr.comments.nodes) do
            comments[#comments + 1] = {
              id = c.id,
              databaseId = c.databaseId,
              author = type(c.author) == "table" and c.author.login or "ghost",
              body = c.body or "",
              createdAt = c.createdAt or "",
              updatedAt = c.updatedAt or "",
            }
          end
        end

        local reviews = {}
        if pr.reviews and type(pr.reviews.nodes) == "table" then
          for _, r in ipairs(pr.reviews.nodes) do
            reviews[#reviews + 1] = {
              id = r.id,
              author = type(r.author) == "table" and r.author.login or "ghost",
              state = r.state or "",
              body = r.body or "",
              submittedAt = r.submittedAt or "",
            }
          end
        end

        local threads = {}
        if pr.reviewThreads and type(pr.reviewThreads.nodes) == "table" then
          for _, t in ipairs(pr.reviewThreads.nodes) do
            local t_comments = {}
            if t.comments and type(t.comments.nodes) == "table" then
              for _, c in ipairs(t.comments.nodes) do
                t_comments[#t_comments + 1] = {
                  id = c.id,
                  databaseId = c.databaseId,
                  author = type(c.author) == "table" and c.author.login or "ghost",
                  body = c.body or "",
                  createdAt = c.createdAt or "",
                  diffHunk = c.diffHunk or "",
                }
              end
            end
            threads[#threads + 1] = {
              id = t.id,
              isResolved = t.isResolved == true,
              isOutdated = t.isOutdated == true,
              path = t.path or "",
              line = t.line ~= vim.NIL and t.line or nil,
              originalLine = t.originalLine ~= vim.NIL and t.originalLine or nil,
              startLine = t.startLine ~= vim.NIL and t.startLine or nil,
              diffSide = t.diffSide or "RIGHT",
              comments = t_comments,
            }
          end
        end

        done(nil, {
          number = pr.number,
          title = pr.title or "",
          body = pr.body or "",
          state = pr.state or "",
          isDraft = pr.isDraft == true,
          mergeable = pr.mergeable or "",
          reviewDecision = pr.reviewDecision ~= vim.NIL and pr.reviewDecision or nil,
          author = type(pr.author) == "table" and pr.author.login or "ghost",
          headRefName = pr.headRefName or "",
          baseRefName = pr.baseRefName or "",
          headRefOid = pr.headRefOid or "",
          additions = pr.additions or 0,
          deletions = pr.deletions or 0,
          changedFiles = pr.changedFiles or 0,
          url = pr.url or "",
          createdAt = pr.createdAt or "",
          updatedAt = pr.updatedAt or "",
          labels = labels,
          comments = comments,
          reviews = reviews,
          threads = threads,
        })
      end)
    end)
  end, cb)
end

--- Synthesize a unified diff from GitHub REST `/pulls/<num>/files` response.
local function files_json_to_diff(files)
  local out = {}
  for _, f in ipairs(files or {}) do
    local path = f.filename or ""
    local prev = f.previous_filename or path
    if path ~= "" then
      out[#out + 1] = string.format("diff --git a/%s b/%s", prev, path)
      if f.status == "added" then
        out[#out + 1] = "new file mode 100644"
      elseif f.status == "removed" then
        out[#out + 1] = "deleted file mode 100644"
      end
      out[#out + 1] = "--- a/" .. prev
      out[#out + 1] = "+++ b/" .. path
      if type(f.patch) == "string" and f.patch ~= "" then
        out[#out + 1] = f.patch
      end
    end
  end
  return table.concat(out, "\n")
end

--- Fetch and parse the unified diff for a pull request, with automatic REST API fallbacks (cached 60s).
---@param num number|string
---@param cb fun(err: string|nil, diff: { raw: string, files: table[] }|nil)
---@param opts? { force?: boolean }
function M.pr_diff(num, cb, opts)
  local pr_str = tostring(num)
  local cwd = get_cwd()
  local key = make_key(cwd, "pr_diff:" .. pr_str)

  cached_call(key, TTL.pr_diff, opts, function(done)
    local function fallback_files_api()
      ensure_repo(function(rerr, repo)
        if rerr or not repo or not repo.owner or not repo.name then
          done(rerr or "failed to load PR diff", nil)
          return
        end
        local ep = string.format("repos/%s/%s/pulls/%s/files", repo.owner, repo.name, pr_str)
        run_gh({ "api", "--paginate", ep }, { cwd = cwd }, function(ferr, fstdout)
          if ferr then
            done(ferr, nil)
            return
          end
          local ok_j, decoded = pcall(vim.json.decode, fstdout or "[]")
          if not ok_j or type(decoded) ~= "table" then
            done("failed to parse PR files response", nil)
            return
          end
          local raw = files_json_to_diff(decoded)
          done(nil, M.parse_diff(raw))
        end)
      end)
    end

    local function fallback_rest_diff()
      ensure_repo(function(rerr, repo)
        if rerr or not repo or not repo.owner or not repo.name then
          fallback_files_api()
          return
        end
        local ep = string.format("repos/%s/%s/pulls/%s", repo.owner, repo.name, pr_str)
        run_gh({ "api", "-H", "Accept: application/vnd.github.v3.diff", ep }, { cwd = cwd }, function(aerr, astdout)
          local cleaned = M.strip_ansi(astdout or "")
          if not aerr and trim(cleaned) ~= "" then
            local parsed = M.parse_diff(cleaned)
            if parsed and #parsed.files > 0 then
              done(nil, parsed)
              return
            end
          end
          fallback_files_api()
        end)
      end)
    end

    run_gh({ "pr", "diff", pr_str, "--color=never" }, { cwd = cwd }, function(err, stdout)
      local cleaned = M.strip_ansi(stdout or "")
      if not err and trim(cleaned) ~= "" then
        local parsed = M.parse_diff(cleaned)
        if parsed and #parsed.files > 0 then
          done(nil, parsed)
          return
        end
      end
      fallback_rest_diff()
    end)
  end, cb)
end

--- Fetch status checks for a pull request (cached 60s).
--- Note: `gh pr checks` returns exit code 8 when checks are pending/failing;
--- stdout still holds valid JSON and must not be treated as an error.
---@param num number|string
---@param cb fun(err: string|nil, checks: table[]|nil)
---@param opts? { force?: boolean }
function M.pr_checks(num, cb, opts)
  local pr_str = tostring(num)
  local cwd = get_cwd()
  local key = make_key(cwd, "pr_checks:" .. pr_str)

  cached_call(key, TTL.pr_checks, opts, function(done)
    local fields = "name,state,bucket,workflow,link,startedAt,completedAt,description"
    run_gh(
      { "pr", "checks", pr_str, "--json", fields },
      { cwd = cwd, allow_exit_codes = { [1] = true, [8] = true } },
      function(err, stdout, code)
        if err then
          done(err, nil)
          return
        end
        local raw = trim(stdout)
        if raw == "" then
          done(nil, {})
          return
        end
        local ok, decoded = pcall(vim.json.decode, raw)
        if not ok then
          if code ~= 0 then
            done(raw, nil)
          else
            done("Failed to decode PR checks JSON: " .. tostring(decoded), nil)
          end
          return
        end
        done(nil, type(decoded) == "table" and decoded or {})
      end
    )
  end, cb)
end

--- Post a top-level comment on a pull request.
---@param num number|string
---@param body string
---@param cb fun(err: string|nil, out: string|nil)
function M.pr_comment(num, body, cb)
  run_gh({ "pr", "comment", tostring(num), "--body", body or "" }, function(err, out)
    if not err then
      M.invalidate("pr_detail:" .. tostring(num))
      M.invalidate("list_prs")
    end
    cb(err, out)
  end)
end

--- Post a single inline review comment (single-line or multi-line) on a PR.
---@param num number|string
---@param opts { commit_id: string, path: string, body: string, line: number, side?: "LEFT"|"RIGHT", start_line?: number, start_side?: "LEFT"|"RIGHT" }
---@param cb fun(err: string|nil, data: table|nil)
function M.pr_single_line_comment(num, opts, cb)
  opts = opts or {}
  ensure_repo(function(err, info)
    if err then
      cb(err, nil)
      return
    end
    local payload = {
      commit_id = opts.commit_id,
      path = opts.path,
      body = opts.body or "",
      line = tonumber(opts.line),
      side = opts.side or "RIGHT",
    }
    if opts.start_line and tonumber(opts.start_line) and tonumber(opts.start_line) ~= payload.line then
      payload.start_line = tonumber(opts.start_line)
      payload.start_side = opts.start_side or payload.side
    end
    local ok_enc, encoded = pcall(vim.json.encode, payload)
    if not ok_enc then
      cb("Failed to encode review comment payload: " .. tostring(encoded), nil)
      return
    end
    local endpoint = string.format("repos/%s/%s/pulls/%s/comments", info.owner, info.name, tostring(num))
    run_gh_json({ "api", "-X", "POST", endpoint, "--input", "-" }, { stdin = encoded }, function(aerr, data)
      if not aerr then
        M.invalidate("pr_detail:" .. tostring(num))
      end
      cb(aerr, data)
    end)
  end)
end

--- Submit a full GitHub PR review (optionally with batched inline comments).
---@param num number|string
---@param opts { event: "APPROVE"|"REQUEST_CHANGES"|"COMMENT", body?: string, commit_id?: string, comments?: table[] }
---@param cb fun(err: string|nil, data: table|nil)
function M.pr_submit_review(num, opts, cb)
  opts = opts or {}
  ensure_repo(function(err, info)
    if err then
      cb(err, nil)
      return
    end
    local payload = {
      event = opts.event or "COMMENT",
      body = opts.body or "",
    }
    if opts.commit_id and opts.commit_id ~= "" then
      payload.commit_id = opts.commit_id
    end
    if type(opts.comments) == "table" and #opts.comments > 0 then
      local formatted = {}
      for _, c in ipairs(opts.comments) do
        local item = {
          path = c.path,
          line = tonumber(c.line),
          side = c.side or "RIGHT",
          body = c.body or "",
        }
        if c.start_line and tonumber(c.start_line) and tonumber(c.start_line) ~= item.line then
          item.start_line = tonumber(c.start_line)
          item.start_side = c.start_side or item.side
        end
        formatted[#formatted + 1] = item
      end
      payload.comments = formatted
    end
    local ok_enc, encoded = pcall(vim.json.encode, payload)
    if not ok_enc then
      cb("Failed to encode review payload: " .. tostring(encoded), nil)
      return
    end
    local endpoint = string.format("repos/%s/%s/pulls/%s/reviews", info.owner, info.name, tostring(num))
    run_gh_json({ "api", "-X", "POST", endpoint, "--input", "-" }, { stdin = encoded }, function(aerr, data)
      if not aerr then
        M.invalidate("pr_detail:" .. tostring(num))
        M.invalidate("list_prs")
      end
      cb(aerr, data)
    end)
  end)
end

--- Reply to an existing inline review comment thread.
---@param num number|string
---@param comment_db_id number|string
---@param body string
---@param cb fun(err: string|nil, data: table|nil)
function M.pr_reply_comment(num, comment_db_id, body, cb)
  ensure_repo(function(err, info)
    if err then
      cb(err, nil)
      return
    end
    local ok_enc, encoded = pcall(vim.json.encode, { body = body or "" })
    if not ok_enc then
      cb("Failed to encode reply payload: " .. tostring(encoded), nil)
      return
    end
    local endpoint = string.format(
      "repos/%s/%s/pulls/%s/comments/%s/replies",
      info.owner,
      info.name,
      tostring(num),
      tostring(comment_db_id)
    )
    run_gh_json({ "api", "-X", "POST", endpoint, "--input", "-" }, { stdin = encoded }, function(aerr, data)
      if not aerr then
        M.invalidate("pr_detail:" .. tostring(num))
      end
      cb(aerr, data)
    end)
  end)
end

local RESOLVE_THREAD_MUTATION = [[
mutation($threadId: ID!) {
  resolveReviewThread(input: { threadId: $threadId }) {
    thread { id isResolved }
  }
}
]]

local UNRESOLVE_THREAD_MUTATION = [[
mutation($threadId: ID!) {
  unresolveReviewThread(input: { threadId: $threadId }) {
    thread { id isResolved }
  }
}
]]

--- Resolve or unresolve a PR review thread via GraphQL.
---@param thread_id string
---@param resolve boolean
---@param cb fun(err: string|nil, thread: table|nil)
function M.pr_resolve_thread(thread_id, resolve, cb)
  local query = resolve and RESOLVE_THREAD_MUTATION or UNRESOLVE_THREAD_MUTATION
  local field = resolve and "resolveReviewThread" or "unresolveReviewThread"
  run_graphql(query, { threadId = thread_id }, function(err, data)
    if err then
      cb(err, nil)
      return
    end
    M.invalidate("pr_detail")
    local thread = data and data[field] and data[field].thread or nil
    cb(nil, thread)
  end)
end

--- Merge a pull request using merge, squash, or rebase.
---@param num number|string
---@param method? "merge"|"squash"|"rebase"
---@param cb fun(err: string|nil, out: string|nil)
function M.pr_merge(num, method, cb)
  if type(method) == "function" then
    cb = method
    method = "merge"
  end
  method = method or "merge"
  local flag = "--merge"
  if method == "squash" then
    flag = "--squash"
  elseif method == "rebase" then
    flag = "--rebase"
  end
  run_gh({ "pr", "merge", tostring(num), flag }, function(err, out)
    if not err then
      M.invalidate("pr_detail:" .. tostring(num))
      M.invalidate("list_prs")
    end
    cb(err, out)
  end)
end

--- Check out a pull request branch locally.
---@param num number|string
---@param cb fun(err: string|nil, out: string|nil)
function M.pr_checkout(num, cb)
  run_gh({ "pr", "checkout", tostring(num) }, cb)
end

--- Close or reopen a pull request.
---@param num number|string
---@param close boolean
---@param cb fun(err: string|nil, out: string|nil)
function M.pr_toggle_state(num, close, cb)
  local subcmd = close and "close" or "reopen"
  run_gh({ "pr", subcmd, tostring(num) }, function(err, out)
    if not err then
      M.invalidate("pr_detail:" .. tostring(num))
      M.invalidate("list_prs")
    end
    cb(err, out)
  end)
end

--- Create a new pull request.
---@param opts { title: string, body?: string, base?: string, draft?: boolean }
---@param cb fun(err: string|nil, out: string|nil)
function M.pr_create(opts, cb)
  opts = opts or {}
  local args = { "pr", "create", "--title", opts.title or "", "--body", opts.body or "" }
  if opts.base and opts.base ~= "" then
    args[#args + 1] = "--base"
    args[#args + 1] = opts.base
  end
  if opts.draft then
    args[#args + 1] = "--draft"
  end
  run_gh(args, function(err, out)
    if not err then
      M.invalidate("list_prs")
    end
    cb(err, out)
  end)
end

--------------------------------------------------------------------------------
-- CI / GitHub Actions
--------------------------------------------------------------------------------

--- List recent GitHub Actions workflow runs (cached 30s).
---@param cb fun(err: string|nil, runs: table[]|nil)
---@param opts? { force?: boolean }
function M.list_runs(cb, opts)
  if type(cb) == "table" and type(opts) == "function" then
    cb, opts = opts, cb
  end
  local cwd = get_cwd()
  local key = make_key(cwd, "list_runs")

  cached_call(key, TTL.list_runs, opts, function(done)
    local fields = table.concat({
      "databaseId",
      "displayTitle",
      "workflowName",
      "status",
      "conclusion",
      "headBranch",
      "event",
      "createdAt",
      "updatedAt",
      "url",
      "number",
      "headSha",
    }, ",")
    run_gh_json({ "run", "list", "--limit", "40", "--json", fields }, { cwd = cwd }, function(err, data)
      if err then
        done(err, nil)
        return
      end
      done(nil, type(data) == "table" and data or {})
    end)
  end, cb)
end

--- Fetch detailed workflow run info including jobs & steps (cached 60s).
---@param run_id number|string
---@param cb fun(err: string|nil, run: table|nil)
---@param opts? { force?: boolean }
function M.run_detail(run_id, cb, opts)
  local rid = tostring(run_id)
  local cwd = get_cwd()
  local key = make_key(cwd, "run_detail:" .. rid)

  cached_call(key, TTL.run_detail, opts, function(done)
    local fields = table.concat({
      "databaseId",
      "jobs",
      "status",
      "conclusion",
      "workflowName",
      "displayTitle",
      "headBranch",
      "url",
      "createdAt",
      "event",
      "headSha",
    }, ",")
    run_gh_json({ "run", "view", rid, "--json", fields }, { cwd = cwd }, function(err, data)
      if not err and type(data) == "table" and not data.databaseId then
        data.databaseId = tonumber(run_id) or run_id
      end
      done(err, data)
    end)
  end, cb)
end

--- Fetch ANSI-stripped logs for a specific workflow job (cached 2 min).
---@param run_id number|string
---@param job_id number|string
---@param failed_only? boolean
---@param cb fun(err: string|nil, lines: string[]|nil)
---@param opts? { force?: boolean }
function M.job_logs(run_id, job_id, failed_only, cb, opts)
  if type(failed_only) == "function" then
    opts = cb
    cb = failed_only
    failed_only = false
  end
  local rid = tostring(run_id)
  local jid = job_id ~= nil and tostring(job_id) or ""
  local cwd = get_cwd()
  local key = make_key(cwd, string.format("job_logs:%s:%s:%s", rid, jid, tostring(failed_only == true)))

  cached_call(key, TTL.job_logs, opts, function(done)
    local args = { "run", "view" }
    if jid ~= "" then
      args[#args + 1] = "--job"
      args[#args + 1] = jid
    elseif rid ~= "" and rid ~= "nil" then
      args[#args + 1] = rid
    end
    args[#args + 1] = failed_only and "--log-failed" or "--log"

    local function finish_logs(stdout)
      local clean = M.strip_ansi(stdout or "")
      local lines = vim.split(clean, "\n", { plain = true })
      if #lines > 0 and lines[#lines] == "" then
        lines[#lines] = nil
      end
      if #lines == 0 then
        lines = { "(no log output)" }
      end
      done(nil, lines)
    end

    run_gh(args, { cwd = cwd }, function(err, stdout)
      if not err and trim(stdout or "") ~= "" then
        finish_logs(stdout)
        return
      end
      -- Fallback to direct REST job logs endpoint if `gh run view --job --log` fails
      if jid ~= "" then
        ensure_repo(function(rerr, repo)
          if rerr or not repo or not repo.owner or not repo.name then
            done(err or rerr or "failed to fetch job logs", nil)
            return
          end
          local ep = string.format("repos/%s/%s/actions/jobs/%s/logs", repo.owner, repo.name, jid)
          run_gh({ "api", ep }, { cwd = cwd }, function(aerr, astdout)
            if aerr then
              done(err or aerr, nil)
              return
            end
            finish_logs(astdout)
          end)
        end)
        return
      end
      done(err or "failed to fetch job logs", nil)
    end)
  end, cb)
end

--- Re-run a workflow run (all jobs or only failed jobs).
---@param run_id number|string
---@param failed_only? boolean
---@param cb fun(err: string|nil, out: string|nil)
function M.run_rerun(run_id, failed_only, cb)
  if type(failed_only) == "function" then
    cb = failed_only
    failed_only = false
  end
  local args = { "run", "rerun", tostring(run_id) }
  if failed_only then
    args[#args + 1] = "--failed"
  end
  run_gh(args, function(err, out)
    if not err then
      M.invalidate("list_runs")
      M.invalidate("run_detail:" .. tostring(run_id))
      M.invalidate("job_logs:" .. tostring(run_id))
    end
    cb(err, out)
  end)
end

--- Cancel an in-progress workflow run.
---@param run_id number|string
---@param cb fun(err: string|nil, out: string|nil)
function M.run_cancel(run_id, cb)
  run_gh({ "run", "cancel", tostring(run_id) }, function(err, out)
    if not err then
      M.invalidate("list_runs")
      M.invalidate("run_detail:" .. tostring(run_id))
    end
    cb(err, out)
  end)
end

--------------------------------------------------------------------------------
-- Issues
--------------------------------------------------------------------------------

--- List issues for the current repository (cached 30s).
---@param state? "open"|"closed"|"all"
---@param cb fun(err: string|nil, issues: table[]|nil)
---@param opts? { force?: boolean }
function M.list_issues(state, cb, opts)
  if type(state) == "function" then
    opts = cb
    cb = state
    state = "open"
  end
  state = state or "open"
  local cwd = get_cwd()
  local key = make_key(cwd, "list_issues:" .. tostring(state))

  cached_call(key, TTL.list_issues, opts, function(done)
    local fields = table.concat({
      "number",
      "title",
      "state",
      "author",
      "labels",
      "assignees",
      "comments",
      "createdAt",
      "updatedAt",
      "url",
      "body",
    }, ",")
    run_gh_json({ "issue", "list", "--state", state, "--limit", "50", "--json", fields }, { cwd = cwd }, function(err, data)
      if err then
        done(err, nil)
        return
      end
      done(nil, type(data) == "table" and data or {})
    end)
  end, cb)
end

--- Fetch detailed view of a single issue (cached 60s).
---@param num number|string
---@param cb fun(err: string|nil, issue: table|nil)
---@param opts? { force?: boolean }
function M.issue_detail(num, cb, opts)
  local num_str = tostring(num)
  local cwd = get_cwd()
  local key = make_key(cwd, "issue_detail:" .. num_str)

  cached_call(key, TTL.issue_detail, opts, function(done)
    local fields = table.concat({
      "number",
      "title",
      "body",
      "state",
      "author",
      "labels",
      "assignees",
      "comments",
      "createdAt",
      "updatedAt",
      "url",
    }, ",")
    run_gh_json({ "issue", "view", num_str, "--json", fields }, { cwd = cwd }, done)
  end, cb)
end

--- Post a comment on an issue.
---@param num number|string
---@param body string
---@param cb fun(err: string|nil, out: string|nil)
function M.issue_comment(num, body, cb)
  run_gh({ "issue", "comment", tostring(num), "--body", body or "" }, function(err, out)
    if not err then
      M.invalidate("issue_detail:" .. tostring(num))
      M.invalidate("list_issues")
    end
    cb(err, out)
  end)
end

--- Create a new issue.
---@param opts { title: string, body?: string, labels?: string[] }
---@param cb fun(err: string|nil, out: string|nil)
function M.issue_create(opts, cb)
  opts = opts or {}
  local args = { "issue", "create", "--title", opts.title or "", "--body", opts.body or "" }
  if type(opts.labels) == "table" then
    for _, l in ipairs(opts.labels) do
      args[#args + 1] = "--label"
      args[#args + 1] = l
    end
  end
  run_gh(args, function(err, out)
    if not err then
      M.invalidate("list_issues")
      M.invalidate("repo_info")
    end
    cb(err, out)
  end)
end

--- Close or reopen an issue.
---@param num number|string
---@param close boolean
---@param cb fun(err: string|nil, out: string|nil)
function M.issue_toggle_state(num, close, cb)
  local subcmd = close and "close" or "reopen"
  run_gh({ "issue", subcmd, tostring(num) }, function(err, out)
    if not err then
      M.invalidate("issue_detail:" .. tostring(num))
      M.invalidate("list_issues")
      M.invalidate("repo_info")
    end
    cb(err, out)
  end)
end

--------------------------------------------------------------------------------
-- Discussions (GraphQL)
--------------------------------------------------------------------------------

local LIST_DISCUSSIONS_QUERY = [[
query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    hasDiscussionsEnabled
    discussionCategories(first: 25) {
      nodes {
        id
        name
        emoji
      }
    }
    discussions(first: 40, orderBy: { field: UPDATED_AT, direction: DESC }) {
      nodes {
        id
        number
        title
        body
        url
        createdAt
        updatedAt
        upvoteCount
        isAnswered
        author { login }
        category { id name emoji }
        comments { totalCount }
      }
    }
  }
}
]]

--- List GitHub Discussions and categories for the current repository (cached 30s).
---@param cb fun(err: string|nil, res: { enabled: boolean, categories: table[], items: table[] }|nil)
---@param opts? { force?: boolean }
function M.list_discussions(cb, opts)
  if type(cb) == "table" and type(opts) == "function" then
    cb, opts = opts, cb
  end
  local cwd = get_cwd()
  local key = make_key(cwd, "list_discussions")

  cached_call(key, TTL.list_discussions, opts, function(done)
    ensure_repo(function(err, info)
      if err then
        done(err, nil)
        return
      end
      run_graphql(LIST_DISCUSSIONS_QUERY, { owner = info.owner, name = info.name }, function(gql_err, data)
        if gql_err then
          done(gql_err, nil)
          return
        end
        local repo = data and data.repository
        if not repo then
          done("Repository not found.", nil)
          return
        end

        local categories = {}
        if repo.discussionCategories and type(repo.discussionCategories.nodes) == "table" then
          for _, c in ipairs(repo.discussionCategories.nodes) do
            categories[#categories + 1] = {
              id = c.id,
              name = c.name or "",
              emoji = c.emoji or "",
            }
          end
        end

        local items = {}
        if repo.discussions and type(repo.discussions.nodes) == "table" then
          for _, d in ipairs(repo.discussions.nodes) do
            items[#items + 1] = {
              id = d.id,
              number = d.number,
              title = d.title or "",
              category = type(d.category) == "table" and d.category.name or "",
              author = type(d.author) == "table" and d.author.login or "ghost",
              commentCount = type(d.comments) == "table" and (d.comments.totalCount or 0) or 0,
              upvotes = d.upvoteCount or 0,
              answered = d.isAnswered == true,
              createdAt = d.createdAt or "",
              updatedAt = d.updatedAt or "",
              url = d.url or "",
              body = d.body or "",
            }
          end
        end

        done(nil, {
          enabled = repo.hasDiscussionsEnabled == true,
          categories = categories,
          items = items,
        })
      end)
    end)
  end, cb)
end

local DISCUSSION_DETAIL_QUERY = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    discussion(number: $number) {
      id
      number
      title
      body
      url
      createdAt
      updatedAt
      upvoteCount
      isAnswered
      author { login }
      category { id name emoji }
      comments(first: 50) {
        nodes {
          id
          body
          createdAt
          updatedAt
          upvoteCount
          isAnswer
          author { login }
          replies(first: 30) {
            nodes {
              id
              body
              createdAt
              updatedAt
              upvoteCount
              isAnswer
              author { login }
            }
          }
        }
      }
    }
  }
}
]]

--- Fetch detailed discussion including comments and nested replies (cached 60s).
---@param num number|string
---@param cb fun(err: string|nil, discussion: table|nil)
---@param opts? { force?: boolean }
function M.discussion_detail(num, cb, opts)
  local disc_num = tonumber(num)
  if not disc_num then
    vim.schedule(function()
      cb("Invalid discussion number: " .. tostring(num), nil)
    end)
    return
  end

  local cwd = get_cwd()
  local key = make_key(cwd, "discussion_detail:" .. tostring(disc_num))

  cached_call(key, TTL.discussion_detail, opts, function(done)
    ensure_repo(function(err, info)
      if err then
        done(err, nil)
        return
      end
      run_graphql(DISCUSSION_DETAIL_QUERY, {
        owner = info.owner,
        name = info.name,
        number = disc_num,
      }, function(gql_err, data)
        if gql_err then
          done(gql_err, nil)
          return
        end
        local d = data and data.repository and data.repository.discussion
        if not d then
          done("Discussion #" .. tostring(disc_num) .. " not found.", nil)
          return
        end

        local comments = {}
        if d.comments and type(d.comments.nodes) == "table" then
          for _, c in ipairs(d.comments.nodes) do
            local replies = {}
            if c.replies and type(c.replies.nodes) == "table" then
              for _, r in ipairs(c.replies.nodes) do
                replies[#replies + 1] = {
                  id = r.id,
                  author = type(r.author) == "table" and r.author.login or "ghost",
                  body = r.body or "",
                  createdAt = r.createdAt or "",
                  updatedAt = r.updatedAt or "",
                  upvotes = r.upvoteCount or 0,
                  isAnswer = r.isAnswer == true,
                }
              end
            end
            comments[#comments + 1] = {
              id = c.id,
              author = type(c.author) == "table" and c.author.login or "ghost",
              body = c.body or "",
              createdAt = c.createdAt or "",
              updatedAt = c.updatedAt or "",
              upvotes = c.upvoteCount or 0,
              isAnswer = c.isAnswer == true,
              replies = replies,
            }
          end
        end

        done(nil, {
          id = d.id,
          number = d.number,
          title = d.title or "",
          body = d.body or "",
          url = d.url or "",
          createdAt = d.createdAt or "",
          updatedAt = d.updatedAt or "",
          upvotes = d.upvoteCount or 0,
          answered = d.isAnswered == true,
          author = type(d.author) == "table" and d.author.login or "ghost",
          category = type(d.category) == "table" and d.category.name or "",
          comments = comments,
        })
      end)
    end)
  end, cb)
end

local ADD_DISCUSSION_COMMENT_MUTATION = [[
mutation($discussionId: ID!, $body: String!, $replyToId: ID) {
  addDiscussionComment(input: { discussionId: $discussionId, body: $body, replyToId: $replyToId }) {
    comment {
      id
      body
      createdAt
      author { login }
    }
  }
}
]]

--- Add a comment (or nested reply) to a GitHub Discussion.
---@param discussion_id string
---@param body string
---@param reply_to_id? string|nil
---@param cb fun(err: string|nil, comment: table|nil)
function M.discussion_comment(discussion_id, body, reply_to_id, cb)
  if type(reply_to_id) == "function" then
    cb = reply_to_id
    reply_to_id = nil
  end
  local vars = {
    discussionId = discussion_id,
    body = body or "",
  }
  if reply_to_id and reply_to_id ~= "" then
    vars.replyToId = reply_to_id
  end
  run_graphql(ADD_DISCUSSION_COMMENT_MUTATION, vars, function(err, data)
    if err then
      cb(err, nil)
      return
    end
    M.invalidate("discussion_detail")
    M.invalidate("list_discussions")
    local comment = data and data.addDiscussionComment and data.addDiscussionComment.comment or nil
    cb(nil, comment)
  end)
end

local CREATE_DISCUSSION_MUTATION = [[
mutation($repositoryId: ID!, $categoryId: ID!, $title: String!, $body: String!) {
  createDiscussion(input: { repositoryId: $repositoryId, categoryId: $categoryId, title: $title, body: $body }) {
    discussion {
      id
      number
      title
      url
    }
  }
}
]]

--- Create a new GitHub Discussion.
---@param repo_id string
---@param category_id string
---@param title string
---@param body string
---@param cb fun(err: string|nil, discussion: table|nil)
function M.discussion_create(repo_id, category_id, title, body, cb)
  run_graphql(CREATE_DISCUSSION_MUTATION, {
    repositoryId = repo_id,
    categoryId = category_id,
    title = title or "",
    body = body or "",
  }, function(err, data)
    if err then
      cb(err, nil)
      return
    end
    M.invalidate("list_discussions")
    local discussion = data and data.createDiscussion and data.createDiscussion.discussion or nil
    cb(nil, discussion)
  end)
end

--------------------------------------------------------------------------------
-- User Profiles & Circular Avatars
--------------------------------------------------------------------------------

local avatar_inflight = {}

local function sanitize_login(login)
  if type(login) ~= "string" then
    return ""
  end
  local cleaned = login:gsub("^@", "")
  return (cleaned:gsub("[^%w%-%._]", ""))
end

local function avatar_cache_dir()
  local dir = require("charm.core.util").data_dir() .. "/gh-avatars"
  if vim.fn.isdirectory(dir) == 0 then
    pcall(vim.fn.mkdir, dir, "p")
  end
  return dir
end

local function file_ready(path)
  if type(path) ~= "string" or path == "" or vim.fn.filereadable(path) ~= 1 then
    return false
  end
  local uv = vim.uv or vim.loop
  local st = uv and uv.fs_stat and uv.fs_stat(path) or nil
  return st ~= nil and (st.size or 0) > 100
end

--- Compute the local cached PNG path for a GitHub user's avatar.
---@param login string
---@return string|nil
function M.user_avatar_path(login)
  local safe = sanitize_login(login)
  if safe == "" then
    return nil
  end
  return avatar_cache_dir() .. "/" .. safe .. ".png"
end

--- Fetch a GitHub user's public profile via `gh api users/<login>` (10m cache + dedup).
---@param login string
---@param cb fun(err: string|nil, profile: table|nil)
---@param opts? { force?: boolean }
function M.user_profile(login, cb, opts)
  local safe = sanitize_login(login)
  if safe == "" then
    vim.schedule(function()
      cb("invalid GitHub login", nil)
    end)
    return
  end
  local key = "global|user_profile:" .. safe
  cached_call(key, TTL.user_profile, opts, function(done)
    run_gh_json({ "api", "users/" .. safe }, function(err, data)
      if err or type(data) ~= "table" then
        done(err or ("Failed to fetch user @" .. safe), nil)
        return
      end
      done(nil, {
        login = data.login or safe,
        name = (type(data.name) == "string" and data.name ~= "") and data.name or nil,
        bio = (type(data.bio) == "string" and data.bio ~= "") and data.bio or nil,
        company = (type(data.company) == "string" and data.company ~= "") and data.company or nil,
        location = (type(data.location) == "string" and data.location ~= "") and data.location or nil,
        blog = (type(data.blog) == "string" and data.blog ~= "") and data.blog or nil,
        html_url = data.html_url or ("https://github.com/" .. safe),
        avatar_url = data.avatar_url or ("https://github.com/" .. safe .. ".png?size=64"),
        followers = tonumber(data.followers) or 0,
        following = tonumber(data.following) or 0,
        public_repos = tonumber(data.public_repos) or 0,
        created_at = data.created_at or "",
      })
    end)
  end, cb)
end

--- Download and cache a circular PNG32 avatar for a GitHub user (async + deduplicated).
---@param login string
---@param cb fun(err: string|nil, path: string|nil)
function M.user_avatar(login, cb)
  local safe = sanitize_login(login)
  if safe == "" then
    vim.schedule(function()
      if cb then
        cb("invalid GitHub login", nil)
      end
    end)
    return
  end

  local dir = avatar_cache_dir()
  local path = dir .. "/" .. safe .. ".png"
  if file_ready(path) then
    if cb then
      vim.schedule(function()
        cb(nil, path)
      end)
    end
    return
  end

  if avatar_inflight[safe] then
    if cb then
      avatar_inflight[safe][#avatar_inflight[safe] + 1] = cb
    end
    return
  end

  local waiters = {}
  if cb then
    waiters[1] = cb
  end
  avatar_inflight[safe] = waiters

  local function finish(err, res_path)
    local q = avatar_inflight[safe] or waiters
    avatar_inflight[safe] = nil
    vim.schedule(function()
      for _, fn in ipairs(q) do
        pcall(fn, err, res_path)
      end
    end)
  end

  if vim.fn.executable("curl") ~= 1 then
    finish("curl is not installed", nil)
    return
  end

  local uv = vim.uv or vim.loop
  local pid = tostring(vim.fn.getpid())
  local raw_tmp = dir .. "/" .. safe .. ".raw." .. pid .. ".png"
  local out_tmp = dir .. "/" .. safe .. ".out." .. pid .. ".png"
  local url = "https://github.com/" .. safe .. ".png?size=64"

  vim.system({ "curl", "-fsSL", "-m", "8", "-o", raw_tmp, url }, { text = false }, function(res)
    if res.code ~= 0 then
      pcall(uv.fs_unlink, raw_tmp)
      finish("failed to download avatar for @" .. safe, nil)
      return
    end

    vim.schedule(function()
      if not file_ready(raw_tmp) then
        pcall(uv.fs_unlink, raw_tmp)
        finish("empty avatar download for @" .. safe, nil)
        return
      end

      if vim.fn.executable("magick") == 1 then
        local magick_cmd = {
          "magick",
          raw_tmp,
          "-resize", "26x26^",
          "-gravity", "center",
          "-extent", "26x26",
          "(",
          "-size", "26x26",
          "xc:none",
          "-fill", "white",
          "-draw", "circle 13,13 13,0",
          ")",
          "-alpha", "set",
          "-compose", "DstIn",
          "-composite",
          "-compose", "Over",
          "-background", "none",
          "-gravity", "center",
          "-extent", "38x30",
          "-depth", "8",
          "PNG32:" .. out_tmp,
        }
        vim.system(magick_cmd, { text = false }, function(mres)
          vim.schedule(function()
            if mres.code == 0 and file_ready(out_tmp) then
              pcall(uv.fs_unlink, raw_tmp)
              pcall(uv.fs_rename, out_tmp, path)
              if file_ready(path) then
                finish(nil, path)
              else
                finish("failed to save circular avatar for @" .. safe, nil)
              end
            else
              -- Fallback cleanly to raw PNG if magick fails
              pcall(uv.fs_unlink, out_tmp)
              pcall(uv.fs_rename, raw_tmp, path)
              if file_ready(path) then
                finish(nil, path)
              else
                finish("failed to save avatar for @" .. safe, nil)
              end
            end
          end)
        end)
      else
        pcall(uv.fs_rename, raw_tmp, path)
        if file_ready(path) then
          finish(nil, path)
        else
          finish("failed to save avatar for @" .. safe, nil)
        end
      end
    end)
  end)
end

return M
