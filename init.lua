
-- >>> frex: project tree and editor (Cmd+Shift+E). Options: see lua/frex.lua
require("frex").setup{
  -- width = 0.25,           -- share of the tab the tree opens at
  -- key = "cmd+shift+e",    -- open / focus / close the tree
}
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
