local source = debug.getinfo(1, "S").source:gsub("^@", "")
local agents = dofile(source:gsub("agents%.test%.lua$", "agents.lua"))

local failures = 0

local function eq(actual, expected, name)
  if actual == expected then return end
  failures = failures + 1
  print("FAIL " .. name .. "\n  actual   " .. tostring(actual) .. "\n  expected " .. tostring(expected))
end

local function isTrue(value, name)
  if value then return end
  failures = failures + 1
  print("FAIL " .. name)
end

-- the list is well formed
local seen = {}
for _, a in ipairs(agents.AGENTS) do
  isTrue(type(a.cmd) == "string" and a.cmd ~= "", a.cmd .. " has a cmd")
  isTrue(type(a.name) == "string" and a.name ~= "", a.cmd .. " has a name")
  isTrue(type(a.install) == "string" and a.install ~= "", a.cmd .. " has an install recipe")
  isTrue(seen[a.cmd] == nil, a.cmd .. " appears once")
  seen[a.cmd] = true
  eq(agents.KNOWN_NAMES[a.cmd], a.name, a.cmd .. " is in KNOWN_NAMES")
end
eq(agents.KNOWN_NAMES.kiro, "Kiro", "extra known names survive")

-- naming
eq(agents.baseName("/usr/local/bin/claude"), "claude", "baseName takes the last segment")
eq(agents.baseName("-claude"), "claude", "baseName trims a leading dash")
eq(agents.baseName(nil), "", "baseName tolerates nil")
eq(agents.agentLabel({ cmd = "claude", name = "Claude Code" }), "Claude Code", "label when the name contains the cmd")
eq(agents.agentLabel({ cmd = "grok", name = "Grok" }), "Grok", "label without a parenthetical")
eq(agents.agentLabel({ cmd = "agy", name = "Antigravity" }), "Antigravity (agy)", "label adds the cmd")

-- quoting
eq(agents.shellQuote("it's ok"), "'it'\\''s ok'", "shellQuote escapes single quotes")

-- install-then-exec
local script = agents.installAndExecCommand({ cmd = "grok", name = "Grok", install = "npm i -g grok" })
isTrue(script:find("if ! command -v 'grok'", 1, true) ~= nil, "checks the binary first")
isTrue(script:find("npm i -g grok || exit 1", 1, true) ~= nil, "runs the install recipe")
isTrue(script:find("exec 'grok'", 1, true) ~= nil, "execs the agent")
eq(agents.installAndExecCommand({ cmd = "x" }), "exec 'x'", "no recipe means plain exec")

-- paths
eq(agents.pathFromPwd("file://mac.local/Users/dps/My%20Repo"), "/Users/dps/My Repo", "pathFromPwd decodes a file URL")
eq(agents.pathFromPwd("/tmp/foo"), "/tmp/foo", "pathFromPwd passes a plain path")
eq(agents.pathFromPwd(""), nil, "pathFromPwd empty is nil")
eq(agents.shortenPath("/Users/dps/Developer/canon", "/Users/dps"), "~/Developer/canon", "shortenPath home prefix")
eq(agents.shortenPath("/Users/dps", "/Users/dps"), "~", "shortenPath exact home")
eq(agents.shortenPath("/Users/dps-other/app", "/Users/dps"), "/Users/dps-other/app", "shortenPath needs a boundary")

if failures > 0 then error(tostring(failures) .. " test(s) failed", 0) end
print("agents.test.lua ok")
