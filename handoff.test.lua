local source = debug.getinfo(1, "S").source:gsub("^@", "")
local modulePath = source:gsub("handoff%.test%.lua$", "handoff.lua")
local handoff = dofile(modulePath)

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

-- paths
eq(handoff.pathFromPwd("file://mac.local/Users/dps/My%20Repo"), "/Users/dps/My Repo", "pathFromPwd decodes file URL")
eq(handoff.pathFromPwd("/tmp/foo"), "/tmp/foo", "pathFromPwd passes plain path")
eq(handoff.shortenPath("/Users/dps/Developer/canon", "/Users/dps"), "~/Developer/canon", "shortenPath home prefix")
eq(handoff.shortenPath("/Users/dps", "/Users/dps"), "~", "shortenPath exact home")

-- quoting & paste
eq(handoff.shellQuote("it's ok"), "'it'\\''s ok'", "shellQuote escapes single quotes")
eq(handoff.bracketedPaste("a\27[200~b\27[201~c"), "\27[200~abc\27[201~", "bracketedPaste strips nested markers")

-- trimScrollback
eq(handoff.trimScrollback("\n\n  line 1\nline 2\nline 3\n\n  \n", 2), "line 2\nline 3", "trimScrollback keeps last N lines")
eq(handoff.trimScrollback("  \n\n  ", 10), "", "trimScrollback blank input returns empty")

-- detectAgent
eq(
  handoff.detectAgent(
    { foreground = { name = "agy", cwd = "/Users/dps/Developer/canon" } },
    { records = { { app = "antigravity", effective_app = "antigravity", state = "working", owner = { name = "agy", pid = 12 } } } }
  ),
  { is_agent = true, app = "Antigravity", state = "working", cmd = "agy" },
  "detectAgent prefers program_status"
)
eq(handoff.detectAgent({ foreground = { name = "zsh" }, ancestors = { { name = "pi" } } }, {}),
  { is_agent = true, app = "Pi", state = "running zsh", cmd = "pi" }, "detectAgent checks ancestors")
eq(handoff.detectAgent({ foreground = { name = "zsh" } }, {}),
  { is_agent = false, app = "zsh", cmd = "zsh" }, "detectAgent leaves plain shell non-agent")

for _, a in ipairs(handoff.AGENTS) do
  eq(handoff.detectAgent({ foreground = { name = a.cmd } }, {}).is_agent, true, "detectAgent recognizes " .. a.cmd)
end

-- picker ordering + used filtering + List all + auto-install
local sample_agents = {
  { cmd = "agy",    name = "Antigravity", dirs = { ".gemini/antigravity-cli" }, install = "curl agy" },
  { cmd = "codex",  name = "Codex",       dirs = { ".codex" },                  install = "npm install -g @openai/codex" },
  { cmd = "gemini", name = "Gemini CLI",  dirs = { ".gemini/settings.json" },   install = "npm install -g @google/gemini-cli" },
}
local probe = handoff.parseProbeOutput("BIN:agy\nSTATE:agy\n")
local items = handoff.buildPickerItems({
  { block_id = "src", session_id = "s1", window_id = "w1", label = "shell", proc = { foreground = { name = "zsh", cwd = "/Users/dps/a" } } },
  { block_id = "other_shell", session_id = "s1", window_id = "w1", label = "logs", proc = { foreground = { name = "tail", cwd = "/Users/dps/a" } } },
  { block_id = "remote_agent", host = "dps-mbp-server", session_id = "s9", session_label = "crisp-summit", window_id = "w8", label = "shell", proc = { foreground = { name = "aider", cwd = "/Users/dps/r" } } },
  { block_id = "other_sess_agent", session_id = "s2", session_label = "Sloop Canon", window_id = "w9", label = "shell", proc = { foreground = { name = "pi", cwd = "/Users/dps/c" } } },
  { block_id = "other_agent", session_id = "s1", window_id = "w2", label = "shell", proc = { foreground = { name = "claude", cwd = "/Users/dps/b" } } },
  { block_id = "same_agent", session_id = "s1", window_id = "w1", label = "shell", proc = { foreground = { name = "agy", cwd = "/Users/dps/a" } }, pstat = { records = { { app = "antigravity", state = "idle", msg = "Rex Ideas", owner = { name = "agy" } } } } },
}, "src", "w1", sample_agents, "/Users/dps", probe, "s1")

eq(#items, 7, "buildPickerItems includes cross-session + remote-host agents")
eq(items[1].id, "block:same_agent", "same-window agent first")
eq(items[1].title, "● Antigravity — Rex Ideas", "thread msg shown in title")
eq(items[1].subtitle, "same window · idle · ~/a", "same-window agent subtitle")
eq(items[2].id, "block:other_agent", "same-session agent second")
eq(items[3].id, "block:other_sess_agent", "other-session agent third")
eq(items[3].subtitle, "Sloop Canon · ~/c", "other-session label shown in subtitle")
eq(items[4].id, "host:dps-mbp-server:remote_agent", "remote-host agent fourth")
eq(items[4].subtitle, "dps-mbp-server · crisp-summit · ~/r", "remote host + session shown in subtitle")
eq(items[5].id, "spawn:agy", "used spawn fifth")
eq(items[6].id, "action:list_all", "list_all button sixth")
eq(items[7].id, "block:other_shell", "other panes last")

local all_items = handoff.buildAllAgentsItems(sample_agents, probe)
eq(#all_items, 4, "buildAllAgentsItems has Back + all")
eq(all_items[1].id, "action:back", "Back first")
eq(all_items[2].title, "+ New Antigravity (agy)", "installed agent shows + New")
eq(all_items[3].title, "↓ Install & open Codex", "missing agent shows Install & open")

local inst_cmd = handoff.installAndExecCommand(sample_agents[2])
eq(inst_cmd:find("command %-v 'codex'") ~= nil, true, "installAndExecCommand checks command -v")
eq(inst_cmd:find("npm install %-g @openai/codex") ~= nil, true, "installAndExecCommand runs installer")
eq(inst_cmd:find("exec 'codex'") ~= nil, true, "installAndExecCommand execs agent")

-- formatPayload
eq(handoff.formatPayload({ program = "zsh", cwd = "~/Developer/canon" }, "error: boom", nil),
  "Source pane (zsh in ~/Developer/canon):\n```text\nerror: boom\n```\n", "formatPayload without instruction")
eq(handoff.formatPayload({ program = "Antigravity", cwd = "~/Developer" }, "hi", "  summarize  "),
  "summarize\n\nSource pane (Antigravity in ~/Developer):\n```text\nhi\n```", "formatPayload with instruction")

if failures > 0 then error(tostring(failures) .. " test(s) failed", 0) end
print("handoff.test.lua ok")
