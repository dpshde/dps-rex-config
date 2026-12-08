-- The one list of coding agents: names, detection hints, install recipes, and
-- the shell prelude that installs one if missing and then execs it.
--
-- handoff.lua and spawn.lua both require this, so the list has a single owner
-- and a single test. Pure Lua: no rex calls here.

local M = {}

M.EXTRA_PATH = "$HOME/.local/share/mise/shims:$HOME/.local/bin:$HOME/.opencode/bin:/opt/homebrew/bin:/usr/local/bin"

M.AGENTS = {
  { cmd = "agy",          name = "Antigravity",  dirs = { ".gemini/antigravity-cli" },                    install = "curl -fsSL https://antigravity.google/install.sh | sh" },
  { cmd = "claude",       name = "Claude Code",  dirs = { ".claude" },                                    install = "curl -fsSL https://claude.ai/install.sh | bash" },
  { cmd = "codex",        name = "Codex",        dirs = { ".codex" },                                     install = "npm install -g @openai/codex" },
  { cmd = "gemini",       name = "Gemini CLI",   dirs = { ".gemini/settings.json", ".gemini/oauth_creds.json" }, install = "npm install -g @google/gemini-cli" },
  { cmd = "opencode",     name = "OpenCode",     dirs = { ".config/opencode", ".local/share/opencode" },  install = "curl -fsSL https://opencode.ai/install | bash" },
  { cmd = "pi",           name = "Pi",           dirs = { ".pi" },                                        install = "npm install -g @mariozechner/pi-coding-agent" },
  { cmd = "cursor-agent", name = "Cursor Agent", dirs = { ".cursor" },                                    install = "curl https://cursor.com/install -fsS | bash" },
  { cmd = "aider",        name = "Aider",        dirs = { ".aider.conf.yml", ".aider", ".aider-desk" },   install = "uv tool install aider-chat || pip install aider-chat" },
  { cmd = "amp",          name = "Amp",          dirs = { ".config/amp", ".local/share/amp" },            install = "curl -fsSL https://ampcode.com/install.sh | bash" },
  { cmd = "goose",        name = "Goose",        dirs = { ".config/goose" },                              install = "brew install block-goose-cli" },
  { cmd = "droid",        name = "Droid",        dirs = { ".factory" },                                   install = "curl -fsSL https://app.factory.ai/cli | sh" },
  { cmd = "copilot",      name = "Copilot",      dirs = { ".copilot" },                                   install = "npm install -g @github/copilot" },
  { cmd = "grok",         name = "Grok",         dirs = { ".grok" },                                      install = "npm install -g @vibe-kit/grok-cli" },
}

M.KNOWN_NAMES = {
  kiro = "Kiro", cline = "Cline", qwen = "Qwen Code",
  kimi = "Kimi", crush = "Crush", agent = "Agent",
}
for _, a in ipairs(M.AGENTS) do M.KNOWN_NAMES[a.cmd] = a.name end

function M.baseName(name)
  if type(name) ~= "string" then return "" end
  return (name:gsub("^%-", ""):match("([^/]+)$") or name):lower()
end

function M.agentLabel(a)
  return a.name:lower():find(a.cmd, 1, true) and a.name or (a.name .. " (" .. a.cmd .. ")")
end

function M.shellQuote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

function M.installAndExecCommand(a)
  local exec_line = "exec " .. M.shellQuote(a.cmd)
  if not a.install or a.install == "" then return exec_line end
  local qcmd = M.shellQuote(a.cmd)
  local qmsg = M.shellQuote("Installing " .. M.agentLabel(a) .. "...\n")
  return table.concat({
    "if ! command -v " .. qcmd .. " >/dev/null 2>&1; then",
    "  printf '%s' " .. qmsg,
    "  " .. a.install .. " || exit 1",
    '  export PATH="' .. M.EXTRA_PATH .. ':$PATH"',
    "fi",
    exec_line,
  }, "\n")
end

function M.pathFromPwd(pwd)
  if type(pwd) ~= "string" or pwd == "" then return nil end
  if pwd:sub(1, 7) ~= "file://" then return pwd end
  local rest = pwd:sub(8)
  if rest:sub(1, 1) ~= "/" then rest = rest:match("^[^/]*(/.*)$") or rest end
  rest = rest:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end)
  return rest ~= "" and rest or nil
end

function M.shortenPath(path, home)
  if type(path) ~= "string" or path == "" then return "" end
  if type(home) == "string" and home ~= "" then
    if path == home then return "~" end
    local prefix = home:sub(-1) == "/" and home or (home .. "/")
    if path:sub(1, #prefix) == prefix then return "~/" .. path:sub(#prefix + 1) end
  end
  return path
end

return M
