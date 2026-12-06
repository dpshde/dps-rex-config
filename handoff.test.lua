local source = debug.getinfo(1, "S").source:gsub("^@", "")
local modulePath = source:gsub("handoff%.test%.lua$", "handoff.lua")
local handoff = dofile(modulePath)

local failures = 0

local function same(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= "table" then return a == b end
  local seen = {}
  for key, value in pairs(a) do
    seen[key] = true
    if not same(value, b[key]) then return false end
  end
  for key in pairs(b) do
    if not seen[key] then return false end
  end
  return true
end

local function eq(actual, expected, name)
  if same(actual, expected) then return end
  failures = failures + 1
  print("FAIL " .. name)
  print("  actual   " .. tostring(actual))
  print("  expected " .. tostring(expected))
end

-- pathFromPwd & shortenPath
eq(handoff.pathFromPwd("file://mac.local/Users/dps/My%20Repo"), "/Users/dps/My Repo", "pathFromPwd decodes file URL")
eq(handoff.pathFromPwd("/tmp/foo"), "/tmp/foo", "pathFromPwd passes plain path")
eq(handoff.shortenPath("/Users/dps/Developer/canon", "/Users/dps"), "~/Developer/canon", "shortenPath home prefix")
eq(handoff.shortenPath("/Users/dps", "/Users/dps"), "~", "shortenPath exact home")

-- shellQuote & spawnShellCommand
eq(handoff.shellQuote("it's ok"), "'it'\\''s ok'", "shellQuote escapes single quotes")
eq(
  handoff.spawnShellCommand({ "agy", "-i", "fix 'this'" }),
  "exec 'agy' '-i' 'fix '\\''this'\\'''",
  "spawnShellCommand quotes argv"
)

-- sanitizePaste & bracketedPaste
eq(handoff.sanitizePaste("a\27[200~b\27[201~c"), "abc", "sanitizePaste strips nested paste markers")
eq(handoff.bracketedPaste("hello\nworld"), "\27[200~hello\nworld\27[201~", "bracketedPaste wraps cleanly")

-- trimScrollback
eq(handoff.trimScrollback("\n\n  line 1\nline 2\nline 3\n\n  \n", 2), "line 2\nline 3", "trimScrollback keeps last N non-blank lines")
eq(handoff.trimScrollback("  \n\n  ", 10), "", "trimScrollback blank input returns empty")

-- detectAgent
local det1 = handoff.detectAgent(
  { foreground = { name = "agy", cwd = "/Users/dps/Developer/canon" } },
  { records = { { app = "antigravity", effective_app = "antigravity", state = "working", owner = { name = "agy", pid = 12 } } } }
)
eq(det1, { is_agent = true, app = "Antigravity", state = "working", cmd = "agy" }, "detectAgent prefers program_status record")

local det2 = handoff.detectAgent(
  { foreground = { name = "claude" } },
  {}
)
eq(det2, { is_agent = true, app = "Claude Code", state = nil, cmd = "claude" }, "detectAgent matches foreground name")

local det3 = handoff.detectAgent(
  { foreground = { name = "zsh" }, ancestors = { { name = "pi" } } },
  {}
)
eq(det3, { is_agent = true, app = "Pi", state = "running zsh", cmd = "pi" }, "detectAgent detects agent ancestor running subcommand")

local det4 = handoff.detectAgent(
  { foreground = { name = "zsh" } },
  {}
)
eq(det4, { is_agent = false, app = "zsh", state = nil, cmd = "zsh" }, "detectAgent leaves plain shell as non-agent")

-- buildPickerItems ordering: same-window agents -> other-window agents -> used spawns -> list all -> other panes
local spawn_sample = {
  { id = "spawn:agy", label = "Antigravity (agy)", cmd = "agy", install = "curl agy" },
  { id = "spawn:codex", label = "Codex (codex)", cmd = "codex", install = "npm install -g @openai/codex" },
}
local probe_sample = handoff.parseProbeOutput("BIN:agy\nSTATE:agy\n")
local items = handoff.buildPickerItems({
  { block_id = "src", window_id = "w1", label = "shell", proc = { foreground = { name = "zsh", cwd = "/Users/dps/a" } } },
  { block_id = "other_shell", window_id = "w1", label = "logs", proc = { foreground = { name = "tail", cwd = "/Users/dps/a" } } },
  { block_id = "other_agent", window_id = "w2", label = "shell", proc = { foreground = { name = "claude", cwd = "/Users/dps/b" } } },
  { block_id = "same_agent", window_id = "w1", label = "shell", proc = { foreground = { name = "agy", cwd = "/Users/dps/a" } }, pstat = { records = { { app = "antigravity", state = "idle", owner = { name = "agy" } } } } },
}, "src", "w1", spawn_sample, "/Users/dps", { probe = probe_sample })

eq(#items, 5, "buildPickerItems shows used spawns + list_all button")
eq(items[1].id, "block:same_agent", "same-window agent comes first")
eq(items[1].subtitle, "same window · idle · ~/a", "same-window agent subtitle")
eq(items[2].id, "block:other_agent", "other-window agent comes second")
eq(items[3].id, "spawn:agy", "used spawn comes after agents")
eq(items[4].id, "action:list_all", "list_all button appears when hidden agents exist")
eq(items[5].id, "block:other_shell", "other terminal panes come last")

-- buildAllAgentsItems marks installed vs not installed
local all_items = handoff.buildAllAgentsItems(spawn_sample, probe_sample)
eq(#all_items, 3, "buildAllAgentsItems includes Back + all spawns")
eq(all_items[1].id, "action:back", "first item is Back")
eq(all_items[2].title, "+ New Antigravity (agy)", "installed agent shows + New")
eq(all_items[3].title, "↓ Install & open Codex (codex)", "missing agent shows Install & open")

-- installAndExecCommand
local inst_cmd = handoff.installAndExecCommand(spawn_sample[2])
eq(inst_cmd:find("command %-v 'codex'") ~= nil, true, "installAndExecCommand checks command -v")
eq(inst_cmd:find("npm install %-g @openai/codex") ~= nil, true, "installAndExecCommand runs installer")
eq(inst_cmd:find("exec 'codex'") ~= nil, true, "installAndExecCommand execs agent")

-- formatPayload
local payload = handoff.formatPayload({ program = "zsh", cwd = "~/Developer/canon" }, "error: boom", nil)
eq(
  payload,
  "Source pane (zsh in ~/Developer/canon):\n```text\nerror: boom\n```\n",
  "formatPayload omits header when no instruction is given"
)
local custom = handoff.formatPayload({ program = "Antigravity", cwd = "~/Developer" }, "hi", "  summarize this  ")
eq(
  custom,
  "summarize this\n\nSource pane (Antigravity in ~/Developer):\n```text\nhi\n```",
  "formatPayload custom instruction trimmed"
)

-- major agents coverage
for _, name in ipairs({ "agy", "claude", "codex", "gemini", "opencode", "pi", "cursor-agent", "aider", "amp", "goose", "droid", "copilot", "grok" }) do
  local d = handoff.detectAgent({ foreground = { name = name } }, {})
  eq(d.is_agent, true, "detectAgent recognizes " .. name)
end

if failures > 0 then
  error(tostring(failures) .. " test(s) failed", 0)
end
print("handoff.test.lua ok")
