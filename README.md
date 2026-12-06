# rex-atuin-threads

A Rex command palette for resuming threads Atuin has captured from coding agents.

## Install

Copy `atuin-threads.lua` into the Rex config directory (`~/.config/rex` on macOS and Linux). Add this to `init.lua`:

```lua
require("atuin-threads").setup{
  -- key = "alt+cmd+t",   -- set false to leave it unbound
  -- scope = "global",    -- global (every synced machine), host, or workspace
  -- limit = 200,
  -- place = "window",    -- window or split
}
```

Reload the Rex config. The first load runs `/bin/zsh` as a login shell, once, to find `atuin` on `PATH`. That is how a Mac with mise is set up. If `zsh` is not installed, the picker cannot find Atuin.

Requires a Rex that provides custom actions and `rex.ui.pick`, and an Atuin that provides `atuin threads`.

Option+Cmd+T lists the agents that have threads, then the threads for the one you pick, and opens the thread in that agent. `atuin sync` is what brings other machines into that list. A thread from another machine shows the start of its Atuin host id. This machine's threads do not. `scope = "host"` keeps the list to this machine.

The command palette also has:

- **Continue thread in…** opens the thread in another agent that is installed here.
- **Fork thread…** opens a new session of the same agent with the same history.
- **Search threads…** searches the text of captured threads, then opens the one you pick.

Showing the new tab needs Remote Control turned on in Rex.

## Test

```sh
lua atuin-threads.test.lua
```

That checks the logic in ordinary Lua. Rex ships a smaller Lua, so open **Resume thread…** once in Rex after installing. That is the check that the palette path actually runs.
