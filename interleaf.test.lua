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

-- labels & window lookup
eq(interleaf.paneLabel("/Users/dps/study/romans-8.leaf"), "Interleaf · romans-8.leaf", "paneLabel uses basename")
eq(interleaf.isEditorBlock({ label = "Interleaf · study.leaf" }), true, "isEditorBlock matches label")
eq(interleaf.isEditorBlock({ label = "shell" }), false, "isEditorBlock ignores shell")
local found = interleaf.findEditorInWindow({
  blocks = {
    { block_id = "b1", window_id = "w1", label = "shell", placement = "placed" },
    { block_id = "b2", window_id = "w2", label = "Interleaf · a.leaf", placement = "placed" },
    { block_id = "b3", window_id = "w1", label = "Interleaf · b.leaf", placement = "placed" },
  },
}, "w1")
eq(found and found.block_id, "b3", "findEditorInWindow scopes to active window")

-- buildEditArgv
local argv = interleaf.buildEditArgv({
  file = "/path with spaces/study.leaf",
  pretty = true,
  theme = "paper",
})
eq(argv[1], "/bin/sh", "buildEditArgv invokes /bin/sh")
eq(argv[2], "-lc", "buildEditArgv uses -lc")
eq(argv[6], "-f", "buildEditArgv passes -f before subcommand")
eq(argv[7], "/path with spaces/study.leaf", "buildEditArgv preserves path with spaces")
eq(argv[8], "edit", "buildEditArgv invokes edit subcommand")
eq(argv[9], "--pretty", "buildEditArgv passes --pretty")
eq(argv[10], "--theme=paper", "buildEditArgv passes --theme")

-- buildResumeRule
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
