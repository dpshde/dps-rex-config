# dps-rex-config

Rex config and the scripts it loads. `~/.config/rex` on this Mac points at this checkout.

`frex.lua` is not here. The frex installer writes it, and `init.lua` loads it.

## Scripts

- `atuin-threads.lua` resumes a captured Atuin thread from the command palette. Option+Cmd+T, or **Resume thread…**. The first load runs `/bin/zsh` as a login shell once, to find `atuin` on `PATH`. Showing the new tab needs Remote Control turned on in Rex.
- `skills.lua` and `skills-manager.js` show which agents have which skills and link them to one source folder. Command palette: **Skills**.

Reload with `rex config reload` after a change.

## Test

```sh
lua atuin-threads.test.lua
lua skills.test.lua
bun test skills-manager.test.js
```

The Lua tests run in ordinary Lua. Rex ships a smaller Lua, so open each palette action once after installing.
