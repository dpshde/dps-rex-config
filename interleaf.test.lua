local source = debug.getinfo(1, "S").source:gsub("^@", "")
local modulePath = source:gsub("interleaf%.test%.lua$", "interleaf.lua")
local interleaf = dofile(modulePath)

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

-- findLeaf
eq(interleaf.findLeaf("/custom/leaf", "/Users/dps", function() return false end), "/custom/leaf", "findLeaf honors explicit bin")
eq(
  interleaf.findLeaf(nil, "/Users/dps", function(p) return p == "/Users/dps/.local/bin/leaf" end),
  "/Users/dps/.local/bin/leaf",
  "findLeaf falls back to ~/.local/bin/leaf"
)
eq(interleaf.findLeaf(nil, "/Users/dps", function() return false end), "leaf", "findLeaf falls back to PATH name")

-- pathFromPwd
eq(interleaf.pathFromPwd("file://mac.local/Users/dps/My%20Study"), "/Users/dps/My Study", "pathFromPwd decodes file URL")
eq(interleaf.pathFromPwd("/Users/dps/study"), "/Users/dps/study", "pathFromPwd passes plain path")
eq(interleaf.pathFromPwd(""), nil, "pathFromPwd empty returns nil")

-- buildOpenArgv / buildPassageArgv
eq(interleaf.buildOpenArgv("/bin/leaf", {}), { "/bin/leaf" }, "buildOpenArgv bare")
eq(
  interleaf.buildOpenArgv("/bin/leaf", { file = "/study/main.leaf", passage = " ROM.8.28 " }),
  { "/bin/leaf", "-f", "/study/main.leaf", "ROM.8.28" },
  "buildOpenArgv with file and passage"
)
eq(
  interleaf.buildOpenArgv("leaf", { remote = true, passage = "ps 23" }),
  { "leaf", "--remote", "ps 23" },
  "buildOpenArgv with remote"
)
eq(
  interleaf.buildPassageArgv("/bin/leaf", " jn 3:16 "),
  { "/bin/leaf", "passage", "jn 3:16", "--json" },
  "buildPassageArgv trims ref"
)
local rem = interleaf.buildRemoteLeafArgv({ "-f", "/path with spaces/study.leaf", "ROM.8.28" })
eq(rem[1], "/bin/sh", "buildRemoteLeafArgv invokes /bin/sh")
eq(rem[2], "-lc", "buildRemoteLeafArgv uses -lc")
eq(rem[4], "leaf", "buildRemoteLeafArgv sets $0 to leaf")
eq(rem[5], "-f", "buildRemoteLeafArgv forwards flags verbatim")
eq(rem[6], "/path with spaces/study.leaf", "buildRemoteLeafArgv preserves spaces without quoting")
eq(rem[7], "ROM.8.28", "buildRemoteLeafArgv forwards passage")

-- formatPassage: single verse
local p1 = interleaf.formatPassage({
  ref = "JHN.3.16",
  label = "John 3:16",
  translation = "BSB",
  startChapter = 3,
  endChapter = 3,
  verses = { { Ref = "JHN.3.16", Chapter = 3, Num = 16, Text = "For God so loved the world" } },
})
eq(p1.plain, "For God so loved the world", "formatPassage single verse plain")
eq(p1.cited, "For God so loved the world — John 3:16 (BSB)", "formatPassage single verse cited")

-- formatPassage: multi-verse same chapter
local p2 = interleaf.formatPassage({
  ref = "ROM.8.28-29",
  label = "Romans 8:28–29",
  translation = "BSB",
  startChapter = 8,
  endChapter = 8,
  verses = {
    { Ref = "ROM.8.28", Chapter = 8, Num = 28, Text = "And we know" },
    { Ref = "ROM.8.29", Chapter = 8, Num = 29, Text = "For those God foreknew" },
  },
})
eq(p2.plain, "[28] And we know [29] For those God foreknew", "formatPassage multi-verse numbers")

-- formatPassage: cross-chapter
local p3 = interleaf.formatPassage({
  ref = "ISA.52.15-53.1",
  label = "Isaiah 52:15–53:1",
  translation = "BSB",
  startChapter = 52,
  endChapter = 53,
  verses = {
    { Ref = "ISA.52.15", Chapter = 52, Num = 15, Text = "So He will sprinkle" },
    { Ref = "ISA.53.1", Chapter = 53, Num = 1, Text = "Who has believed" },
  },
})
eq(p3.plain, "[52:15] So He will sprinkle [53:1] Who has believed", "formatPassage cross-chapter numbers")

-- findPlacedBlock
local found = interleaf.findPlacedBlock({
  blocks = {
    { block_id = "block:1", label = "Interleaf", placement = "detached" },
    { block_id = "block:2", label = "shell", placement = "placed" },
    { block_id = "block:3", label = "Interleaf", placement = "placed" },
  },
}, "Interleaf")
eq(found and found.block_id, "block:3", "findPlacedBlock ignores detached blocks")
eq(interleaf.findPlacedBlock({ blocks = {} }, "Interleaf"), nil, "findPlacedBlock returns nil when absent")

-- buildResumeRule
eq(
  interleaf.buildResumeRule({ resume_dir = "~/study" }),
  {
    command = { "leaf" },
    flags = {
      ["-f"] = { "keep", values = 1 },
      ["--file"] = { "keep", values = 1 },
      ["--remote"] = "keep",
    },
    dir = "~/study",
  },
  "buildResumeRule includes optional dir"
)

if failures > 0 then error(tostring(failures) .. " test(s) failed", 0) end
print("interleaf.test.lua ok")
