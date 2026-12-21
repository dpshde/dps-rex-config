# dps-rex-config

Rex config and the scripts it loads. `~/.config/rex` on this Mac points at this checkout.

`frex.lua` is not here. The frex installer writes it, and `init.lua` loads it.

## Scripts

- `atuin-threads.lua` resumes a captured Atuin thread from the command palette. Option+Cmd+T, or **Resume thread…**. The first load runs `/bin/zsh` as a login shell once, to find `atuin` on `PATH`. Showing the new tab needs Remote Control turned on in Rex.
- `skills.lua` and `skills-manager.js` show which agents have which skills and link them to one source folder. Command palette: **Skills**.
- `hey.lua` shows live unread counts across Imbox, The Feed, Paper Trail, and Screener, lets you screen in/out and triage from the command palette, and opens single threads (`hey thread read | less -R`) or `hey tui` in a Rex pane. Option+Cmd+H, or **HEY: Mail Picker**.
- `handoff.lua` captures the focused pane's live scrollback (`format` + `blob_read`) and bracketed-pastes it into another running agent pane or a freshly spawned agent split without auto-submitting. Shows only agents you've used by default, with a **List all agents…** view that auto-installs missing agents on first pick. Option+Cmd+A, or **Handoff Pane to Agent…**.
- `spawn.lua` opens a new session on the focused computer and asks which agent to run — AGY, Claude, or Grok — starting a fresh thread in the focused pane's directory, then jumps to it. Option+Cmd+N, or **Spawn Agent…**.
- `agents.lua` is the shared agent list — names, detection hints, install recipes, and the install-then-exec prelude — behind `handoff.lua` and `spawn.lua`. Edit it once, not twice.
- `interleaf.lua` toggles the focused pane in-place between raw `.leaf` editing and pretty `interleaf` TUI view (`Option+Cmd+L`, using `detach_block`/`move_block` so editors stay alive and `interleaf` refreshes with `R`), pulls offline BSB passages via `interleaf passage --json`, and registers `resume.trust.interleaf`. Option+Cmd+L, or **Interleaf: Toggle Raw / Pretty** / **Interleaf: Pull Scripture Passage…**.

## Tasks (mise)

```sh
mise run link    # symlink config + plugins into ~/.config/rex
mise run sync    # git pull --ff-only, refresh links, check & reload Rex
mise run reload  # rex config check && rex config reload
mise run test    # run Lua and JS test suites
```

Reload with `rex config reload` after a change.

## Test

```sh
lua atuin-threads.test.lua
lua skills.test.lua
lua handoff.test.lua
lua spawn.test.lua
lua agents.test.lua
lua interleaf.test.lua
bun test skills-manager.test.js
```

The Lua tests run in ordinary Lua. Rex ships a smaller Lua, so open each palette action once after installing.
