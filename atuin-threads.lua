-- Native Rex picker for Atuin's captured coding-agent threads.
-- Atuin lists the threads and prints the resume command. Rex asks which
-- harness, then which thread, and opens that command in a tab.

local M = {}

local TERMINAL = "com.superlogical.terminal.shell"
local PICK_LIMIT = 2000

local harnessLabel = {
  ["claude-code"] = "claude",
  codex = "codex",
  grok = "grok",
  copilot = "copilot",
  opencode = "opencode",
  pi = "pi",
  omp = "omp",
  hermes = "hermes",
  kiro = "kiro",
  vibe = "vibe",
  antigravity = "agy",
  amp = "amp",
}

-- Harnesses `atuin resume --in` can continue a thread in, in atuin's order.
-- `command` is the program atuin runs, and the one we look for on PATH.
local continuable = {
  { id = "claude-code", name = "Claude Code", command = "claude" },
  { id = "codex", name = "Codex", command = "codex" },
  { id = "copilot", name = "Copilot", command = "copilot" },
  { id = "grok", name = "Grok", command = "grok" },
  { id = "hermes", name = "Hermes", command = "hermes" },
  { id = "kiro", name = "Kiro", command = "kiro" },
  { id = "opencode", name = "opencode", command = "opencode" },
  { id = "pi", name = "pi", command = "pi" },
  { id = "omp", name = "omp", command = "omp" },
  { id = "vibe", name = "Vibe", command = "vibe" },
  { id = "antigravity", name = "Antigravity", command = "agy" },
}

local continuableName = {}
for _, harness in ipairs(continuable) do
  continuableName[harness.id] = harness.name
end

local function oneLine(value)
  if type(value) ~= "string" then return "" end
  return (value:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function truncate(value, maxBytes)
  if #value <= maxBytes then return value end
  local cut = maxBytes
  while cut > 0 do
    local byte = value:byte(cut)
    if byte < 128 or byte >= 192 then break end
    cut = cut - 1
  end
  if cut > 0 and value:byte(cut) >= 192 then
    cut = cut - 1
  end
  if cut < 1 then return "" end
  return value:sub(1, cut)
end

function M.shellSplit(line)
  if type(line) ~= "string" then
    return nil, "command was not text"
  end

  local words = {}
  local i = 1
  local n = #line

  local function charAt(index)
    return line:sub(index, index)
  end

  while i <= n do
    while i <= n and charAt(i):match("%s") do
      i = i + 1
    end
    if i > n then break end

    local buf = {}
    while i <= n do
      local c = charAt(i)
      if c:match("%s") then
        break
      elseif c == "'" then
        i = i + 1
        while i <= n and charAt(i) ~= "'" do
          buf[#buf + 1] = charAt(i)
          i = i + 1
        end
        if i > n then return nil, "unclosed single quote" end
        i = i + 1
      elseif c == '"' then
        i = i + 1
        while i <= n and charAt(i) ~= '"' do
          if charAt(i) == "\\" then
            local nxt = charAt(i + 1)
            if nxt == "" then return nil, "trailing backslash" end
            if nxt == "$" or nxt == "`" or nxt == '"' or nxt == "\\" or nxt == "\n" then
              buf[#buf + 1] = nxt
              i = i + 2
            else
              buf[#buf + 1] = "\\"
              i = i + 1
            end
          else
            buf[#buf + 1] = charAt(i)
            i = i + 1
          end
        end
        if i > n then return nil, "unclosed double quote" end
        i = i + 1
      elseif c == "\\" then
        local nxt = charAt(i + 1)
        if nxt == "" then return nil, "trailing backslash" end
        buf[#buf + 1] = nxt
        i = i + 2
      else
        buf[#buf + 1] = c
        i = i + 1
      end
    end
    words[#words + 1] = table.concat(buf)
  end

  return words
end

-- Atuin prints `cd -- <dir> && <program> <args...>`.
function M.parseResumeCommand(line)
  local words, err = M.shellSplit(line)
  if words == nil then return nil, err end
  if words[1] ~= "cd" or words[2] ~= "--" or words[4] ~= "&&" then
    return nil, "unexpected resume command"
  end
  if words[3] == nil or words[3] == "" then
    return nil, "resume command has no directory"
  end

  local argv = {}
  for index = 5, #words do
    argv[#argv + 1] = words[index]
  end
  if #argv == 0 then
    return nil, "resume command has no program"
  end
  return { cwd = words[3], argv = argv }
end

function M.pathFromPwd(pwd)
  if type(pwd) ~= "string" or pwd == "" then return nil end
  if pwd:sub(1, 7) ~= "file://" then return pwd end

  local rest = pwd:sub(8)
  if rest:sub(1, 1) ~= "/" then
    rest = rest:match("^[^/]*(/.*)$") or rest
  end
  rest = rest:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end)
  if rest == "" then return nil end
  return rest
end

function M.shortenPath(path, home)
  if type(path) ~= "string" or path == "" then return "" end
  if type(home) == "string" and home ~= "" then
    if path == home then return "~" end
    local prefix = home
    if prefix:sub(-1) ~= "/" then prefix = prefix .. "/" end
    if path:sub(1, #prefix) == prefix then
      return "~/" .. path:sub(#prefix + 1)
    end
  end
  return path
end

function M.parseRfc3339(value)
  if type(value) ~= "string" then return nil end
  local year, month, day, hour, min, sec = value:match(
    "^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)"
  )
  if year == nil then return nil end

  local sign, zoneHour, zoneMin = value:match("([%+%-])(%d%d):(%d%d)%s*$")
  local offset = 0
  if sign ~= nil then
    offset = (tonumber(zoneHour) * 60 + tonumber(zoneMin)) * 60
    if sign == "-" then offset = -offset end
  end

  local assumed = os.time({
    year = tonumber(year),
    month = tonumber(month),
    day = tonumber(day),
    hour = tonumber(hour),
    min = tonumber(min),
    sec = tonumber(sec),
  })
  if assumed == nil then return nil end

  local utc = os.date("!*t", assumed)
  local asUtc = os.time({
    year = utc.year,
    month = utc.month,
    day = utc.day,
    hour = utc.hour,
    min = utc.min,
    sec = utc.sec,
  })
  -- os.time read the civil time as local. Shift it back to UTC, then
  -- remove the timestamp's own zone offset.
  local localOffset = assumed - asUtc
  return assumed + localOffset - offset
end

function M.relativeAge(epoch, now)
  local delta = now - epoch
  if delta < 60 then return "now" end
  if delta < 3600 then return math.floor(delta / 60) .. "m" end
  if delta < 86400 then return math.floor(delta / 3600) .. "h" end
  if delta < 14 * 86400 then return math.floor(delta / 86400) .. "d" end
  return os.date("%b %d", epoch)
end

function M.normalizeThread(raw)
  if type(raw) ~= "table" then return nil end

  local source = raw
  local matchPreview = nil
  if type(raw.session) == "table" then
    source = raw.session
    if type(raw.preview) == "table" and type(raw.preview.text) == "string" then
      matchPreview = raw.preview.text
    end
  end
  if type(source.atuin_id) ~= "string" or source.atuin_id == "" then
    return nil
  end

  return {
    atuinId = source.atuin_id,
    title = type(source.title) == "string" and source.title or "",
    preview = type(source.preview) == "string" and source.preview or "",
    matchPreview = matchPreview,
    cwd = type(source.cwd) == "string" and source.cwd or "",
    gitBranch = type(source.git_branch) == "string" and source.git_branch or "",
    harness = type(source.harness) == "string" and source.harness or "",
    atuinHost = type(source.host) == "string" and source.host or "",
    updatedAt = type(source.updated_at) == "string" and source.updated_at or "",
  }
end

function M.isJsonArray(value)
  if type(value) ~= "table" then return false end
  for key in pairs(value) do
    if type(key) ~= "number" then return false end
  end
  return true
end

function M.threadsFromJson(value)
  if not M.isJsonArray(value) then
    return nil, "thread list was not a JSON array"
  end

  local seen = {}
  local threads = {}
  for _, raw in ipairs(value) do
    local thread = M.normalizeThread(raw)
    if thread ~= nil and seen[thread.atuinId] == nil then
      seen[thread.atuinId] = true
      threads[#threads + 1] = thread
    end
  end
  return threads
end

-- Names a person might type for this harness. The short label is what the row
-- shows ("agy"); the id is included when the short label is not part of it, so
-- "antigravity" still matches. "claude" is already inside "claude-code", so the
-- id is left out and a search for "code" does not hit every Claude thread.
function M.harnessAliases(harness)
  local id = type(harness) == "string" and harness or ""
  local short = harnessLabel[id] or id
  local aliases = {}
  local function add(token)
    if token == "" then return end
    for _, have in ipairs(aliases) do
      if have:lower() == token:lower() then return end
    end
    aliases[#aliases + 1] = token
  end
  add(short)
  if id:lower():find(short:lower(), 1, true) == nil then
    add(id)
  end
  return aliases
end

-- Exact names only. A prefix such as "code" is the start of "codex" and also
-- an ordinary word, so it stays a text query.
function M.matchHarness(token)
  if type(token) ~= "string" then return nil end
  local needle = oneLine(token):lower()
  if needle == "" then return nil end

  local records = {}
  local function add(id, alias)
    if id == "" or alias == "" then return end
    local rec = records[id]
    if rec == nil then
      rec = { id = id, aliases = {} }
      records[id] = rec
      records[#records + 1] = rec
    end
    for _, have in ipairs(rec.aliases) do
      if have:lower() == alias:lower() then return end
    end
    rec.aliases[#rec.aliases + 1] = alias
  end
  for _, harness in ipairs(continuable) do
    add(harness.id, harness.id)
    add(harness.id, harness.name)
    add(harness.id, harnessLabel[harness.id] or "")
  end
  for id, short in pairs(harnessLabel) do
    add(id, id)
    add(id, short)
  end

  for _, rec in ipairs(records) do
    for _, alias in ipairs(rec.aliases) do
      if alias:lower() == needle then return rec.id end
    end
  end
  return nil
end

-- A harness name is a harness filter, even when thread text also contains
-- that word. Anything left over, or a query that names no harness, is text.
function M.classifyQuery(query)
  local trimmed = oneLine(query or "")
  if trimmed == "" then return { kind = "recent", text = "" } end

  local words = {}
  for word in trimmed:gmatch("%S+") do
    words[#words + 1] = word
  end
  local longest = math.min(3, #words)
  for length = longest, 1, -1 do
    local phrase = table.concat(words, " ", 1, length)
    local id = M.matchHarness(phrase)
    if id ~= nil then
      local rest = table.concat(words, " ", length + 1, #words)
      return { kind = "harness", harness = id, text = rest }
    end
  end
  return { kind = "text", text = trimmed }
end

function M.threadMatchesText(thread, text)
  local haystack = table.concat({
    thread.title or "",
    thread.preview or "",
    thread.matchPreview or "",
    thread.cwd or "",
    thread.gitBranch or "",
  }, "\n"):lower()
  for word in tostring(text):gmatch("%S+") do
    if haystack:find(word:lower(), 1, true) == nil then return false end
  end
  return true
end

-- Harnesses that actually appear, newest first, with All at the top.
-- The age of the newest conversation sits beside the name, in the same
-- type as the name. The palette cannot italicize part of a title. The count
-- stays at the far end.
function M.usedHarnessItems(threads, now)
  now = now or os.time()
  local counts = {}
  local newest = {}
  local order = {}
  local total = 0
  local newestAll = nil
  for _, thread in ipairs(threads) do
    total = total + 1
    local epoch = M.parseRfc3339(thread.updatedAt)
    if epoch ~= nil and (newestAll == nil or epoch > newestAll) then
      newestAll = epoch
    end
    local id = thread.harness or ""
    if id ~= "" then
      if counts[id] == nil then
        counts[id] = 0
        order[#order + 1] = id
      end
      counts[id] = counts[id] + 1
      if epoch ~= nil and (newest[id] == nil or epoch > newest[id]) then
        newest[id] = epoch
      end
    end
  end

  local function titleWithAge(name, epoch)
    if epoch == nil then return name end
    return name .. "  " .. M.relativeAge(epoch, now)
  end

  local items = {
    {
      id = "@all",
      title = titleWithAge("All", newestAll),
      detail = tostring(total),
    },
  }
  for _, id in ipairs(order) do
    local name = M.harnessName(id)
    if name == id then
      local short = harnessLabel[id]
      if type(short) == "string" and short ~= "" then name = short end
    end
    items[#items + 1] = {
      id = id,
      title = titleWithAge(name, newest[id]),
      detail = tostring(counts[id]),
    }
  end
  return items
end

function M.filterThreads(threads, spec)
  if spec == nil or spec.kind == "recent" then return threads end
  local out = {}
  for _, thread in ipairs(threads) do
    local harnessOk = spec.harness == nil or spec.harness == "" or thread.harness == spec.harness
    local text = spec.text
    local textOk = text == nil or text == "" or M.threadMatchesText(thread, text)
    if harnessOk and textOk then
      out[#out + 1] = thread
    end
  end
  return out
end

function M.rowSubtitle(thread, home)
  local place = M.shortenPath(thread.cwd, home)
  local branch = oneLine(thread.gitBranch)
  if branch ~= "" then
    place = place ~= "" and (place .. "  " .. branch) or branch
  end

  -- A search hit carries the matching words. A plain row does not: its title
  -- is the text, and pasting the preview under every path made the row say
  -- three things at once.
  local snippet = truncate(oneLine(thread.matchPreview or ""), 160)

  local parts = {}
  local aliases = table.concat(M.harnessAliases(thread.harness), " ")
  if aliases ~= "" then parts[#parts + 1] = aliases end
  if type(thread.rexHost) == "string" and thread.rexHost ~= "" then
    parts[#parts + 1] = thread.rexHost
  end
  if place ~= "" then parts[#parts + 1] = place end
  if snippet ~= "" then parts[#parts + 1] = snippet end
  return table.concat(parts, "  ·  ")
end

function M.threadPickerItems(threads, filter, now, home, withHarnessItem)
  now = now or os.time()
  local view = threads
  if filter ~= nil and filter ~= "" then
    view = M.filterThreads(threads, { kind = "harness", harness = filter, text = "" })
  end
  local items = {}
  for _, thread in ipairs(view or {}) do
    items[#items + 1] = M.threadItem(thread, now, home)
  end
  if withHarnessItem and #(threads or {}) > 0 then
    items[#items + 1] = {
      id = "@harness",
      title = filter and ("Harness: " .. M.harnessName(filter) .. "…") or "Filter by harness…",
      subtitle = "narrow the list, then pick a thread",
    }
  end
  return items
end

function M.threadItem(thread, now, home)
  local title = oneLine(thread.title)
  if title == "" then title = oneLine(thread.preview) end
  if title == "" then title = M.shortenPath(thread.cwd, home) end
  if title == "" then
    title = thread.harness ~= "" and thread.harness or "Thread"
  end
  title = truncate(title, 120)

  local subtitle = M.rowSubtitle(thread, home)

  local detail = nil
  local epoch = M.parseRfc3339(thread.updatedAt)
  if epoch ~= nil then
    detail = M.relativeAge(epoch, now)
  end

  return {
    id = thread.atuinId,
    title = title,
    subtitle = subtitle,
    detail = detail,
  }
end

function M.harnessName(id)
  if type(id) ~= "string" or id == "" then return "" end
  return continuableName[id] or id
end

-- A directory can be opened for reading on macOS, so a PATH entry that is a
-- directory must not count as an installed command.
function M.isCommandFile(path)
  local handle = io.open(path, "rb")
  if handle == nil then return false end
  local byte = handle:read(1)
  local size = handle:seek("end")
  handle:close()
  if byte ~= nil then return true end
  return size == 0
end

function M.commandsOnPath(pathEnv, names)
  local found = {}
  if type(pathEnv) ~= "string" or pathEnv == "" then return found end
  local dirs = {}
  for dir in pathEnv:gmatch("[^:]+") do
    dirs[#dirs + 1] = dir
  end
  for _, name in ipairs(names) do
    for _, dir in ipairs(dirs) do
      if M.isCommandFile(dir .. "/" .. name) then
        found[name] = true
        break
      end
    end
  end
  return found
end

-- Atuin's resume chooser: the thread's own harness first ("Resume in …"),
-- then every other continuable harness whose program is installed
-- ("Continue in …"). Choosing the first resumes this copy. Choosing another
-- passes `atuin resume --in`.
function M.harnessItems(ownHarness, installedCommands, continueOnly)
  local own = type(ownHarness) == "string" and ownHarness or ""
  local name = M.harnessName(own)
  local items = {}
  if not continueOnly then
    items[1] = {
      id = "@here",
      title = name ~= "" and ("Resume in " .. name) or "Resume here",
    }
  end
  local installed = installedCommands or {}
  for _, harness in ipairs(continuable) do
    if harness.id ~= own and installed[harness.command] then
      items[#items + 1] = {
        id = harness.id,
        title = "Continue in " .. harness.name,
      }
    end
  end
  return items
end

-- Atuin sync already stores every machine's threads here. Mark the ones
-- that were not recorded on this machine. Atuin keeps a host id, not a name.
function M.markOtherHosts(threads, localHost)
  if type(localHost) ~= "string" or localHost == "" then return threads end
  for _, thread in ipairs(threads or {}) do
    local host = thread.atuinHost or ""
    if host ~= "" and host ~= localHost then
      thread.rexHost = host:sub(1, 8)
    else
      thread.rexHost = nil
    end
  end
  return threads
end

function M.clampLimit(value, fallback)
  local limit = value
  if type(limit) ~= "number" then limit = fallback or 200 end
  limit = math.floor(limit)
  if limit < 1 then limit = 1 end
  if limit > PICK_LIMIT then limit = PICK_LIMIT end
  return limit
end

local resolvedAtuin = nil
local resolvedPath = nil

-- The Rex server is a GUI process, so its PATH has neither atuin nor the
-- agent CLIs. Both come from the interactive login shell (.zshrc / mise).
local function shellEnvironment()
  if resolvedAtuin ~= nil then
    return resolvedAtuin, resolvedPath
  end

  local probe, err = rex.exec({
    "/bin/zsh", "-lic",
    'print -r -- "ATUIN $(command -v atuin)"; print -r -- "PATH $PATH"',
  }, { timeout = 15 })
  if probe == nil then
    return nil, nil, err
  end

  local atuinPath = nil
  local path = nil
  for line in probe.stdout:gmatch("[^\n]+") do
    local kind, rest = line:match("^(%u+) (.*)$")
    if kind == "ATUIN" and rest ~= "" then atuinPath = rest end
    if kind == "PATH" and rest ~= "" then path = rest end
  end

  local override = os.getenv("ATUIN_BIN")
  if type(override) == "string" and override ~= "" then
    atuinPath = override
  end
  if atuinPath == nil and not probe.ok then
    local message = probe.stderr
    if message == nil or message == "" then
      message = "could not read the shell PATH"
    end
    return nil, nil, message
  end

  resolvedAtuin = atuinPath or "atuin"
  resolvedPath = path
  return resolvedAtuin, resolvedPath
end

local function atuinBinary()
  local bin, _, err = shellEnvironment()
  if bin == nil then return nil, err end
  return bin
end

local function runAtuin(argv)
  local _, path = shellEnvironment()
  local opts = { timeout = 20 }
  if type(path) == "string" and path ~= "" then
    opts.env = { PATH = path }
  end
  local result, err = rex.exec(argv, opts)
  if result == nil then return nil, err end
  if not result.ok then
    local message = result.stderr
    if message == nil or message == "" then message = result.stdout end
    if message == nil or message == "" then
      message = "atuin exited " .. tostring(result.code)
    end
    return nil, (message:gsub("%s+$", ""))
  end
  return result.stdout
end

local function decodeThreads(stdout)
  local decoded, err = rex.json.decode(stdout)
  if decoded == nil then return nil, err end
  return M.threadsFromJson(decoded)
end

local function currentPwd(ctx)
  if ctx == nil or ctx.block_id == nil then return nil end
  local result = rex.block.call("com.superlogical.terminal", "pwd", {
    block_id = ctx.block_id,
  })
  if result == nil then return nil end
  return M.pathFromPwd(result.pwd)
end

local function gitRoot(dir)
  local result = rex.exec(
    { "git", "-C", dir, "rev-parse", "--show-toplevel" },
    { timeout = 5 }
  )
  if result == nil or not result.ok then return nil end
  local path = result.stdout:gsub("%s+$", "")
  if path == "" then return nil end
  return path
end

local function workspaceDir(ctx, args)
  if type(args.workspace) == "string" and args.workspace ~= "" then
    return args.workspace
  end
  local pwd = currentPwd(ctx)
  if pwd == nil then
    return nil, "the focused pane has no working directory"
  end
  return gitRoot(pwd) or pwd
end

local function localAtuinHost(bin)
  local stdout = runAtuin({ bin, "info" })
  if stdout == nil then return nil end
  return stdout:match("host id:%s*(%S+)")
end

local function listThreads(bin, scope, limit, workspace)
  local argv = {
    bin, "threads", "list",
    "--style", "json",
    "--exclude-subagents",
    "--limit", tostring(limit),
  }
  if scope == "host" then
    argv[#argv + 1] = "--this-host"
  elseif scope == "workspace" then
    argv[#argv + 1] = "--workspace"
    argv[#argv + 1] = workspace
  elseif scope ~= "global" then
    return nil, "scope must be host, global, or workspace"
  end

  local stdout, err = runAtuin(argv)
  if stdout == nil then return nil, err end
  return decodeThreads(stdout)
end

local function searchThreads(bin, query, limit, harness)
  local argv = {
    bin, "threads", "search",
    "--style", "json",
    "--limit", tostring(limit),
  }
  if type(harness) == "string" and harness ~= "" then
    argv[#argv + 1] = "--harness"
    argv[#argv + 1] = harness
  end
  argv[#argv + 1] = "--"
  local base = #argv
  for word in query:gmatch("%S+") do
    argv[#argv + 1] = word
  end
  if #argv == base then
    return nil, "search query was empty"
  end

  local stdout, err = runAtuin(argv)
  if stdout == nil then return nil, err end
  return decodeThreads(stdout)
end

local function resumeCommand(bin, id, fork, harness, asIs)
  local argv = { bin, "resume", "--print" }
  if fork then argv[#argv + 1] = "--fork" end
  if asIs then argv[#argv + 1] = "--as-is" end
  if type(harness) == "string" and harness ~= "" then
    argv[#argv + 1] = "--in"
    argv[#argv + 1] = harness
  end
  argv[#argv + 1] = id

  local stdout, err = runAtuin(argv)
  if stdout == nil then return nil, err end
  return M.parseResumeCommand(stdout)
end

local function labelFor(thread, parsed)
  local title = nil
  if thread ~= nil then title = oneLine(thread.title) end
  if title == nil or title == "" then
    title = parsed.argv[1] or "Thread"
  end
  title = truncate(title, 120)
  if title == "" then title = "Thread" end
  return title
end

local function focusResume(ctx, created)
  local blockId = created.block_ids and created.block_ids[1]
  if blockId ~= nil then
    rex.session.focus_block{ block_id = blockId }
  elseif created.window_id ~= nil then
    rex.session.focus_window{ window_id = created.window_id }
  end
  if ctx == nil or ctx.client_id == nil or ctx.session_id == nil or created.window_id == nil then
    return
  end
  -- The server focus is not always the tab the app is showing. Ask the app
  -- to select this session and window. A missing client must not fail the open.
  pcall(rex.client.queue, "session.select", {
    session_id = ctx.session_id,
    window_id = created.window_id,
  })
end

local function openResume(ctx, parsed, label, place)
  local layout = rex.layout.block{
    flavor = TERMINAL,
    label = label,
    options = {
      command = parsed.argv,
      cwd = parsed.cwd,
      interactive = true,
    },
  }

  if place == "split" and ctx ~= nil and ctx.block_id ~= nil then
    local created, err = rex.session.new_split{
      anchor_id = ctx.block_id,
      direction = "horizontal",
      side = "after",
      ratio = 0.5,
      focus = true,
      layout = layout,
    }
    if created == nil then return nil, err end
    focusResume(ctx, created)
    return {
      block_id = created.block_ids and created.block_ids[1] or nil,
      cwd = parsed.cwd,
      command = parsed.argv,
    }
  end

  local created, err = rex.session.new_window{
    window_label = label,
    focus = true,
    layout = layout,
  }
  if created == nil then return nil, err end
  focusResume(ctx, created)
  return {
    window_id = created.window_id,
    block_id = created.block_ids and created.block_ids[1] or nil,
    cwd = parsed.cwd,
    command = parsed.argv,
  }
end

local function fail(why, detail)
  if why == nil or why == "cancelled" then return nil end
  if detail ~= nil and detail ~= "" then
    error(why .. ": " .. detail, 0)
  end
  error(why, 0)
end

function M.resume(ctx, args, defaults, forced)
  args = args or {}
  defaults = defaults or {}
  forced = forced or {}

  local bin, binErr = atuinBinary()
  if bin == nil then error(binErr or "atuin was not found", 0) end

  local limit = M.clampLimit(args.limit, defaults.limit or 200)
  local place = args.place or defaults.place or "window"
  if place ~= "window" and place ~= "split" then
    error("place must be window or split", 0)
  end

  local fork = args.fork
  if fork == nil then fork = forced.fork or false end
  local harness = args.harness
  local asIs = args.as_is or false

  local id = args.id
  local thread = nil
  if type(id) ~= "string" or id == "" then
    local threads, err
    local title = forced.title or "Resume thread"
    if forced.search then
      local query = args.query
      if type(query) ~= "string" or query:match("%S") == nil then
        local typed, why, detail = rex.ui.input{
          title = "Search threads",
          placeholder = "Words in the thread",
          confirm = "Search",
        }
        if typed == nil then return fail(why, detail) end
        query = typed
      end
      threads, err = searchThreads(bin, query, limit)
      title = "Search threads"
    else
      local query = args.query
      local preset = nil
      if type(query) == "string" and query ~= "" then
        preset = M.classifyQuery(query)
      elseif type(args.harness) == "string" and args.harness ~= "" then
        preset = { kind = "harness", harness = args.harness, text = "" }
      end

      if preset ~= nil and preset.kind == "text" then
        threads, err = searchThreads(bin, preset.text, limit)
        title = "Matching threads"
      elseif preset ~= nil and preset.kind == "harness" and preset.text ~= "" then
        threads, err = searchThreads(bin, preset.text, limit, preset.harness)
        title = M.harnessName(preset.harness)
      else
        local scope = args.scope or defaults.scope or "global"
        local workspace = nil
        if scope == "workspace" then
          workspace, err = workspaceDir(ctx, args)
          if workspace == nil then error(err, 0) end
        end
        threads, err = listThreads(bin, scope, limit, workspace)
        if threads ~= nil and preset ~= nil and preset.kind == "harness" then
          threads = M.filterThreads(threads, preset)
          title = M.harnessName(preset.harness)
        end
      end
    end
    if threads == nil then error(err, 0) end
    M.markOtherHosts(threads, localAtuinHost(bin))

    -- One list, newest first. A harness view sits at the end for the times the
    -- list is long; the everyday path never pays for it.
    if #threads == 0 then
      rex.ui.input{ title = title, value = "No captured threads", confirm = "Close" }
      return nil
    end
    local now = os.time()
    local home = os.getenv("HOME")
    local filter = nil
    local picked, why, detail
    while true do
      picked, why, detail = rex.ui.pick{
        title = filter and (M.harnessName(filter) .. " threads") or title,
        placeholder = "Filter titles",
        items = M.threadPickerItems(threads, filter, now, home, preset == nil),
      }
      if picked == nil then return fail(why, detail) end
      if picked ~= "@harness" then break end
      local choice, cwhy, cdetail = rex.ui.pick{
        title = "Filter by harness",
        placeholder = "Filter harnesses",
        items = M.usedHarnessItems(threads, now),
      }
      if choice == nil then return fail(cwhy, cdetail) end
      filter = (choice == "@all") and nil or choice
    end
    id = picked
    for _, candidate in ipairs(threads) do
      if candidate.atuinId == id then
        thread = candidate
        break
      end
    end
  end

  -- The key resumes in the thread's own agent. Continue thread in… is the
  -- only path that asks which other agent should take it.
  if forced.continue and (harness == nil or harness == "") then
    local _, path = shellEnvironment()
    local commands = {}
    for _, entry in ipairs(continuable) do
      commands[#commands + 1] = entry.command
    end
    local installed = M.commandsOnPath(path, commands)
    local own = thread ~= nil and thread.harness or ""
    local items = M.harnessItems(own, installed, true)
    if #items == 0 then
      rex.ui.input{
        title = "Continue thread in",
        value = "No other agent is installed",
        confirm = "Close",
      }
      return
    end
    local choice, why, detail = rex.ui.pick{
      title = "Continue in",
      placeholder = "Filter harnesses",
      items = items,
    }
    if choice == nil then return fail(why, detail) end
    harness = choice
  end

  local parsed, err = resumeCommand(bin, id, fork, harness, asIs)
  if parsed == nil then error(err, 0) end

  if args.print_only then
    return { cwd = parsed.cwd, command = parsed.argv }
  end

  local opened, openErr = openResume(ctx, parsed, labelFor(thread, parsed), place)
  if opened == nil then error(openErr, 0) end
  return opened
end

function M.setup(opts)
  opts = opts or {}
  local defaults = {
    scope = opts.scope or "global",
    limit = opts.limit or 200,
    place = opts.place or "window",
    key = opts.key,
  }
  if defaults.key == nil then defaults.key = "alt+cmd+t" end

  local actionArgs = {
    id = "string?",
    query = "string?",
    scope = "string?",
    workspace = "string?",
    place = "string?",
    fork = "boolean?",
    harness = "string?",
    as_is = "boolean?",
    print_only = "boolean?",
    limit = "integer?",
  }

  rex.action{
    name = "resume_thread",
    title = "Resume thread…",
    description = "Pick a captured thread and open it in its own agent.",
    category = "Threads",
    keywords = "atuin resume claude codex grok",
    args = actionArgs,
    run = function(ctx, args)
      return M.resume(ctx, args, defaults, { title = "Resume thread" })
    end,
  }

  rex.action{
    name = "fork_thread",
    title = "Fork thread…",
    description = "Pick a captured thread, fork it, and resume the fork in a new tab.",
    category = "Threads",
    keywords = "atuin fork resume",
    args = actionArgs,
    run = function(ctx, args)
      return M.resume(ctx, args, defaults, {
        title = "Fork thread",
        fork = true,
      })
    end,
  }

  rex.action{
    name = "continue_thread",
    title = "Continue thread in…",
    description = "Pick a captured thread, then continue it in another agent installed here.",
    category = "Threads",
    keywords = "atuin resume in harness claude codex grok",
    args = actionArgs,
    run = function(ctx, args)
      return M.resume(ctx, args, defaults, {
        title = "Continue thread",
        continue = true,
      })
    end,
  }

  rex.action{
    name = "search_threads",
    title = "Search threads…",
    description = "Search captured thread text, then open the one you pick in its own agent.",
    category = "Threads",
    keywords = "atuin search resume",
    args = actionArgs,
    run = function(ctx, args)
      return M.resume(ctx, args, defaults, {
        title = "Search threads",
        search = true,
      })
    end,
  }

  if defaults.key ~= false then
    rex.bind(defaults.key, "resume_thread")
  end

  -- Find atuin and PATH while the config loads, so the first keypress only
  -- lists threads. A failure here is retried on the next resume.
  shellEnvironment()
end

return M
