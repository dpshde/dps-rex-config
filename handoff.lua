-- Instant pane-to-agent handoff for Rex.
--
-- Captures the tail of the focused terminal pane's live scrollback via
-- `com.superlogical.terminal.format` + `blob_read` and bracketed-pastes it
-- straight into another running agent pane — or a freshly spawned agent split —
-- without auto-submitting, so you can type your prompt directly in the agent.
-- Shows only agents you've used by default, with a "List all agents…" view
-- that auto-installs any missing agent on first pick.

local M = {}

local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"
local PASTE_START = "\27[200~"
local PASTE_END = "\27[201~"

M.KNOWN_AGENTS = {
  agy = "Antigravity",
  claude = "Claude Code",
  codex = "Codex",
  gemini = "Gemini CLI",
  opencode = "OpenCode",
  pi = "Pi",
  ["cursor-agent"] = "Cursor Agent",
  aider = "Aider",
  amp = "Amp",
  goose = "Goose",
  droid = "Droid",
  copilot = "Copilot",
  grok = "Grok",
  kiro = "Kiro",
  cline = "Cline",
  qwen = "Qwen Code",
  kimi = "Kimi",
  crush = "Crush",
  agent = "Agent",
}

M.DEFAULT_SPAWN = {
  {
    id = "spawn:agy",
    label = "Antigravity (agy)",
    cmd = "agy",
    state_dirs = { ".gemini/antigravity-cli" },
    install = "curl -fsSL https://antigravity.google/install.sh | sh",
  },
  {
    id = "spawn:claude",
    label = "Claude Code (claude)",
    cmd = "claude",
    state_dirs = { ".claude" },
    install = "curl -fsSL https://claude.ai/install.sh | bash",
  },
  {
    id = "spawn:codex",
    label = "Codex (codex)",
    cmd = "codex",
    state_dirs = { ".codex" },
    install = "npm install -g @openai/codex",
  },
  {
    id = "spawn:gemini",
    label = "Gemini CLI (gemini)",
    cmd = "gemini",
    state_dirs = { ".gemini/settings.json", ".gemini/oauth_creds.json" },
    install = "npm install -g @google/gemini-cli",
  },
  {
    id = "spawn:opencode",
    label = "OpenCode (opencode)",
    cmd = "opencode",
    state_dirs = { ".config/opencode", ".local/share/opencode" },
    install = "curl -fsSL https://opencode.ai/install | bash",
  },
  {
    id = "spawn:pi",
    label = "Pi (pi)",
    cmd = "pi",
    state_dirs = { ".pi" },
    install = "npm install -g @mariozechner/pi-coding-agent",
  },
  {
    id = "spawn:cursor-agent",
    label = "Cursor Agent",
    cmd = "cursor-agent",
    state_dirs = { ".cursor" },
    install = "curl https://cursor.com/install -fsS | bash",
  },
  {
    id = "spawn:aider",
    label = "Aider (aider)",
    cmd = "aider",
    state_dirs = { ".aider.conf.yml", ".aider", ".aider-desk" },
    install = "uv tool install aider-chat || pip install aider-chat",
  },
  {
    id = "spawn:amp",
    label = "Amp (amp)",
    cmd = "amp",
    state_dirs = { ".config/amp", ".local/share/amp" },
    install = "curl -fsSL https://ampcode.com/install.sh | bash",
  },
  {
    id = "spawn:goose",
    label = "Goose (goose)",
    cmd = "goose",
    state_dirs = { ".config/goose" },
    install = "brew install block-goose-cli",
  },
  {
    id = "spawn:droid",
    label = "Droid (droid)",
    cmd = "droid",
    state_dirs = { ".factory" },
    install = "curl -fsSL https://app.factory.ai/cli | sh",
  },
  {
    id = "spawn:copilot",
    label = "Copilot (copilot)",
    cmd = "copilot",
    state_dirs = { ".copilot" },
    install = "npm install -g @github/copilot",
  },
  {
    id = "spawn:grok",
    label = "Grok (grok)",
    cmd = "grok",
    state_dirs = { ".grok" },
    install = "npm install -g @vibe-kit/grok-cli",
  },
}

local cfg = {
  key = "alt+cmd+a",
  max_bytes = 16384,
  max_lines = 200,
  auto_submit = false,
  spawn_wait_seconds = 6.0,
  spawn_install_wait_seconds = 120.0,
  spawn_settle_seconds = 0.4,
  split_direction = "horizontal",
  split_side = "after",
  split_ratio = 0.5,
  spawn = M.DEFAULT_SPAWN,
}

local cached_probe = nil

local function trim(s)
  if type(s) ~= "string" then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function baseName(name)
  if type(name) ~= "string" then return "" end
  return (name:gsub("^%-", ""):match("([^/]+)$") or name):lower()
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
  return rest ~= "" and rest or nil
end

function M.shortenPath(path, home)
  if type(path) ~= "string" or path == "" then return "" end
  if type(home) == "string" and home ~= "" then
    if path == home then return "~" end
    local prefix = home:sub(-1) == "/" and home or (home .. "/")
    if path:sub(1, #prefix) == prefix then
      return "~/" .. path:sub(#prefix + 1)
    end
  end
  return path
end

function M.shellQuote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

function M.spawnShellCommand(argv)
  local parts = { "exec" }
  for _, arg in ipairs(argv) do
    parts[#parts + 1] = M.shellQuote(arg)
  end
  return table.concat(parts, " ")
end

function M.installAndExecCommand(sp)
  local argv = sp.argv and sp.argv() or { sp.cmd }
  local exec_line = M.spawnShellCommand(argv)
  if not sp.install or sp.install == "" or not sp.cmd or sp.cmd == "" then
    return exec_line
  end
  local qcmd = M.shellQuote(sp.cmd)
  local qlabel = M.shellQuote("Installing " .. (sp.label or sp.cmd) .. "...\n")
  return table.concat({
    "if ! command -v " .. qcmd .. " >/dev/null 2>&1; then",
    "  printf '%s' " .. qlabel,
    "  " .. sp.install .. " || exit 1",
    '  export PATH="$HOME/.local/share/mise/shims:$HOME/.local/bin:$HOME/.opencode/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"',
    "fi",
    exec_line,
  }, "\n")
end

function M.sanitizePaste(text)
  if type(text) ~= "string" then return "" end
  return (text:gsub("\27%[20[01]~", ""))
end

function M.bracketedPaste(text)
  return PASTE_START .. M.sanitizePaste(text) .. PASTE_END
end

function M.trimScrollback(text, max_lines)
  if type(text) ~= "string" or text == "" then return "" end
  local normalized = text:gsub("\r\n", "\n"):gsub("\r", "\n")
  local lines = {}
  for line in (normalized .. "\n"):gmatch("(.-)\n") do
    lines[#lines + 1] = line
  end
  while #lines > 0 and lines[#lines]:match("^%s*$") do
    lines[#lines] = nil
  end
  local first = 1
  while first <= #lines and lines[first]:match("^%s*$") do
    first = first + 1
  end
  if first > #lines then return "" end
  local limit = max_lines or cfg.max_lines
  local start_idx = math.max(first, #lines - limit + 1)
  local kept = {}
  for i = start_idx, #lines do
    kept[#kept + 1] = lines[i]
  end
  return table.concat(kept, "\n")
end

function M.detectAgent(proc, pstat)
  if type(pstat) == "table" and type(pstat.records) == "table" then
    for _, rec in ipairs(pstat.records) do
      local app = rec.effective_app or rec.app
      if type(app) == "string" and app ~= "" then
        local owner = type(rec.owner) == "table" and rec.owner.name or app
        local friendly = M.KNOWN_AGENTS[baseName(owner)] or app
        return {
          is_agent = true,
          app = friendly,
          state = rec.state,
          cmd = owner,
        }
      end
    end
  end

  local fg = type(proc) == "table" and proc.foreground or nil
  local fg_name = type(fg) == "table" and fg.name or nil
  if fg_name and M.KNOWN_AGENTS[baseName(fg_name)] then
    return {
      is_agent = true,
      app = M.KNOWN_AGENTS[baseName(fg_name)],
      state = nil,
      cmd = fg_name,
    }
  end

  if type(proc) == "table" and type(proc.ancestors) == "table" then
    for _, anc in ipairs(proc.ancestors) do
      if type(anc) == "table" and anc.name and M.KNOWN_AGENTS[baseName(anc.name)] then
        return {
          is_agent = true,
          app = M.KNOWN_AGENTS[baseName(anc.name)],
          state = "running " .. (fg_name or "subcommand"),
          cmd = anc.name,
        }
      end
    end
  end

  return {
    is_agent = false,
    app = fg_name or "shell",
    state = nil,
    cmd = fg_name or "shell",
  }
end

function M.resolveCwd(proc, pwd)
  if type(proc) == "table" then
    if type(proc.foreground) == "table" and type(proc.foreground.cwd) == "string" and proc.foreground.cwd ~= "" then
      return proc.foreground.cwd
    end
    if type(proc.ancestors) == "table" then
      for _, anc in ipairs(proc.ancestors) do
        if type(anc) == "table" and type(anc.cwd) == "string" and anc.cwd ~= "" then
          return anc.cwd
        end
      end
    end
  end
  if type(pwd) == "table" then
    return M.pathFromPwd(pwd.pwd)
  end
  return nil
end

function M.parseProbeOutput(stdout)
  local installed, has_state = {}, {}
  if type(stdout) ~= "string" then return { installed = installed, has_state = has_state } end
  for line in (stdout .. "\n"):gmatch("(.-)\n") do
    local kind, cmd = line:match("^(%w+):(.+)$")
    if kind == "BIN" and cmd then
      installed[cmd] = true
    elseif kind == "STATE" and cmd then
      has_state[cmd] = true
    end
  end
  return { installed = installed, has_state = has_state }
end

function M.classifySpawnTargets(spawn_targets, probe, running_cmds, mru)
  local installed = (probe and probe.installed) or {}
  local has_state = (probe and probe.has_state) or {}
  running_cmds = running_cmds or {}
  mru = mru or {}

  local used, fallback_installed = {}, {}
  for _, sp in ipairs(spawn_targets or M.DEFAULT_SPAWN) do
    local cmd = sp.cmd
    local is_inst = installed[cmd] == true
    local is_used = running_cmds[cmd] == true or mru[cmd] == true or (is_inst and has_state[cmd] == true)
    if is_used then
      used[#used + 1] = sp
    elseif is_inst then
      fallback_installed[#fallback_installed + 1] = sp
    end
  end

  if #used == 0 then
    used = fallback_installed
  end
  return { used = used, all = spawn_targets or M.DEFAULT_SPAWN }
end

function M.buildPickerItems(panes, current_block_id, current_window_id, spawn_targets, home, opts)
  opts = opts or {}
  local probe = opts.probe or { installed = {}, has_state = {} }
  local mru = opts.mru or {}
  local same_agents, other_agents, other_panes = {}, {}, {}
  local running_cmds = {}

  for _, p in ipairs(panes or {}) do
    local info = M.detectAgent(p.proc, p.pstat)
    if info.is_agent and info.cmd then
      running_cmds[baseName(info.cmd)] = true
    end

    if p.block_id ~= current_block_id then
      local dir = M.shortenPath(M.resolveCwd(p.proc, p.pwd) or "", home)
      local same_win = current_window_id ~= nil and p.window_id == current_window_id

      local sub = {}
      if same_win then sub[#sub + 1] = "same window" end
      if info.state and info.state ~= "" then sub[#sub + 1] = info.state end
      if dir ~= "" then sub[#sub + 1] = dir end
      if type(p.title) == "string" and p.title ~= "" then sub[#sub + 1] = p.title end

      local item = {
        id = "block:" .. p.block_id,
        title = info.is_agent and ("● " .. info.app) or ("○ " .. (p.label ~= "" and p.label or info.app)),
        subtitle = table.concat(sub, " · "),
      }

      if info.is_agent then
        if same_win then
          same_agents[#same_agents + 1] = item
        else
          other_agents[#other_agents + 1] = item
        end
      else
        other_panes[#other_panes + 1] = item
      end
    end
  end

  local classified = M.classifySpawnTargets(spawn_targets, probe, running_cmds, mru)
  local items = {}
  for _, it in ipairs(same_agents) do items[#items + 1] = it end
  for _, it in ipairs(other_agents) do items[#items + 1] = it end

  for _, sp in ipairs(classified.used) do
    local is_inst = probe.installed and probe.installed[sp.cmd]
    items[#items + 1] = {
      id = sp.id,
      title = "+ New " .. sp.label,
      subtitle = (is_inst == false)
        and "not installed · will install & paste context"
        or "spawn split and paste context",
    }
  end

  if #classified.all > #classified.used then
    items[#items + 1] = {
      id = "action:list_all",
      title = "⋯ List all agents…",
      subtitle = "show all " .. tostring(#classified.all) .. " agents · auto-installs missing ones",
    }
  end

  for _, it in ipairs(other_panes) do items[#items + 1] = it end
  return items
end

function M.buildAllAgentsItems(spawn_targets, probe)
  local installed = (probe and probe.installed) or {}
  local items = {
    { id = "action:back", title = "← Back", subtitle = "return to handoff picker" },
  }
  for _, sp in ipairs(spawn_targets or M.DEFAULT_SPAWN) do
    local is_inst = installed[sp.cmd] == true
    items[#items + 1] = {
      id = sp.id,
      title = (is_inst and "+ New " or "↓ Install & open ") .. sp.label,
      subtitle = is_inst
        and "installed · spawn split and paste context"
        or ("not installed · runs " .. (sp.install or sp.cmd)),
    }
  end
  return items
end

function M.formatPayload(meta, text, instruction)
  local source_parts = {}
  if meta and meta.program and meta.program ~= "" then
    source_parts[#source_parts + 1] = meta.program
  end
  if meta and meta.cwd and meta.cwd ~= "" then
    source_parts[#source_parts + 1] = "in " .. meta.cwd
  end
  local source_line = #source_parts > 0
    and ("Source pane (" .. table.concat(source_parts, " ") .. "):")
    or "Source pane:"

  local header = trim(instruction)
  if header ~= "" then
    return table.concat({
      header,
      "",
      source_line,
      "```text",
      text,
      "```",
    }, "\n")
  end

  return table.concat({
    source_line,
    "```text",
    text,
    "```",
    "",
  }, "\n")
end

-- Runtime helpers ------------------------------------------------------------

local function mruPath()
  local home = os.getenv("HOME") or ""
  if home == "" then return nil end
  return home .. "/.local/state/rex-handoff-used"
end

local function readMru()
  local path = mruPath()
  if not path then return {} end
  local f = io.open(path, "r")
  if not f then return {} end
  local out = {}
  for line in f:lines() do
    local cmd = trim(line)
    if cmd ~= "" then out[cmd] = true end
  end
  f:close()
  return out
end

local function recordMru(cmd)
  if type(cmd) ~= "string" or cmd == "" then return end
  local path = mruPath()
  if not path then return end
  local existing = readMru()
  if existing[cmd] then return end
  existing[cmd] = true
  pcall(rex.exec, { "/bin/mkdir", "-p", path:match("^(.+)/[^/]+$") or "." }, { timeout = 3 })
  local f = io.open(path, "w")
  if not f then return end
  for k in pairs(existing) do
    f:write(k .. "\n")
  end
  f:close()
end

local function probeAgents(spawn_targets, force)
  if cached_probe and not force then return cached_probe end
  local lines = {
    'export PATH="$HOME/.local/share/mise/shims:$HOME/.local/bin:$HOME/.opencode/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"',
  }
  for _, sp in ipairs(spawn_targets or M.DEFAULT_SPAWN) do
    if sp.cmd and sp.cmd ~= "" then
      local qcmd = M.shellQuote(sp.cmd)
      lines[#lines + 1] = "command -v " .. qcmd .. " >/dev/null 2>&1 && printf 'BIN:%s\\n' " .. qcmd
      if type(sp.state_dirs) == "table" and #sp.state_dirs > 0 then
        local checks = {}
        for _, rel in ipairs(sp.state_dirs) do
          checks[#checks + 1] = '[ -e "$HOME/' .. rel .. '" ]'
        end
        lines[#lines + 1] = "(" .. table.concat(checks, " || ") .. ") && printf 'STATE:%s\\n' " .. qcmd
      end
    end
  end
  local res = rex.exec({ "/bin/zsh", "-lc", table.concat(lines, "\n") }, { timeout = 5 })
  cached_probe = M.parseProbeOutput(res and res.stdout or "")
  return cached_probe
end

local function captureTail(block_id, max_bytes, max_lines)
  local probe, err = rex.block.call(TERMINAL, "format", {
    block_id = block_id,
    trim = true,
    unwrap = true,
    max_bytes = 1,
  })
  if type(probe) ~= "table" then
    return nil, "couldn't read source pane: " .. tostring(err or "no response")
  end

  local total = probe.total or #(probe.content or "")
  if total == 0 then
    return nil, "source pane has no output to hand off"
  end

  local raw
  if probe.id ~= nil and total > #(probe.content or "") then
    local offset = math.max(0, total - max_bytes)
    local chunk, rerr = rex.block.call(TERMINAL, "blob_read", {
      block_id = block_id,
      id = probe.id,
      offset = offset,
      max_bytes = max_bytes,
    })
    if type(chunk) ~= "table" or type(chunk.data) ~= "string" then
      return nil, "couldn't read pane scrollback: " .. tostring(rerr or "empty")
    end
    raw = chunk.data
    if offset > 0 then
      raw = raw:gsub("^[^\n]*\n", "")
    end
  else
    raw = probe.content or ""
  end

  local trimmed = M.trimScrollback(raw, max_lines)
  if trimmed == "" then
    return nil, "source pane has only blank lines"
  end
  return trimmed, nil
end

local function inspectBlock(block)
  local id = block.block_id
  local proc = rex.block.call(TERMINAL, "process", { block_id = id })
  local pwd = rex.block.call(TERMINAL, "pwd", { block_id = id })
  local title_res = rex.block.call(TERMINAL, "title", { block_id = id })
  local pstat = rex.block.call(TERMINAL, "program_status", { block_id = id })
  return {
    block_id = id,
    label = block.label or "",
    window_id = block.window_id,
    proc = proc,
    pwd = pwd,
    title = type(title_res) == "table" and title_res.title or "",
    pstat = pstat,
  }
end

local function findSpawn(id)
  for _, sp in ipairs(cfg.spawn or M.DEFAULT_SPAWN) do
    if sp.id == id then return sp end
  end
  return nil
end

local function sleepSeconds(sec)
  if sec <= 0 then return end
  if type(rex.sleep) == "function" then
    rex.sleep(sec)
  else
    pcall(rex.exec, { "/bin/sleep", tostring(sec) }, { timeout = math.ceil(sec) + 2 })
  end
end

local function waitForAgentReady(block_id, target_cmd, max_wait, settle)
  local step = 0.25
  local elapsed = 0
  local want = baseName(target_cmd or "")
  while elapsed < max_wait do
    local pstat = rex.block.call(TERMINAL, "program_status", { block_id = block_id })
    if type(pstat) == "table" and type(pstat.records) == "table" and #pstat.records > 0 then
      break
    end

    local proc = rex.block.call(TERMINAL, "process", { block_id = block_id })
    local fg = type(proc) == "table" and type(proc.foreground) == "table" and baseName(proc.foreground.name) or ""
    local matches = want ~= "" and (fg == want or M.KNOWN_AGENTS[fg] ~= nil)
    if matches then
      local fmt = rex.block.call(TERMINAL, "format", {
        block_id = block_id,
        trim = true,
        max_bytes = 256,
      })
      local content = type(fmt) == "table" and (fmt.content or "") or ""
      if #(content:gsub("%s+", "")) >= 16 then
        break
      end
    end

    sleepSeconds(step)
    elapsed = elapsed + step
  end
  if settle > 0 then
    sleepSeconds(settle)
  end
end

local function writePayload(dest_id, payload, submit)
  local data = M.bracketedPaste(payload)
  if submit then data = data .. "\r" end
  local _, werr = rex.block.call(TERMINAL, "write", {
    block_id = dest_id,
    data = data,
  })
  if werr then
    error("handoff: couldn't write to target pane: " .. tostring(werr), 0)
  end
end

local function handoffAction(ctx, args)
  args = args or {}
  if not ctx or not ctx.block_id then
    error("handoff: focus a terminal pane first.", 0)
  end

  local max_bytes = tonumber(args.max_bytes) or cfg.max_bytes
  local max_lines = tonumber(args.lines) or cfg.max_lines

  local text, cerr = captureTail(ctx.block_id, max_bytes, max_lines)
  if not text then
    error("handoff: " .. cerr, 0)
  end

  local src_info = inspectBlock({ block_id = ctx.block_id, label = "" })
  local home = type(src_info.proc) == "table" and src_info.proc.home or os.getenv("HOME")
  local src_cwd = M.resolveCwd(src_info.proc, src_info.pwd)
  local src_agent = M.detectAgent(src_info.proc, src_info.pstat)

  local probe = probeAgents(cfg.spawn, false)
  local mru = readMru()

  local target = args.target
  if type(target) ~= "string" or target == "" then
    local listed = rex.session.list_blocks{ session_id = ctx.session_id }
    local panes = { src_info }
    local current_window_id = nil
    for _, b in ipairs((listed and listed.blocks) or {}) do
      if b.block_id == ctx.block_id then
        current_window_id = b.window_id
      elseif b.creator_name == TERMINAL and b.placement == "placed" then
        panes[#panes + 1] = inspectBlock(b)
      end
    end

    while true do
      local items = M.buildPickerItems(panes, ctx.block_id, current_window_id, cfg.spawn, home, {
        probe = probe,
        mru = mru,
      })
      local picked, why = rex.ui.pick{
        title = "Handoff Pane to Agent",
        placeholder = "Pick a running agent pane or spawn one you use…",
        items = items,
      }
      if not picked then
        if why == "busy" then
          error("handoff: Rex is already asking something else.", 0)
        end
        return
      end

      if picked == "action:list_all" then
        local all_picked, all_why = rex.ui.pick{
          title = "All Agents",
          placeholder = "Pick any agent (missing ones install automatically)…",
          items = M.buildAllAgentsItems(cfg.spawn, probe),
        }
        if not all_picked then
          if all_why == "busy" then
            error("handoff: Rex is already asking something else.", 0)
          end
          return
        end
        if all_picked ~= "action:back" then
          target = all_picked
          break
        end
      else
        target = picked
        break
      end
    end
  end

  local payload = M.formatPayload({
    program = src_agent.app,
    cwd = M.shortenPath(src_cwd or "", home),
  }, text, args.prompt)

  local submit = args.submit
  if submit == nil then submit = cfg.auto_submit end

  local sp = findSpawn(target)
  if sp then
    local needs_install = not (probe.installed and probe.installed[sp.cmd])
    local cmd = M.installAndExecCommand(sp)
    local options = { command = { "/bin/zsh", "-lc", cmd } }
    if src_cwd and src_cwd ~= "" then options.cwd = src_cwd end
    local created, serr = rex.session.new_split{
      anchor_id = ctx.block_id,
      direction = cfg.split_direction,
      side = cfg.split_side,
      ratio = cfg.split_ratio,
      focus = true,
      layout = rex.layout.block{
        flavor = SHELL,
        label = sp.label,
        options = options,
      },
    }
    if serr or type(created) ~= "table" then
      error("handoff: couldn't spawn " .. sp.label .. ": " .. tostring(serr or "failed"), 0)
    end
    recordMru(sp.cmd)
    if needs_install then
      cached_probe = nil
    end
    local new_block_id = created.block_ids and created.block_ids[1]
    if new_block_id then
      pcall(rex.session.focus_block, { block_id = new_block_id })
      local wait_s = needs_install and cfg.spawn_install_wait_seconds or cfg.spawn_wait_seconds
      waitForAgentReady(new_block_id, sp.cmd, wait_s, cfg.spawn_settle_seconds)
      writePayload(new_block_id, payload, submit)
    end
    return { target = sp.id, block_id = new_block_id, bytes = #payload, installed = needs_install, submitted = submit }
  end

  local dest_id = target:gsub("^block:", "")
  writePayload(dest_id, payload, submit)
  pcall(rex.session.focus_block, { block_id = dest_id })
  return { target = dest_id, bytes = #payload, submitted = submit }
end

function M.setup(opts)
  if type(opts) == "table" then
    for k, v in pairs(opts) do cfg[k] = v end
  end

  rex.action{
    name = "handoff_pane",
    title = "Handoff Pane to Agent…",
    description = "Capture this pane's live scrollback and paste it into another running agent pane or a fresh split without submitting.",
    category = "Agents",
    keywords = "handoff send pane agent context claude agy codex gemini opencode pi cursor aider amp goose droid copilot grok",
    args = {
      target = "string?",
      prompt = "string?",
      lines = "integer?",
      max_bytes = "integer?",
      submit = "boolean?",
    },
    run = handoffAction,
  }

  if cfg.key and cfg.key ~= "" then
    rex.bind(cfg.key, "handoff_pane")
  end
end

return M
