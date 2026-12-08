local source = debug.getinfo(1, "S").source:gsub("^@", "")
local dir = source:gsub("spawn%.test%.lua$", "")
local spawn = dofile(dir .. "spawn.lua")

local failures = 0

local function same(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= "table" then return a == b end
  local seen = {}
  for k, v in pairs(a) do seen[k] = true; if not same(v, b[k]) then return false end end
  for k in pairs(b) do if not seen[k] then return false end end
  return true
end

local function eq(actual, expected, name)
  if same(actual, expected) then return end
  failures = failures + 1
  print("FAIL " .. name .. "\n  actual   " .. tostring(actual) .. "\n  expected " .. tostring(expected))
end

-- agents: defaults are exactly AGY/Claude/Grok, in that order, from handoff.AGENTS
local agents = spawn.agentsFor()
eq(#agents, 3, "three default agents")
eq({ agents[1].cmd, agents[2].cmd, agents[3].cmd }, { "agy", "claude", "grok" }, "picker order AGY, Claude, Grok")
eq(spawn.agentsFor({ "codex" })[1].cmd, "codex", "explicit agent list is honored")
eq(#spawn.agentsFor({ "not-real" }), 0, "unknown commands are dropped")

-- labels
eq(spawn.label(agents[2]), "Claude Code (claude)", "label names the cmd")
eq(spawn.sessionLabel("/Users/dps/Developer/pj"), "pj", "session label is directory name")
eq(spawn.sessionLabel("/Users/dps/Developer/pj/"), "pj", "trailing slash ignored")
eq(spawn.sessionLabel(nil), "Agent", "no cwd falls back to Agent")
eq(spawn.sessionLabel("/"), "Agent", "root falls back to Agent")

-- picker items
local items = spawn.buildItems(agents)
eq(#items, 3, "one item per agent")
eq(items[1].id, "agy", "item id is the cmd")
eq(items[1].title, "Antigravity (agy)", "item title uses the agent name")
eq(items[3].id, "grok", "grok last")

-- command: install-on-missing then exec, shared with handoff
local argv = spawn.commandFor(agents[2])
eq(argv[1], "/bin/zsh", "runs through zsh")
eq(argv[2], "-lc", "runs as a login shell")
eq(argv[3]:find("exec 'claude'", 1, true) ~= nil, true, "execs the agent")
eq(argv[3]:find("Installing", 1, true) ~= nil, true, "installs when missing")

-- create args
local layout = { block = { flavor = "shell" } }
local args = spawn.createArgs(agents[1], "/Users/dps/Developer/canon", layout)
eq(args.label, "canon", "session named after the directory")
eq(args.initial_windows[1].window_label, "Antigravity", "window named after the agent")
eq(args.initial_windows[1].layout, layout, "layout is passed through")

for _, a in ipairs(agents) do
  local base = a.name:gsub("%s+", "")
  eq(type(a.install), "string", a.cmd .. " has an install recipe")
  eq(#spawn.commandFor(a), 3, a.cmd .. " command has three argv parts")
  eq(spawn.sessionLabel("/x/" .. base), base, base .. " round-trips through the label")
end

if failures > 0 then error(tostring(failures) .. " test(s) failed", 0) end
print("spawn.test.lua ok")
