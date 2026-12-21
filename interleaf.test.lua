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

-- findInterleaf: prefers `interleaf` and never falls back to `leaf-reader`
eq(
  interleaf.findInterleaf("/custom/interleaf", "/Users/dps", function() return false end),
  "/custom/interleaf",
  "findInterleaf honors explicit bin"
)
eq(
  interleaf.findInterleaf(nil, "/Users/dps", function(p) return p == "/Users/dps/.local/share/mise/shims/interleaf" end),
  "/Users/dps/.local/share/mise/shims/interleaf",
  "findInterleaf prefers interleaf shim"
)
eq(
  interleaf.findInterleaf(
    nil,
    "/Users/dps",
    function(p) return p == "/Users/dps/.local/bin/leaf" end,
    function(p) return p == "/Users/dps/.local/bin/leaf" and "leaf-reader 2.4.0" or nil end
  ),
  nil,
  "findInterleaf rejects leaf-reader binary"
)
eq(
  interleaf.findInterleaf(
    nil,
    "/Users/dps",
    function(p) return p == "/Users/dps/.local/bin/leaf" end,
    function(p) return p == "/Users/dps/.local/bin/leaf" and "leaf 0.1.0 (Interleaf CLI/TUI)" or nil end
  ),
  "/Users/dps/.local/bin/leaf",
  "findInterleaf accepts verified legacy Interleaf leaf binary"
)

-- paths, titles, and directory discovery
eq(interleaf.pathFromPwd("file://mac.local/Users/dps/My%20Study"), "/Users/dps/My Study", "pathFromPwd decodes file URL")
eq(
  interleaf.extractLeafFromTitle("romans-8-study.leaf (~/study) - NVIM", "/Users/dps/study", "/Users/dps"),
  "/Users/dps/study/romans-8-study.leaf",
  "extractLeafFromTitle resolves relative title file"
)
eq(
  interleaf.extractLeafFromTitle("~/notes/study.leaf - hx", "/tmp", "/Users/dps"),
  "/Users/dps/notes/study.leaf",
  "extractLeafFromTitle expands home prefix"
)
eq(interleaf.extractLeafFromTitle("README.md - nvim", "/Users/dps", "/Users/dps"), nil, "extractLeafFromTitle ignores non-.leaf")
eq(
  interleaf.collectLeafFiles({
    status = "ok",
    entries = {
      { name = "README.md", file = true },
      { name = "romans.leaf", file = true },
      { name = "study.leaf", file = true },
      { name = "subdir.leaf", file = false },
    },
  }),
  { "study.leaf", "romans.leaf" },
  "collectLeafFiles filters files and puts study.leaf first"
)

-- labels & block classification
eq(interleaf.paneLabel("/Users/dps/study/romans-8.leaf"), "Interleaf · romans-8.leaf", "paneLabel uses basename")
eq(interleaf.paneLabel(nil), "Interleaf", "paneLabel bare")
eq(interleaf.isPrettyBlock({ block_id = "b1", label = "Interleaf · study.leaf" }, nil), true, "isPrettyBlock matches label")
eq(interleaf.isPrettyBlock({ block_id = "b2", label = "shell" }, { foreground = { name = "interleaf" } }), true, "isPrettyBlock matches process")
eq(interleaf.isPrettyBlock({ block_id = "b3", label = "nvim" }, { foreground = { name = "nvim" } }), false, "isPrettyBlock leaves nvim raw")

-- argv builders
eq(
  interleaf.buildOpenArgv("/bin/interleaf", { file = "/study/main.leaf", passage = " ROM.8.28 " }),
  { "/bin/interleaf", "-f", "/study/main.leaf", "ROM.8.28" },
  "buildOpenArgv with file and passage"
)
local rem = interleaf.buildRemoteInterleafArgv({ "-f", "/path with spaces/study.leaf", "ROM.8.28" })
eq(rem[1], "/bin/sh", "buildRemoteInterleafArgv invokes /bin/sh")
eq(rem[4], "interleaf", "buildRemoteInterleafArgv sets $0")
eq(rem[6], "/path with spaces/study.leaf", "buildRemoteInterleafArgv preserves spaces")
eq(rem[3]:find("grep %-qi interleaf", 1) ~= nil, true, "buildRemoteInterleafArgv verifies legacy leaf")

-- formatPassage
local p1 = interleaf.formatPassage({
  ref = "JHN.3.16",
  label = "John 3:16",
  translation = "BSB",
  startChapter = 3,
  endChapter = 3,
  verses = { { Ref = "JHN.3.16", Chapter = 3, Num = 16, Text = "For God so loved the world" } },
})
eq(p1.cited, "For God so loved the world — John 3:16 (BSB)", "formatPassage single verse cited")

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

-- findDetachedPretty & buildResumeRule
local det = interleaf.findDetachedPretty({
  blocks = {
    { block_id = "block:1", label = "Interleaf · study.leaf", placement = "placed" },
    { block_id = "block:2", label = "Interleaf · study.leaf", placement = "detached" },
  },
}, "Interleaf · study.leaf")
eq(det and det.block_id, "block:2", "findDetachedPretty matches detached block")
eq(
  interleaf.buildResumeRule({ resume_dir = "~/study" }),
  {
    command = { "interleaf" },
    flags = {
      ["-f"] = { "keep", values = 1 },
      ["--file"] = { "keep", values = 1 },
      ["--remote"] = "keep",
    },
    dir = "~/study",
  },
  "buildResumeRule uses interleaf binary"
)

if failures > 0 then error(tostring(failures) .. " test(s) failed", 0) end
print("interleaf.test.lua ok")
