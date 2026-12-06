-- Instant pane-to-agent handoff for Rex.
--
-- Captures the focused pane's live scrollback (`format` + `blob_read`) and
-- bracketed-pastes it into another running agent pane — or a freshly spawned
-- agent split — without auto-submitting. Shows only agents you've used by
-- default, with a "List all agents…" view that auto-installs missing ones.

local M = {}

local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"
local PASTE_START, PASTE_END = "\27[200~", "\27[201~"
local EXTRA_PATH = "$HOME/.local/share/mise/shims:$HOME/.local/bin:$HOME/.opencode/bin:/opt/homebrew/bin:/usr/local/bin"

-- Single source of truth for spawnable + detectable agents.
M.AGENTS = {
  { cmd = "agy",          name = "Antigravity",  dirs = { ".gemini/antigravity-cli" },                    install = "curl -fsSL https://antigravity.google/install.sh | sh" },
  { cmd = "claude",       name = "Claude Code",  dirs = { ".claude" },                                    install = "curl -fsSL https://claude.ai/install.sh | bash" },
  { cmd = "codex",        name = "Codex",        dirs = { ".codex" },                                     install = "npm install -g @openai/codex" },
  { cmd = "gemini",       name = "Gemini CLI",   dirs = { ".gemini/settings.json", ".gemini/oauth_creds.json" }, install = "npm install -g @google/gemini-cli" },
  { cmd = "opencode",     name = "OpenCode",     dirs = { ".config/opencode", ".local/share/opencode" },  install = "curl -fsSL https://opencode.ai/install | bash" },
  { cmd = "pi",           name = "Pi",           dirs = { ".pi" },                                        install = "npm install -g @mariozechner/pi-coding-agent" },
  { cmd = "cursor-agent", name = "Cursor Agent", dirs = { ".cursor" },                                    install = "curl https://cursor.com/install -fsS | bash" },
  { cmd = "aider",        name = "Aider",        dirs = { ".aider.conf.yml", ".aider", ".aider-desk" },   install = "uv tool install aider-chat || pip install aider-chat" },
  { cmd = "amp",          name = "Amp",          dirs = { ".config/amp", ".local/share/amp" },            install = "curl -fsSL https://ampcode.com/install.sh | bash" },
  { cmd = "goose",        name = "Goose",        dirs = { ".config/goose" },                              install = "brew install block-goose-cli" },
  { cmd = "droid",        name = "Droid",        dirs = { ".factory" },                                   install = "curl -fsSL https://app.factory.ai/cli | sh" },
  { cmd = "copilot",      name = "Copilot",      dirs = { ".copilot" },                                   install = "npm install -g @github/copilot" },
  { cmd = "grok",         name = "Grok",         dirs = { ".grok" },                                      install = "npm install -g @vibe-kit/grok-cli" },
}

local KNOWN_NAMES = {
  kiro = "Kiro", cline = "Cline", qwen = "Qwen Code",
  kimi = "Kimi", crush = "Crush", agent = "Agent",
}
for _, a in ipairs(M.AGENTS) do KNOWN_NAMES[a.cmd] = a.name end

local cfg = {
  key = "alt+cmd+a",
  max_bytes = 16384,
  max_lines = 200,
  auto_submit = false,
  agents = M.AGENTS,
}

local cached_probe = nil

local function trim(s)
  return type(s) == "string" and (s:gsub("^%s+", ""):gsub("%s+$", "")) or ""
end

local function baseName(name)
  if type(name) ~= "string" then return "" end
  return (name:gsub("^%-", ""):match("([^/]+)$") or name):lower()
end

local function agentLabel(a)
  return a.name:lower():find(a.cmd, 1, true) and a.name or (a.name .. " (" .. a.cmd .. ")")
end

function M.pathFromPwd(pwd)
  if type(pwd) ~= "string" or pwd == "" then return nil end
  if pwd:sub(1, 7) ~= "file://" then return pwd end
  local rest = pwd:sub(8)
  if rest:sub(1, 1) ~= "/" then rest = rest:match("^[^/]*(/.*)$") or rest end
  rest = rest:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end)
  return rest ~= "" and rest or nil
end

function M.shortenPath(path, home)
  if type(path) ~= "string" or path == "" then return "" end
  if type(home) == "string" and home ~= "" then
    if path == home then return "~" end
    local prefix = home:sub(-1) == "/" and home or (home .. "/")
    if path:sub(1, #prefix) == prefix then return "~/" .. path:sub(#prefix + 1) end
  end
  return path
end

function M.shellQuote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

function M.installAndExecCommand(a)
  local exec_line = "exec " .. M.shellQuote(a.cmd)
  if not a.install or a.install == "" then return exec_line end
  local qcmd = M.shellQuote(a.cmd)
  local qmsg = M.shellQuote("Installing " .. agentLabel(a) .. "...\n")
  return table.concat({
    "if ! command -v " .. qcmd .. " >/dev/null 2>&1; then",
    "  printf '%s' " .. qmsg,
    "  " .. a.install .. " || exit 1",
    '  export PATH="' .. EXTRA_PATH .. ':$PATH"',
    "fi",
    exec_line,
  }, "\n")
end

function M.bracketedPaste(text)
  local clean = type(text) == "string" and (text:gsub("\27%[20[01]~", "")) or ""
  return PASTE_START .. clean .. PASTE_END
end

function M.trimScrollback(text, max_lines)
  if type(text) ~= "string" or text == "" then return "" end
  local normalized = text:gsub("\r\n", "\n")
  normalized = normalized:gsub("\r", "\n")
  local lines = {}
  for line in (normalized .. "\n"):gmatch("(.-)\n") do
    lines[#lines + 1] = line
  end
  while #lines > 0 and lines[#lines]:match("^%s*$") do lines[#lines] = nil end
  local first = 1
  while first <= #lines and lines[first]:match("^%s*$") do first = first + 1 end
  if first > #lines then return "" end
  local start_idx = math.max(first, #lines - (max_lines or cfg.max_lines) + 1)
  local kept = {}
  for i = start_idx, #lines do kept[#kept + 1] = lines[i] end
  return table.concat(kept, "\n")
end

function M.detectAgent(proc, pstat)
  if type(pstat) == "table" and type(pstat.records) == "table" then
    for _, rec in ipairs(pstat.records) do
      local app = rec.effective_app or rec.app
      if type(app) == "string" and app ~= "" then
        local owner = type(rec.owner) == "table" and rec.owner.name or app
        local msg = type(rec.msg) == "string" and trim(rec.msg) or nil
        if msg == "" then msg = nil end
        return { is_agent = true, app = KNOWN_NAMES[baseName(owner)] or app, state = rec.state, msg = msg, cmd = owner }
      end
    end
  end

  local fg_name = type(proc) == "table" and type(proc.foreground) == "table" and proc.foreground.name or nil
  if fg_name and KNOWN_NAMES[baseName(fg_name)] then
    return { is_agent = true, app = KNOWN_NAMES[baseName(fg_name)], cmd = fg_name }
  end

  if type(proc) == "table" and type(proc.ancestors) == "table" then
    for _, anc in ipairs(proc.ancestors) do
      if type(anc) == "table" and anc.name and KNOWN_NAMES[baseName(anc.name)] then
        return { is_agent = true, app = KNOWN_NAMES[baseName(anc.name)], state = "running " .. (fg_name or "subcommand"), cmd = anc.name }
      end
    end
  end

  return { is_agent = false, app = fg_name or "shell", cmd = fg_name or "shell" }
end

function M.resolveCwd(proc, pwd)
  if type(proc) == "table" then
    if type(proc.foreground) == "table" and type(proc.foreground.cwd) == "string" and proc.foreground.cwd ~= "" then
      return proc.foreground.cwd
    end
    for _, anc in ipairs(proc.ancestors or {}) do
      if type(anc) == "table" and type(anc.cwd) == "string" and anc.cwd ~= "" then return anc.cwd end
    end
  end
  return type(pwd) == "table" and M.pathFromPwd(pwd.pwd) or nil
end

function M.parseProbeOutput(stdout)
  local installed, has_state = {}, {}
  for line in ((stdout or "") .. "\n"):gmatch("(.-)\n") do
    local kind, cmd = line:match("^(%w+):(.+)$")
    if kind == "BIN" then installed[cmd] = true
    elseif kind == "STATE" then has_state[cmd] = true end
  end
  return { installed = installed, has_state = has_state }
end

function M.classifyAgents(agents, probe, running_cmds)
  local installed = (probe and probe.installed) or {}
  local has_state = (probe and probe.has_state) or {}
  running_cmds = running_cmds or {}
  local used, fallback = {}, {}
  for _, a in ipairs(agents or M.AGENTS) do
    local is_inst = installed[a.cmd] == true
    if running_cmds[a.cmd] or (is_inst and has_state[a.cmd]) then
      used[#used + 1] = a
    elseif is_inst then
      fallback[#fallback + 1] = a
    end
  end
  return #used > 0 and used or fallback
end

function M.buildPickerItems(panes, current_block_id, current_window_id, agents, home, probe, current_session_id)
  agents = agents or M.AGENTS
  probe = probe or { installed = {}, has_state = {} }
  local same_win_agents, same_sess_agents, other_sess_agents, other_host_agents, other_panes = {}, {}, {}, {}, {}
  local running_cmds = {}

  for _, p in ipairs(panes or {}) do
    local info = M.detectAgent(p.proc, p.pstat)
    if info.is_agent and info.cmd then running_cmds[baseName(info.cmd)] = true end

    if p.block_id ~= current_block_id then
      local dir = M.shortenPath(M.resolveCwd(p.proc, p.pwd) or "", home)
      local remote = type(p.host) == "string" and p.host ~= ""
      local same_sess = not remote and (current_session_id == nil or p.session_id == nil or p.session_id == current_session_id)
      local same_win = same_sess and current_window_id ~= nil and p.window_id == current_window_id
      local sub = {}
      if remote then sub[#sub + 1] = p.host end
      if same_win then
        sub[#sub + 1] = "same window"
      elseif (remote or not same_sess) and type(p.session_label) == "string" and p.session_label ~= "" then
        sub[#sub + 1] = p.session_label
      end
      if info.state and info.state ~= "" then sub[#sub + 1] = info.state end
      if dir ~= "" then sub[#sub + 1] = dir end
      if type(p.title) == "string" and p.title ~= "" and p.title ~= info.msg then sub[#sub + 1] = p.title end

      local title
      if info.is_agent then
        title = info.msg and ("● " .. info.app .. " — " .. info.msg) or ("● " .. info.app)
      else
        title = "○ " .. (p.label ~= "" and p.label or info.app)
      end

      local item = {
        id = remote and ("host:" .. p.host .. ":" .. p.block_id) or ("block:" .. p.block_id),
        title = title,
        subtitle = table.concat(sub, " · "),
      }
      local bucket
      if not info.is_agent then
        bucket = other_panes
      elseif remote then
        bucket = other_host_agents
      elseif same_win then
        bucket = same_win_agents
      elseif same_sess then
        bucket = same_sess_agents
      else
        bucket = other_sess_agents
      end
      bucket[#bucket + 1] = item
    end
  end

  local used = M.classifyAgents(agents, probe, running_cmds)
  local items = {}
  for _, list in ipairs({ same_win_agents, same_sess_agents, other_sess_agents, other_host_agents }) do
    for _, it in ipairs(list) do items[#items + 1] = it end
  end
  for _, a in ipairs(used) do
    items[#items + 1] = {
      id = "spawn:" .. a.cmd,
      title = "+ New " .. agentLabel(a),
      subtitle = probe.installed[a.cmd] == false
        and "not installed · will install & paste context"
        or "spawn split and paste context",
    }
  end
  if #agents > #used then
    items[#items + 1] = {
      id = "action:list_all",
      title = "⋯ List all agents…",
      subtitle = "show all " .. tostring(#agents) .. " agents · auto-installs missing ones",
    }
  end
  for _, it in ipairs(other_panes) do items[#items + 1] = it end
  return items
end

function M.buildAllAgentsItems(agents, probe)
  local installed = (probe and probe.installed) or {}
  local items = { { id = "action:back", title = "← Back", subtitle = "return to handoff picker" } }
  for _, a in ipairs(agents or M.AGENTS) do
    local is_inst = installed[a.cmd] == true
    items[#items + 1] = {
      id = "spawn:" .. a.cmd,
      title = (is_inst and "+ New " or "↓ Install & open ") .. agentLabel(a),
      subtitle = is_inst and "installed · spawn split and paste context"
        or ("not installed · runs " .. (a.install or a.cmd)),
    }
  end
  return items
end

function M.formatPayload(meta, text, instruction)
  local parts = {}
  if meta and meta.program and meta.program ~= "" then parts[#parts + 1] = meta.program end
  if meta and meta.cwd and meta.cwd ~= "" then parts[#parts + 1] = "in " .. meta.cwd end
  local src = #parts > 0 and ("Source pane (" .. table.concat(parts, " ") .. "):") or "Source pane:"
  local header = trim(instruction)
  if header ~= "" then
    return table.concat({ header, "", src, "```text", text, "```" }, "\n")
  end
  return table.concat({ src, "```text", text, "```", "" }, "\n")
end

-- Runtime --------------------------------------------------------------------

local function probeAgents(agents)
  if cached_probe then return cached_probe end
  local lines = { 'export PATH="' .. EXTRA_PATH .. ':$PATH"' }
  for _, a in ipairs(agents) do
    local qcmd = M.shellQuote(a.cmd)
    lines[#lines + 1] = "command -v " .. qcmd .. " >/dev/null 2>&1 && printf 'BIN:%s\\n' " .. qcmd
    if a.dirs and #a.dirs > 0 then
      local checks = {}
      for _, rel in ipairs(a.dirs) do checks[#checks + 1] = '[ -e "$HOME/' .. rel .. '" ]' end
      lines[#lines + 1] = "(" .. table.concat(checks, " || ") .. ") && printf 'STATE:%s\\n' " .. qcmd
    end
  end
  local res = rex.exec({ "/bin/zsh", "-lc", table.concat(lines, "\n") }, { timeout = 5 })
  cached_probe = M.parseProbeOutput(res and res.stdout or "")
  return cached_probe
end

local function captureTail(block_id, max_bytes, max_lines)
  local probe, err = rex.block.call(TERMINAL, "format", {
    block_id = block_id, trim = true, unwrap = true, max_bytes = 1,
  })
  if type(probe) ~= "table" then return nil, "couldn't read source pane: " .. tostring(err or "no response") end
  local total = probe.total or #(probe.content or "")
  if total == 0 then return nil, "source pane has no output to hand off" end

  local raw = probe.content or ""
  if probe.id ~= nil and total > #raw then
    local offset = math.max(0, total - max_bytes)
    local chunk, rerr = rex.block.call(TERMINAL, "blob_read", {
      block_id = block_id, id = probe.id, offset = offset, max_bytes = max_bytes,
    })
    if type(chunk) ~= "table" or type(chunk.data) ~= "string" then
      return nil, "couldn't read pane scrollback: " .. tostring(rerr or "empty")
    end
    raw = offset > 0 and chunk.data:gsub("^[^\n]*\n", "") or chunk.data
  end

  local trimmed = M.trimScrollback(raw, max_lines)
  return trimmed ~= "" and trimmed or nil, "source pane has only blank lines"
end

local function inspectBlock(api, block, session_id, session_label, host)
  local id = block.block_id
  local title_res = api.block.call(TERMINAL, "title", { block_id = id })
  return {
    block_id = id,
    label = block.label or "",
    window_id = block.window_id,
    session_id = session_id,
    session_label = session_label,
    host = host,
    api = api,
    proc = api.block.call(TERMINAL, "process", { block_id = id }),
    pwd = api.block.call(TERMINAL, "pwd", { block_id = id }),
    title = type(title_res) == "table" and title_res.title or "",
    pstat = api.block.call(TERMINAL, "program_status", { block_id = id }),
  }
end

local function scanServerPanes(api, host, ctx, panes, by_key, seen)
  local ok, sres = pcall(api.call, "session.list")
  local sessions = (ok and type(sres) == "table" and type(sres.sessions) == "table" and #sres.sessions > 0)
    and sres.sessions
    or (not host and { { session_id = ctx.session_id, label = "" } } or {})

  local current_window_id = nil
  for _, s in ipairs(sessions) do
    local lok, listed = pcall(api.session.list_blocks, { session_id = s.session_id })
    for _, b in ipairs((lok and listed and listed.blocks) or {}) do
      if not host and b.block_id == ctx.block_id then
        current_window_id = b.window_id
        seen[b.block_id] = true
      elseif b.creator_name == TERMINAL and b.placement == "placed" and not seen[b.block_id] then
        seen[b.block_id] = true
        local iok, info = pcall(inspectBlock, api, b, s.session_id, s.label, host)
        if iok and info then
          panes[#panes + 1] = info
          local key = host and ("host:" .. host .. ":" .. b.block_id) or ("block:" .. b.block_id)
          by_key[key] = info
        end
      end
    end
  end
  return current_window_id
end

local function listAllSessionPanes(ctx, src)
  local panes, by_key, seen = { src }, {}, { [ctx.block_id] = true }
  local current_window_id = scanServerPanes(rex, nil, ctx, panes, by_key, seen)

  if type(rex.servers) == "function" and type(rex.server) == "function" then
    local ok, labels = pcall(rex.servers)
    for _, label in ipairs((ok and type(labels) == "table") and labels or {}) do
      local sok, srv = pcall(rex.server, label)
      if sok and type(srv) == "table" then
        scanServerPanes(srv, label, ctx, panes, by_key, seen)
      end
    end
  end
  return panes, by_key, current_window_id
end

local function pick(spec)
  local choice, why = rex.ui.pick(spec)
  if not choice and why == "busy" then
    error("handoff: Rex is already asking something else.", 0)
  end
  return choice
end

local function sleepSeconds(sec)
  if type(rex.sleep) == "function" then
    rex.sleep(sec)
  else
    pcall(rex.exec, { "/bin/sleep", tostring(sec) }, { timeout = math.ceil(sec) + 2 })
  end
end

local function waitForAgentReady(block_id, target_cmd, max_wait)
  local step, elapsed, want = 0.25, 0, baseName(target_cmd)
  while elapsed < max_wait do
    local pstat = rex.block.call(TERMINAL, "program_status", { block_id = block_id })
    if type(pstat) == "table" and type(pstat.records) == "table" and #pstat.records > 0 then break end
    local proc = rex.block.call(TERMINAL, "process", { block_id = block_id })
    local fg = type(proc) == "table" and type(proc.foreground) == "table" and baseName(proc.foreground.name) or ""
    if fg == want or KNOWN_NAMES[fg] ~= nil then
      local fmt = rex.block.call(TERMINAL, "format", { block_id = block_id, trim = true, max_bytes = 256 })
      if type(fmt) == "table" and #((fmt.content or ""):gsub("%s+", "")) >= 16 then break end
    end
    sleepSeconds(step)
    elapsed = elapsed + step
  end
  sleepSeconds(0.4)
end

local function writePayload(api, dest_id, payload, submit)
  local data = M.bracketedPaste(payload) .. (submit and "\r" or "")
  local _, err = api.block.call(TERMINAL, "write", { block_id = dest_id, data = data })
  if err then error("handoff: couldn't write to target pane: " .. tostring(err), 0) end
end

local function findAgent(target)
  local cmd = target:match("^spawn:(.+)$")
  if not cmd then return nil end
  for _, a in ipairs(cfg.agents) do
    if a.cmd == cmd then return a end
  end
  return nil
end

local function handoffAction(ctx, args)
  args = args or {}
  if not ctx or not ctx.block_id then error("handoff: focus a terminal pane first.", 0) end

  local text, cerr = captureTail(ctx.block_id, tonumber(args.max_bytes) or cfg.max_bytes, tonumber(args.lines) or cfg.max_lines)
  if not text then error("handoff: " .. cerr, 0) end

  local src = inspectBlock(rex, { block_id = ctx.block_id, label = "" })
  local home = type(src.proc) == "table" and src.proc.home or os.getenv("HOME")
  local src_cwd = M.resolveCwd(src.proc, src.pwd)
  local src_agent = M.detectAgent(src.proc, src.pstat)
  local probe = probeAgents(cfg.agents)

  local target = args.target
  local panes_by_id = {}
  if type(target) ~= "string" or target == "" then
    local panes, by_id, current_window_id = listAllSessionPanes(ctx, src)
    panes_by_id = by_id

    while true do
      local picked = pick{
        title = "Handoff Pane to Agent",
        placeholder = "Pick an open agent session/pane or spawn one…",
        items = M.buildPickerItems(panes, ctx.block_id, current_window_id, cfg.agents, home, probe, ctx.session_id),
      }
      if not picked then return end
      if picked == "action:list_all" then
        local all_picked = pick{
          title = "All Agents",
          placeholder = "Pick any agent (missing ones install automatically)…",
          items = M.buildAllAgentsItems(cfg.agents, probe),
        }
        if not all_picked then return end
        if all_picked ~= "action:back" then target = all_picked; break end
      else
        target = picked; break
      end
    end
  end

  local payload = M.formatPayload({ program = src_agent.app, cwd = M.shortenPath(src_cwd or "", home) }, text, args.prompt)
  local submit = args.submit ~= nil and args.submit or cfg.auto_submit

  local agent = findAgent(target)
  if agent then
    local needs_install = not probe.installed[agent.cmd]
    local options = { command = { "/bin/zsh", "-lc", M.installAndExecCommand(agent) } }
    if src_cwd and src_cwd ~= "" then options.cwd = src_cwd end
    local created, serr = rex.session.new_split{
      anchor_id = ctx.block_id, direction = "horizontal", side = "after", ratio = 0.5, focus = true,
      layout = rex.layout.block{ flavor = SHELL, label = agentLabel(agent), options = options },
    }
    if serr or type(created) ~= "table" then
      error("handoff: couldn't spawn " .. agentLabel(agent) .. ": " .. tostring(serr or "failed"), 0)
    end
    if needs_install then cached_probe = nil end
    local new_id = created.block_ids and created.block_ids[1]
    if new_id then
      pcall(rex.session.focus_block, { block_id = new_id })
      waitForAgentReady(new_id, agent.cmd, needs_install and 120 or 6)
      writePayload(rex, new_id, payload, submit)
    end
    return { target = target, block_id = new_id, bytes = #payload, installed = needs_install, submitted = submit }
  end

  local dest = panes_by_id[target]
  local dest_api = (dest and dest.api) or rex
  local dest_id = (dest and dest.block_id) or target:gsub("^host:[^:]+:", ""):gsub("^block:", "")
  writePayload(dest_api, dest_id, payload, submit)
  if dest and (dest.host or (dest.session_id and dest.session_id ~= ctx.session_id)) then
    pcall(dest_api.session.focus_block, { session_id = dest.session_id, block_id = dest_id })
    if not dest.host then
      pcall(rex.client.queue, "session.select", { session_id = dest.session_id, window_id = dest.window_id })
    end
  else
    pcall(rex.session.focus_block, { block_id = dest_id })
  end
  return { target = target, host = dest and dest.host or nil, bytes = #payload, submitted = submit }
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

  if cfg.key and cfg.key ~= "" then rex.bind(cfg.key, "handoff_pane") end
end

return M
