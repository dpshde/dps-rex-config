-- Skills grid for Rex.
--
-- The list and the prompts live here. Every file change goes through
-- skills-manager.js via rex.exec. Each agent row is on or off: on points
-- at the source skill, off removes that link. When the agent's skills path
-- is one link to the whole source, turning one skill off becomes a directory
-- of per-skill links. A real copy is replaced only after a yes. The source
-- is never deleted that way. Delete moves a source skill into .trash, and
-- only after the picker confirms.

local M = {}

local BUN = "/Users/dps/.bun/bin/bun"
local TERMINAL = "com.superlogical.terminal.shell"

local function scriptPath()
  local source = debug.getinfo(1, "S").source
  if source:sub(1, 1) == "@" then source = source:sub(2) end
  return (source:gsub("skills%.lua$", "skills-manager.js"))
end

local function trim(value)
  if type(value) ~= "string" then return "" end
  return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function truncate(value, maxLen)
  if type(value) ~= "string" then return "" end
  if #value <= maxLen then return value end
  return value:sub(1, maxLen - 1) .. "…"
end

function M.word(state)
  if state == "link" then return "linked" end
  if state == "absent" then return "not here" end
  if state == "copy" then return "its own copy" end
  if state == "drift" then return "drifted" end
  if state == "local" then return "only here" end
  if state == "broken" then return "broken" end
  if state == "other" then return "points elsewhere" end
  return "not here"
end

function M.cellState(skill, agentId)
  local cell = skill.cells[agentId]
  if type(cell) == "table" and type(cell.state) == "string" then return cell.state end
  return "absent"
end

function M.flip(state, mode, inSource)
  if state == "link" and mode == "folder" then return "confirm-off" end
  if state == "link" then return "off" end
  if state == "absent" then
    if inSource then return "on" end
    return "no-source"
  end
  if state == "copy" or state == "drift" then return "ask-replace" end
  if state == "local" then return "only-here" end
  if state == "broken" or state == "other" then
    if inSource then return "ask-fix" end
    return "ask-remove"
  end
  return "no-source"
end

function M.agentRows(skill, agents)
  local rows = {}
  for _, agent in ipairs(agents) do
    rows[#rows + 1] = {
      id = agent.id,
      title = agent.label,
      subtitle = M.word(M.cellState(skill, agent.id)),
    }
  end
  return rows
end

function M.subtitle(skill, agents)
  local parts = {}
  for _, agent in ipairs(agents) do
    parts[#parts + 1] = agent.label .. " " .. M.word(M.cellState(skill, agent.id))
  end
  return table.concat(parts, "  ")
end

function M.gridTitle()
  return "Skills"
end

function M.gridPlaceholder(agents)
  local shared = {}
  for _, agent in ipairs(agents) do
    if agent.mode == "folder" then
      shared[#shared + 1] = agent.label
    end
  end
  if #shared == 0 then return "Filter skills" end
  if #shared == 1 then
    return "Filter skills · " .. shared[1] .. " uses whole source"
  end
  local last = table.remove(shared)
  return "Filter skills · " .. table.concat(shared, ", ") .. " & " .. last .. " use whole source"
end

function M.fileChoices(skill, agents, verb)
  local choices = {}
  if skill.inSource and type(skill.file) == "string" and skill.file ~= "" then
    choices[#choices + 1] = { id = skill.file, title = verb .. " source" }
  end
  for _, agent in ipairs(agents) do
    local cell = skill.cells[agent.id]
    if type(cell) == "table" and type(cell.file) == "string" and cell.file ~= "" and cell.state ~= "link" and cell.state ~= "absent" then
      choices[#choices + 1] = {
        id = cell.file,
        title = verb .. " " .. agent.label .. " " .. M.word(cell.state),
      }
    end
  end
  return choices
end

local function runScript(args)
  local argv = { BUN, scriptPath() }
  for i = 1, #args do
    argv[#argv + 1] = args[i]
  end
  local result, err = rex.exec(argv)
  if result == nil then return nil, err or "the skills script did not start" end
  if not result.ok then
    local message = trim(result.stderr)
    if message == "" then message = trim(result.stdout) end
    if message == "" then message = "skills script exited " .. tostring(result.code) end
    return nil, message
  end
  return result
end

local function loadStatus()
  local result, err = runScript({ "status" })
  if result == nil then return nil, err end
  local decoded, why = rex.json.decode(result.stdout)
  if decoded == nil then return nil, why or "status was not JSON" end
  return decoded
end

local function note(message)
  rex.ui.pick{
    title = "Skills",
    items = { { id = "ok", title = message } },
  }
end

local function skillByName(report, name)
  for _, skill in ipairs(report.skills) do
    if skill.name == name then return skill end
  end
  return nil
end

local function focusOpened(ctx, created)
  local blockId = created.block_ids and created.block_ids[1]
  if blockId ~= nil then
    rex.session.focus_block{ block_id = blockId }
  elseif created.window_id ~= nil then
    rex.session.focus_window{ window_id = created.window_id }
  end
  if ctx == nil or ctx.client_id == nil or ctx.session_id == nil or created.window_id == nil then
    return
  end
  pcall(rex.client.queue, "session.select", {
    session_id = ctx.session_id,
    window_id = created.window_id,
  })
end

local function openFile(ctx, file, label, readOnly)
  local command = { "nvim" }
  if readOnly then command[#command + 1] = "-R" end
  command[#command + 1] = file
  local dir = file:match("^(.*)/") or nil
  local layout = rex.layout.block{
    flavor = TERMINAL,
    label = label,
    options = {
      command = command,
      cwd = dir,
      interactive = true,
    },
  }
  local created, err
  if ctx ~= nil and ctx.block_id ~= nil then
    created, err = rex.session.new_split{
      anchor_id = ctx.block_id,
      direction = "horizontal",
      side = "after",
      ratio = 0.5,
      focus = true,
      layout = layout,
    }
  else
    created, err = rex.session.new_window{
      window_label = label,
      focus = true,
      layout = layout,
    }
  end
  if created == nil then return nil, err or "could not open a pane" end
  focusOpened(ctx, created)
  return created
end

local function agentById(agents, id)
  for _, agent in ipairs(agents) do
    if agent.id == id then return agent end
  end
  return nil
end

local function mutate(args)
  local result, err = runScript(args)
  if result == nil then
    note(err)
    return false
  end
  return true
end

local function turn(skill, agent)
  local kind = M.flip(M.cellState(skill, agent.id), agent.mode, skill.inSource)
  if kind == "confirm-off" then
    local answer = rex.ui.pick{
      title = "Turn off?",
      placeholder = truncate(skill.name .. " for " .. agent.label, 44),
      items = {
        { id = "keep", title = "Leave " .. skill.name .. " on" },
        {
          id = "off",
          title = "Turn " .. skill.name .. " off",
          subtitle = agent.label .. " points at the whole source. This turns that into per-skill links and leaves " .. skill.name .. " out. The source stays.",
        },
      },
    }
    if answer ~= "off" then return end
    mutate({ "unjoin", agent.id, skill.name })
    return
  end
  if kind == "off" then
    mutate({ "unjoin", agent.id, skill.name })
    return
  end
  if kind == "on" then
    mutate({ "join", agent.id, skill.name })
    return
  end
  if kind == "ask-replace" then
    local answer = rex.ui.pick{
      title = "Replace?",
      placeholder = truncate(agent.label .. " has its own " .. skill.name, 44),
      items = {
        { id = "leave", title = "Leave the copy" },
        {
          id = "replace",
          title = "Replace it with the source",
          subtitle = "The copy on " .. agent.label .. " is removed. The source stays.",
        },
      },
    }
    if answer ~= "replace" then return end
    mutate({ "replace", agent.id, skill.name, "--yes" })
    return
  end
  if kind == "only-here" then
    note(skill.name .. " exists only on " .. agent.label .. ". There is no source to point at.")
    return
  end
  if kind == "no-source" then
    note(skill.name .. " is not in the source, so " .. agent.label .. " cannot point at it.")
    return
  end
  local items = { { id = "leave", title = "Leave it" } }
  if kind == "ask-fix" then
    items[#items + 1] = { id = "fix", title = "Point " .. agent.label .. " at the source" }
  end
  items[#items + 1] = {
    id = "remove",
    title = "Remove the link",
    subtitle = "The source stays. Whatever this link points at stays too.",
  }
  local answer = rex.ui.pick{
    title = agent.label,
    placeholder = M.word(M.cellState(skill, agent.id)),
    items = items,
  }
  if answer == "remove" then mutate({ "unjoin", agent.id, skill.name }) end
  if answer == "fix" then
    if mutate({ "unjoin", agent.id, skill.name }) then
      mutate({ "join", agent.id, skill.name })
    end
  end
end

local function showAgents(skillName)
  while true do
    local report, err = loadStatus()
    if report == nil then
      note(err)
      return
    end
    local skill = skillByName(report, skillName)
    if skill == nil then
      note(skillName .. " is no longer in the list")
      return
    end
    local agentId = rex.ui.pick{
      title = "Agents",
      placeholder = truncate(skill.name, 44),
      items = M.agentRows(skill, report.agents),
    }
    if agentId == nil then return end
    local agent = agentById(report.agents, agentId)
    if agent == nil then return end
    turn(skill, agent)
  end
end

local function openSkill(ctx, report, skill, verb, readOnly)
  local choices = M.fileChoices(skill, report.agents, verb)
  if #choices == 0 then
    note(skill.name .. " has no SKILL.md to open")
    return
  end
  local file = choices[1].id
  if #choices > 1 then
    file = rex.ui.pick{
      title = verb,
      placeholder = truncate(skill.name, 44),
      items = choices,
    }
    if file == nil then return end
  end
  local opened, err = openFile(ctx, file, skill.name, readOnly)
  if opened == nil then note(err) end
end

local function copySkill(report, skill)
  local choices = M.fileChoices(skill, report.agents, "Copy")
  if #choices == 0 then
    note(skill.name .. " has no SKILL.md to copy")
    return
  end
  local file = choices[1].id
  if #choices > 1 then
    file = rex.ui.pick{
      title = "Copy",
      placeholder = truncate(skill.name, 44),
      items = choices,
    }
    if file == nil then return end
  end
  local fh, ferr = io.open(file, "r")
  if not fh then
    note("Could not read " .. file .. ": " .. tostring(ferr))
    return
  end
  local content = fh:read("*a")
  fh:close()
  local res, err = rex.exec({ "pbcopy" }, { stdin = content })
  if res == nil or not res.ok then
    note("Could not copy to clipboard: " .. tostring(err or (res and res.stderr) or "pbcopy failed"))
    return false
  end
  return true
end

local function createNew()
  local name = rex.ui.input{
    title = "New skill",
    placeholder = "kebab-case name",
    confirm = "Create in the source",
  }
  if name == nil then return end
  mutate({ "new", trim(name) })
end

local function deleteSkill(skill)
  if not skill.inSource then
    note(skill.name .. " is not in the source. A copy stays until you move it.")
    return
  end
  local answer = rex.ui.pick{
    title = "Trash?",
    placeholder = truncate(skill.name, 44),
    items = {
      { id = "keep", title = "Keep " .. skill.name },
      { id = "trash", title = "Move " .. skill.name .. " to trash", subtitle = "Links to it are removed. Copies stay. The source folder is not deleted." },
    },
  }
  if answer ~= "trash" then return end
  mutate({ "delete", skill.name, "--yes" })
end

local function skillMenu(ctx, report, skill)
  local items = {
    { id = "view", title = "View", icon = "terminal" },
    { id = "edit", title = "Edit", icon = "code" },
    { id = "copy", title = "Copy to clipboard", icon = "document" },
    { id = "agents", title = "Agents…", icon = "person" },
  }
  if skill.inSource then
    items[#items + 1] = { id = "delete", title = "Move to trash…", icon = "folder" }
  end
  local action = rex.ui.pick{
    title = "Skill",
    placeholder = truncate(skill.name, 44),
    items = items,
  }
  if action == nil then return false end
  if action == "view" then openSkill(ctx, report, skill, "View", true) end
  if action == "edit" then openSkill(ctx, report, skill, "Edit", false) end
  if action == "copy" then return copySkill(report, skill) end
  if action == "agents" then showAgents(skill.name) end
  if action == "delete" then deleteSkill(skill) end
  return false
end

function M.open(ctx, args)
  args = args or {}
  while true do
    local report, err = loadStatus()
    if report == nil then
      note(err)
      return
    end
    if type(args.skill) == "string" and args.skill ~= "" then
      local skill = skillByName(report, args.skill)
      if skill == nil then
        note("no skill named " .. args.skill)
        return
      end
      skillMenu(ctx, report, skill)
      return
    end
    local items = { { id = "@new", title = "New skill", icon = "plus" } }
    for _, skill in ipairs(report.skills) do
      items[#items + 1] = {
        id = skill.name,
        title = skill.name,
        subtitle = M.subtitle(skill, report.agents),
      }
    end
    local picked = rex.ui.pick{
      title = M.gridTitle(),
      placeholder = M.gridPlaceholder(report.agents),
      items = items,
    }
    if picked == nil then return end
    if picked == "@new" then
      createNew()
    else
      local skill = skillByName(report, picked)
      if skill ~= nil and skillMenu(ctx, report, skill) then return end
    end
  end
end

function M.setup()
  rex.action{
    name = "skills",
    title = "Skills",
    description = "See which agents have each skill, then view, edit, turn it on or off, create, or trash it.",
    category = "Skills",
    keywords = "skill skills link claude codex pi grok agy antigravity",
    args = { skill = "string?" },
    run = function(ctx, args)
      return M.open(ctx, args)
    end,
  }
end

return M
