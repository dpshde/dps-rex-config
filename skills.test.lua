local source = debug.getinfo(1, "S").source:gsub("^@", "")
local modulePath = source:gsub("skills%.test%.lua$", "skills.lua")
local skills = dofile(modulePath)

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

local agents = {
  { id = "claude", label = "Claude", mode = "folder" },
  { id = "codex", label = "Codex", mode = "folder" },
  { id = "pi", label = "pi", mode = "directory" },
}

local skill = {
  name = "rex",
  inSource = true,
  file = "/src/rex/SKILL.md",
  cells = {
    claude = { state = "link" },
    codex = { state = "link" },
    pi = { state = "drift", file = "/pi/rex/SKILL.md" },
  },
}

eq(skills.word("link"), "linked", "linked")
eq(skills.word("absent"), "not here", "not here")
eq(skills.word("copy"), "its own copy", "copy")
eq(skills.word("drift"), "drifted", "drifted")
eq(skills.word("local"), "only here", "only here")
eq(skills.flip("link", "directory", true), "off", "plain off")
eq(skills.flip("link", "folder", true), "confirm-off", "folder off asks")
eq(skills.flip("absent", "directory", true), "on", "turn on")
eq(skills.flip("absent", "folder", false), "no-source", "no source to point at")
eq(skills.flip("drift", "directory", true), "ask-replace", "drift asks")
eq(skills.flip("copy", "directory", true), "ask-replace", "copy asks")
eq(skills.flip("local", "directory", false), "only-here", "only here stays")
eq(skills.flip("broken", "directory", true), "ask-fix", "broken can point at source")
eq(skills.flip("broken", "directory", false), "ask-remove", "broken link can go")
eq(skills.subtitle(skill, agents), "Claude linked  Codex linked  pi drifted", "grid row")
eq(skills.agentRows(skill, agents), {
  { id = "claude", title = "Claude", subtitle = "linked" },
  { id = "codex", title = "Codex", subtitle = "linked" },
  { id = "pi", title = "pi", subtitle = "drifted" },
}, "agent list")
eq(skills.gridTitle(), "Skills", "compact title")
eq(
  skills.gridPlaceholder(agents),
  "Filter skills · Claude & Codex use whole source",
  "folder placeholder"
)
eq(
  skills.gridPlaceholder({ { id = "pi", label = "pi", mode = "directory" } }),
  "Filter skills",
  "plain placeholder"
)
eq(skills.fileChoices(skill, agents, "Edit"), {
  { id = "/src/rex/SKILL.md", title = "Edit source" },
  { id = "/pi/rex/SKILL.md", title = "Edit pi drifted" },
}, "edit asks when a copy drifted")

eq(skills.fileChoices({
  name = "solo",
  inSource = false,
  file = "/pi/solo/SKILL.md",
  cells = {
    claude = { state = "absent" },
    pi = { state = "local", file = "/pi/solo/SKILL.md" },
  },
}, agents, "View"), {
  { id = "/pi/solo/SKILL.md", title = "View pi only here" },
}, "local skill opens the agent file")

if failures > 0 then
  print(failures .. " failed")
  os.exit(1)
end
print("ok")
