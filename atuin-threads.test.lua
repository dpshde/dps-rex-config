local source = debug.getinfo(1, "S").source:gsub("^@", "")
local modulePath = source:gsub("atuin%-threads%.test%.lua$", "atuin-threads.lua")
local threads = dofile(modulePath)

local failures = 0

local function eq(actual, expected, name)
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
  if same(actual, expected) then return end
  failures = failures + 1
  print("FAIL " .. name)
  print("  actual   " .. tostring(actual))
  print("  expected " .. tostring(expected))
end

local function isTrue(value, name)
  if value then return end
  failures = failures + 1
  print("FAIL " .. name .. " (" .. tostring(value) .. ")")
end

eq(threads.shellSplit("cd -- /tmp/proj && claude --resume abc"), {
  "cd", "--", "/tmp/proj", "&&", "claude", "--resume", "abc",
}, "plain split")

eq(threads.shellSplit("cd -- '/Users/ada/my project' && codex resume 'ab cd'"), {
  "cd", "--", "/Users/ada/my project", "&&", "codex", "resume", "ab cd",
}, "single quotes")

eq(threads.shellSplit('cd -- "/tmp/a b" && grok --resume id'), {
  "cd", "--", "/tmp/a b", "&&", "grok", "--resume", "id",
}, "double quotes")

eq(threads.shellSplit("cd -- /tmp/a\\ b && pi --session id"), {
  "cd", "--", "/tmp/a b", "&&", "pi", "--session", "id",
}, "backslash escape")

eq(threads.shellSplit("cd -- /tmp && echo 'a && b'"), {
  "cd", "--", "/tmp", "&&", "echo", "a && b",
}, "quoted and is not a separator")

local parsed = threads.parseResumeCommand(
  "cd -- /Users/ada/Developer/demo && claude --resume abc12345\n"
)
eq(parsed.cwd, "/Users/ada/Developer/demo", "parse cwd")
eq(parsed.argv, { "claude", "--resume", "abc12345" }, "parse argv")

local bad, badErr = threads.parseResumeCommand("claude --resume x")
eq(bad, nil, "reject a command without cd")
isTrue(badErr ~= nil, "reject explains why")

eq(threads.pathFromPwd("/Users/ada/Developer"), "/Users/ada/Developer", "plain pwd")
eq(
  threads.pathFromPwd("file:///Users/ada/My%20Project"),
  "/Users/ada/My Project",
  "file url"
)
eq(
  threads.pathFromPwd("file://localhost/Users/ada/Developer"),
  "/Users/ada/Developer",
  "file url with host"
)
eq(threads.pathFromPwd(""), nil, "empty pwd")

eq(threads.shortenPath("/Users/ada/Developer/app", "/Users/ada"), "~/Developer/app", "shorten home")
eq(threads.shortenPath("/Users/ada", "/Users/ada"), "~", "home itself")
eq(threads.shortenPath("/tmp/app", "/Users/ada"), "/tmp/app", "outside home")
eq(threads.shortenPath("/Users/ada-other/app", "/Users/ada"), "/Users/ada-other/app", "prefix is not home")

local utc = threads.parseRfc3339("2026-12-06T05:00:00Z")
local offset = threads.parseRfc3339("2026-12-06T00:00:00-05:00")
eq(utc, offset, "zone offset agrees with Z")

local handle = io.popen(
  "python3 -c 'import datetime; print(int(datetime.datetime.fromisoformat(\"2026-12-06T04:49:29+00:00\").timestamp()))'"
)
local expectedEpoch = tonumber(handle:read("*a"))
handle:close()
eq(threads.parseRfc3339("2026-12-06T04:49:29.862+00:00"), expectedEpoch, "rfc3339 matches python")
eq(threads.parseRfc3339("nope"), nil, "bad timestamp")

local base = expectedEpoch
eq(threads.relativeAge(base, base + 10), "now", "just now")
eq(threads.relativeAge(base, base + 120), "2m", "minutes")
eq(threads.relativeAge(base, base + 7200), "2h", "hours")
eq(threads.relativeAge(base, base + 3 * 86400), "3d", "days")

local listed = threads.threadsFromJson({
  {
    atuin_id = "abc",
    title = "Fix login",
    preview = "the form",
    cwd = "/Users/ada/Developer/app",
    git_branch = "main",
    harness = "claude-code",
    updated_at = "2026-12-06T04:49:29+00:00",
  },
  {
    atuin_id = "abc",
    title = "duplicate",
    cwd = "/tmp",
    harness = "grok",
    updated_at = "2026-12-06T04:49:29+00:00",
  },
})
eq(#listed, 1, "dedupe")
eq(listed[1].harness, "claude-code", "keep first")

local searched = threads.threadsFromJson({
  {
    title = { text = "snippet title" },
    preview = { text = "matched the login form", matches = {} },
    session = {
      atuin_id = "def",
      title = "Real title",
      preview = "full preview",
      cwd = "/tmp/app",
      git_branch = "",
      harness = "grok",
      updated_at = "2026-12-06T04:49:29+00:00",
    },
  },
})
eq(searched[1].title, "Real title", "search uses session title")
eq(searched[1].matchPreview, "matched the login form", "search keeps snippet")

local item = threads.threadItem(listed[1], base + 120, "/Users/ada")
eq(item.id, "abc", "item id")
eq(item.title, "Fix login", "item title")
eq(item.subtitle, "claude  ·  ~/Developer/app  main", "item subtitle")
eq(threads.harnessAliases("claude-code"), { "claude" }, "claude matches without the word code")
eq(threads.harnessAliases("antigravity"), { "agy", "antigravity" }, "agy and antigravity both match")

eq(threads.matchHarness("grok"), "grok", "exact harness")
eq(threads.matchHarness("agy"), "antigravity", "short harness name")
eq(threads.matchHarness("Claude Code"), "claude-code", "display name is a harness")
eq(threads.matchHarness("cl"), nil, "a prefix is not a harness")
eq(threads.matchHarness("code"), nil, "the word code is not a harness")

local grokQuery = threads.classifyQuery("grok")
eq(grokQuery.kind, "harness", "grok is a harness filter")
eq(grokQuery.harness, "grok", "grok names grok")
eq(grokQuery.text, "", "a bare harness has no text")

local mixed = threads.classifyQuery("claude login")
eq(mixed.kind, "harness", "claude login keeps the harness")
eq(mixed.harness, "claude-code", "claude login names claude")
eq(mixed.text, "login", "claude login keeps the words")

local textQuery = threads.classifyQuery("login form")
eq(textQuery.kind, "text", "ordinary words stay text")
eq(textQuery.text, "login form", "text query is kept whole")
eq(threads.classifyQuery("").kind, "recent", "empty query lists recent threads")

local marked = threads.markOtherHosts({
  { atuinHost = "aaaa", title = "here" },
  { atuinHost = "bbbbccccdddd", title = "there" },
}, "aaaa")
eq(marked[1].rexHost, nil, "this machine is unmarked")
eq(marked[2].rexHost, "bbbbcccc", "another machine shows the start of its host id")

local narrowed = threads.filterThreads({
  { harness = "grok", title = "Fix the login form", preview = "", cwd = "", gitBranch = "" },
  { harness = "claude-code", title = "grok came up in chat", preview = "", cwd = "", gitBranch = "" },
  { harness = "grok", title = "Ship the palette", preview = "", cwd = "", gitBranch = "" },
}, { kind = "harness", harness = "grok", text = "login" })
eq(#narrowed, 1, "harness wins over a title that merely says grok")
eq(narrowed[1].title, "Fix the login form", "the remaining words still have to match")

local harnessNow = threads.parseRfc3339("2026-12-06T12:00:00Z")
local harnessRows = threads.usedHarnessItems({
  { harness = "grok", updatedAt = "2026-12-06T10:00:00Z" },
  { harness = "grok", updatedAt = "2026-12-06T11:00:00Z" },
  { harness = "claude-code", updatedAt = "2026-12-05T12:00:00Z" },
  { harness = "antigravity", updatedAt = "2026-12-06T12:00:00Z" },
}, harnessNow)
eq(harnessRows[1].id, "@all", "all is first")
eq(harnessRows[1].title, "All  now", "all age sits beside the name")
eq(harnessRows[1].detail, "4", "all count stays at the end")
eq(harnessRows[2].id, "grok", "newest harness follows all")
eq(harnessRows[2].title, "Grok  1h", "harness age sits beside the name")
eq(harnessRows[2].detail, "2", "harness count stays at the end")
eq(harnessRows[3].title, "Claude Code  1d", "claude display name")
eq(harnessRows[3].detail, "1", "older harness shows days")
eq(harnessRows[4].title, "Antigravity  now", "antigravity display name")
eq(item.detail, "2m", "item detail")
eq(item.icon, nil, "no repeated code icon")

local pickerThreads = {
  { atuinId = "t1", harness = "grok", title = "Fix login", updatedAt = "2026-12-06T11:00:00Z", cwd = "/tmp/a" },
  { atuinId = "t2", harness = "claude-code", title = "Ship palette", updatedAt = "2026-12-06T10:00:00Z", cwd = "/tmp/b" },
  { atuinId = "t3", harness = "grok", title = "Rename rows", updatedAt = "2026-12-06T09:00:00Z", cwd = "/tmp/c" },
}
local pickerItems = threads.threadPickerItems(pickerThreads, nil, harnessNow, "/Users/ada", true)
eq(#pickerItems, 4, "threads plus the harness view")
eq(pickerItems[1].id, "t1", "newest thread is first, so Enter picks it")
eq(pickerItems[4].id, "@harness", "harness view is last, not first")
eq(pickerItems[4].title, "Filter by harness…", "harness view title")
eq(#threads.threadPickerItems(pickerThreads, nil, harnessNow, "/Users/ada", false), 3, "no harness view when a harness preset is set")
local grokItems = threads.threadPickerItems(pickerThreads, "grok", harnessNow, "/Users/ada", true)
eq(#grokItems, 3, "filter keeps the two grok threads and the view")
eq(grokItems[1].id, "t1", "filtered first")
eq(grokItems[2].id, "t3", "filtered second")
eq(grokItems[3].title, "Harness: Grok…", "active filter shows in the view title")
eq(#threads.threadPickerItems({}, nil, harnessNow, "/Users/ada", true), 0, "empty list has no view")

local searchItem = threads.threadItem(searched[1], base, "/Users/ada")
eq(searchItem.subtitle, "grok  ·  /tmp/app  ·  matched the login form", "search subtitle is the match")
eq(searchItem.detail, "now", "search detail")

eq(threads.clampLimit(nil, 200), 200, "default limit")
eq(threads.clampLimit(5000, 200), 2000, "cap limit")
eq(threads.clampLimit(0, 200), 1, "floor limit")

local object, objectErr = threads.threadsFromJson({ error = "nope" })
eq(object, nil, "reject object json")
isTrue(objectErr ~= nil, "object json explains why")

eq(threads.harnessName("claude-code"), "Claude Code", "harness display name")
eq(threads.harnessName("amp"), "amp", "unknown harness keeps its id")
eq(threads.harnessName(""), "", "empty harness name")

local choices = threads.harnessItems("claude-code", {
  claude = true,
  grok = true,
  agy = true,
})
eq(choices[1].id, "@here", "own harness is the first choice")
eq(choices[1].title, "Resume in Claude Code", "own harness title")
eq(choices[1].subtitle, nil, "own harness is one line")
eq(choices[1].detail, nil, "own harness has no second label")
local choiceIds = {}
for _, item in ipairs(choices) do
  choiceIds[#choiceIds + 1] = item.id
end
eq(choiceIds, { "@here", "grok", "antigravity" }, "continue only in installed other harnesses")
eq(choices[2].title, "Continue in Grok", "continue title")

local continueOnly = threads.harnessItems("claude-code", {
  claude = true,
  grok = true,
  agy = true,
}, true)
eq(continueOnly[1].id, "grok", "continue skips the thread's own agent")
eq(continueOnly[1].title, "Continue in Grok", "continue title is the other agent")

local onlyHere = threads.harnessItems("amp", {})
eq(#onlyHere, 1, "no installed harnesses leaves the original")
eq(onlyHere[1].title, "Resume in amp", "unknown own harness")

local root = "/tmp/atuin-threads-path"
os.execute("rm -rf " .. root .. " && mkdir -p " .. root .. "/bin " .. root .. "/bin/claude")
local grokPath = root .. "/bin/grok"
local grokFile = io.open(grokPath, "w")
grokFile:write("#!/bin/sh\n")
grokFile:close()
local found = threads.commandsOnPath(root .. "/bin", { "grok", "claude", "codex" })
eq(found.grok, true, "file on PATH counts")
eq(found.claude, nil, "directory on PATH does not count")
eq(found.codex, nil, "missing command does not count")

if failures == 0 then
  print("ok")
else
  print(failures .. " failed")
  os.exit(1)
end
