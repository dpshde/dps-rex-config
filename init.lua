
-- >>> frex: project tree and editor (Cmd+Shift+E). Options: see lua/frex.lua
local has_frex, frex = pcall(require, "frex")
if has_frex then
  frex.setup{
    -- width = 0.25,           -- share of the tab the tree opens at
    -- key = "cmd+shift+e",    -- open / focus / close the tree
  }
end
-- <<< frex

-- Skills grid. Command palette: "Skills".
require("skills").setup()

-- Atuin thread picker. Option+Cmd+T, or the command palette: "Resume thread…"
-- scope: global (default, every synced machine), host, or workspace.
require("atuin-threads").setup{
  -- key = "alt+cmd+t",
  -- scope = "global",
  -- limit = 200,
  -- place = "window",
}

-- HEY Mail picker + Rex pane viewer. Option+Cmd+H, or "HEY: Mail Picker".
require("hey").setup{
  key = "alt+cmd+h",
}

-- Instant pane-to-agent handoff. Option+Cmd+A, or "Handoff Pane to Agent…"
require("handoff").setup{
  key = "alt+cmd+a",
}

-- New agent session. Option+Cmd+N, or "Spawn Agent…"
require("spawn").setup{
  key = "alt+cmd+n",
  -- agents = { "agy", "claude", "grok" },  -- picker order; cmds from handoff.AGENTS
}

-- Interleaf `.leaf` Raw <-> Pretty in-place pane toggle + offline BSB passage pull.
-- Option+Cmd+L toggles raw/pretty; palette: "Interleaf: Toggle Raw / Pretty"
-- and "Interleaf: Pull Scripture Passage…".
require("interleaf").setup{
  key = "alt+cmd+l",
}
