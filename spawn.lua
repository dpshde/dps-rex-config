-- Spawn an agent in a fresh session on the focused computer.
--
-- One picker (AGY / Claude / Grok), then a new Rex session whose first tab runs
-- that agent — a new thread, since it's a fresh process — in the focused pane's
-- working directory, shown on the client that pressed the key.
--
-- Shares agents.lua's list, install recipes, and install-then-exec prelude, so
-- there is one owner of the agent list.

local M = {}

local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"

-- Resolve the sibling module both ways: Rex's require in the config dir, or
-- dofile beside this file under plain Lua tests.
local function sibling(name)
  local ok, mod = pcall(require, name)
  if ok and type(mod) == "table" then return mod end
  local src = debug.getinfo(1, "S").source:gsub("^@", "")
  return dofile(src:gsub("[^/]*$", "") .. name .. ".lua")
end
local agents = sibling("agents")

local cfg = {
  key = "alt+cmd+n",
  -- Order is the picker order. Only these spawn; add cmds from agents.AGENTS.
  agents = { "agy", "claude", "grok" },
}

function M.agentsFor(cmds)
  local by_cmd = {}
  for _, a in ipairs(agents.AGENTS) do by_cmd[a.cmd] = a end
  local out = {}
  for _, cmd in ipairs(cmds or cfg.agents) do
    if by_cmd[cmd] then out[#out + 1] = by_cmd[cmd] end
  end
  return out
end

function M.label(a)
  return a.name .. " (" .. a.cmd .. ")"
end

function M.sessionLabel(cwd)
  if type(cwd) ~= "string" or cwd == "" then return "Agent" end
  local base = cwd:gsub("/+$", ""):match("([^/]+)$")
  return (base ~= nil and base ~= "") and base or "Agent"
end

function M.buildItems(agents)
  local items = {}
  for _, a in ipairs(agents) do
    items[#items + 1] = {
      id = a.cmd,
      title = M.label(a),
      subtitle = "new session · new thread · " .. a.cmd,
    }
  end
  return items
end

function M.commandFor(a)
  return { "/bin/zsh", "-lc", agents.installAndExecCommand(a) }
end

function M.createArgs(a, cwd, layout)
  return {
    label = M.sessionLabel(cwd),
    initial_windows = {
      { window_label = a.name, layout = layout },
    },
  }
end

local function pick(spec)
  local choice, why = rex.ui.pick(spec)
  if not choice and why == "busy" then
    error("spawn: Rex is already asking something else.", 0)
  end
  return choice
end

-- "Current focused computer": the server that holds the focused session when
-- Rex names it, otherwise the local server.
local function apiFor(ctx)
  local label = ctx and ctx.server
  if type(label) == "string" and label ~= "" and type(rex.server) == "function" then
    local ok, srv = pcall(rex.server, label)
    if ok and type(srv) == "table" then return srv end
  end
  return rex
end

local function focusedCwd(api, ctx)
  if ctx and ctx.block_id then
    local ok, res = pcall(api.block.call, TERMINAL, "pwd", { block_id = ctx.block_id })
    local path = ok and type(res) == "table" and agents.pathFromPwd(res.pwd) or nil
    if path and path ~= "" then return path end
  end
  return os.getenv("HOME")
end

local function spawnAction(ctx, args)
  local api = apiFor(ctx)
  local agents = M.agentsFor()
  if #agents == 0 then error("spawn: no known agents to spawn.", 0) end

  local cmd = pick{
    title = "Spawn Agent",
    placeholder = "New session with which agent?",
    items = M.buildItems(agents),
  }
  if not cmd then return end

  local agent = nil
  for _, a in ipairs(agents) do
    if a.cmd == cmd then agent = a end
  end
  if not agent then error("spawn: unknown agent " .. tostring(cmd), 0) end

  local cwd = focusedCwd(api, ctx)
  local layout = rex.layout.block{
    flavor = SHELL,
    label = agent.name,
    options = { command = M.commandFor(agent), cwd = cwd },
  }

  local created, err = api.call("session.create", M.createArgs(agent, cwd, layout))
  if type(created) ~= "table" or created.session_id == nil then
    error("spawn: couldn't create session: " .. tostring(err or "no response"), 0)
  end

  local win = created.initial_windows and created.initial_windows[1]
  local block_id = win and win.block_ids and win.block_ids[1]
  local window_id = win and win.window_id

  if block_id then pcall(api.session.focus_block, { block_id = block_id }) end
  -- The server's focus is not always the tab the app shows; ask this client to
  -- select the new session. A missing client must not fail the spawn.
  pcall(rex.client.queue, "session.select", {
    session_id = created.session_id,
    window_id = window_id,
  })

  return {
    session_id = created.session_id,
    agent = agent.cmd,
    cwd = cwd,
  }
end

function M.setup(opts)
  if type(opts) == "table" then
    for k, v in pairs(opts) do cfg[k] = v end
  end

  rex.action{
    name = "spawn_agent",
    title = "Spawn Agent…",
    description = "Open a new session with AGY, Claude, or Grok in the focused pane's directory, and jump to it.",
    category = "Agents",
    keywords = "spawn new session agent claude agy antigravity grok thread",
    run = spawnAction,
  }

  if cfg.key and cfg.key ~= "" then rex.bind(cfg.key, "spawn_agent") end
end

return M
