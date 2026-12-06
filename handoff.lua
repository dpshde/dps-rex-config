-- Instant pane-to-agent handoff for Rex.
--
-- Captures the tail of the focused terminal pane's live scrollback via
-- `com.superlogical.terminal.format` + `blob_read` and sends it directly to
-- another running agent pane (via bracketed paste) or spawns a fresh agent
-- split (`agy`, `claude`, `pi`) seeded with the context. Zero external CLIs,
-- no Atuin sync wait, works on local and remote hosts.

local M = {}

local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"
local PASTE_START = "\27[200~"
local PASTE_END = "\27[201~"

M.KNOWN_AGENTS = {
  agy = "Antigravity",
  claude = "Claude Code",
  pi = "Pi",
  codex = "Codex",
  ["cursor-agent"] = "Cursor Agent",
  aider = "Aider",
  opencode = "OpenCode",
  goose = "Goose",
  amp = "Amp",
}

M.DEFAULT_SPAWN = {
  {
    id = "spawn:agy",
    label = "Antigravity (agy)",
    argv = function(prompt) return { "agy", "-i", prompt } end,
  },
  {
    id = "spawn:claude",
    label = "Claude Code (claude)",
    argv = function(prompt) return { "claude", prompt } end,
  },
  {
    id = "spawn:pi",
    label = "Pi (pi)",
    argv = function(prompt) return { "pi", prompt } end,
  },
}

local cfg = {
  key = "alt+cmd+a",
  max_bytes = 16384,
  max_lines = 200,
  auto_submit = false,
  split_direction = "horizontal",
  split_side = "after",
  split_ratio = 0.5,
  spawn = M.DEFAULT_SPAWN,
}

local function trim(s)
  if type(s) ~= "string" then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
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

local function baseName(name)
  if type(name) ~= "string" then return "" end
  return (name:gsub("^%-", ""):match("([^/]+)$") or name):lower()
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

function M.buildPickerItems(panes, current_block_id, current_window_id, spawn_targets, home)
  local same_agents, other_agents, other_panes = {}, {}, {}

  for _, p in ipairs(panes or {}) do
    if p.block_id ~= current_block_id then
      local info = M.detectAgent(p.proc, p.pstat)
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

  local items = {}
  for _, it in ipairs(same_agents) do items[#items + 1] = it end
  for _, it in ipairs(other_agents) do items[#items + 1] = it end

  for _, sp in ipairs(spawn_targets or M.DEFAULT_SPAWN) do
    items[#items + 1] = {
      id = sp.id,
      title = "+ New " .. sp.label,
      subtitle = "spawn split with this pane's context",
    }
  end

  for _, it in ipairs(other_panes) do items[#items + 1] = it end
  return items
end

function M.formatPayload(meta, text, instruction)
  local header = trim(instruction)
  if header == "" then
    header = "Continue from this terminal pane context:"
  end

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

  return table.concat({
    header,
    "",
    source_line,
    "```text",
    text,
    "```",
  }, "\n")
end

-- Runtime helpers ------------------------------------------------------------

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

  local target = args.target
  if type(target) ~= "string" or target == "" then
    local listed = rex.session.list_blocks{ session_id = ctx.session_id }
    local panes = {}
    local current_window_id = nil
    for _, b in ipairs((listed and listed.blocks) or {}) do
      if b.block_id == ctx.block_id then
        current_window_id = b.window_id
      elseif b.creator_name == TERMINAL and b.placement == "placed" then
        panes[#panes + 1] = inspectBlock(b)
      end
    end

    local items = M.buildPickerItems(panes, ctx.block_id, current_window_id, cfg.spawn, home)
    local picked, why = rex.ui.pick{
      title = "Handoff Pane to Agent",
      placeholder = "Pick a running agent pane or spawn a new one…",
      items = items,
    }
    if not picked then
      if why == "busy" then
        error("handoff: Rex is already asking something else.", 0)
      end
      return
    end
    target = picked
  end

  local instruction = args.prompt
  if instruction == nil then
    local typed, why = rex.ui.input{
      title = "Handoff Instruction",
      placeholder = "Optional prompt (Enter to send context as-is)",
      confirm = "Handoff",
    }
    if typed == nil then
      if why == "busy" then
        error("handoff: Rex is already asking something else.", 0)
      end
      return
    end
    instruction = typed
  end

  local payload = M.formatPayload({
    program = src_agent.app,
    cwd = M.shortenPath(src_cwd or "", home),
  }, text, instruction)

  local sp = findSpawn(target)
  if sp then
    local cmd = M.spawnShellCommand(sp.argv(payload))
    local options = { command = { "/bin/zsh", "-lc", cmd } }
    if src_cwd and src_cwd ~= "" then options.cwd = src_cwd end
    local _, serr = rex.session.new_split{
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
    if serr then
      error("handoff: couldn't spawn " .. sp.label .. ": " .. tostring(serr), 0)
    end
    return { target = sp.id, bytes = #payload }
  end

  local dest_id = target:gsub("^block:", "")
  local data = M.bracketedPaste(payload)
  local submit = args.submit
  if submit == nil then submit = cfg.auto_submit end
  if submit then data = data .. "\r" end

  local _, werr = rex.block.call(TERMINAL, "write", {
    block_id = dest_id,
    data = data,
  })
  if werr then
    error("handoff: couldn't write to target pane: " .. tostring(werr), 0)
  end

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
    description = "Capture this pane's live scrollback and hand it to another running agent pane or a fresh split.",
    category = "Agents",
    keywords = "handoff send pane agent context claude agy pi",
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
