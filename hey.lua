-- HEY Mail picker + Rex pane launcher.
--
-- Fetches Imbox, The Feed, Paper Trail, and Screener in parallel via `hey` CLI.
-- Quick-triages (Screener IN/OUT, Mark Read/Unread, Reply, Move, Trash) from
-- the Rex command palette, and opens single threads (`hey thread read | less -R`)
-- or full `hey tui` inside a Rex split pane. Zero external dependencies.

local M = {}

local cfg = {
  hey_bin = nil,
  pane_label = "HEY Mail",
  split_direction = "horizontal",
  split_side = "after",
  split_ratio = 0.55,
  limit = 25,
  key = "alt+cmd+h",
}

local function file_exists(path)
  if not path then return false end
  local f = io.open(path, "r")
  if f then f:close(); return true end
  return false
end

local function find_hey()
  if cfg.hey_bin and file_exists(cfg.hey_bin) then return cfg.hey_bin end
  local home = os.getenv("HOME") or ""
  for _, p in ipairs({
    home .. "/.local/share/mise/shims/hey",
    "/opt/homebrew/bin/hey",
    "/usr/local/bin/hey",
    home .. "/.local/bin/hey",
  }) do
    if file_exists(p) then
      cfg.hey_bin = p
      return p
    end
  end
  return "hey"
end

local function exec_hey(args)
  local argv = { find_hey() }
  for _, a in ipairs(args) do argv[#argv + 1] = tostring(a) end
  return rex.exec(argv, { timeout = 20 })
end

local function start_hey(args)
  local argv = { find_hey() }
  for _, a in ipairs(args) do argv[#argv + 1] = tostring(a) end
  return rex.exec.start(argv, { timeout = 20 })
end

local function decode_hey(res)
  if not res then return nil, "Failed to run hey CLI" end
  if res.code == 3 then return nil, "NOT_LOGGED_IN" end
  local body = res.stdout or ""
  if body == "" then
    local err = (res.stderr or ""):gsub("%s+$", "")
    if not res.ok then
      if err:find("Not logged in") or err:find("not logged in") then
        return nil, "NOT_LOGGED_IN"
      end
      return nil, (err ~= "" and err or ("hey exited " .. tostring(res.code)))
    end
    return {}, nil
  end
  local parsed, derr = rex.json.decode(body)
  if not parsed then
    if not res.ok then return nil, (res.stderr or body):gsub("%s+$", "") end
    return nil, "JSON decode error: " .. tostring(derr)
  end
  if parsed.ok == false then
    local msg = parsed.error or parsed.summary or "HEY CLI error"
    if type(msg) == "table" then msg = msg.message or msg.code or "HEY CLI error" end
    if tostring(msg):find("Not logged in") or tostring(msg):find("auth") then
      return nil, "NOT_LOGGED_IN"
    end
    return nil, tostring(msg)
  end
  return parsed.data, nil
end

local function truncate(s, max_len)
  if type(s) ~= "string" then return "" end
  if #s <= max_len then return s end
  return s:sub(1, max_len - 1) .. "…"
end

local function indicator(n)
  return (n or 0) > 0 and ("● " .. tostring(n)) or "○ 0"
end

local function sender_of(p)
  if p.alternative_sender_name and p.alternative_sender_name ~= "" then
    return p.alternative_sender_name
  end
  if type(p.creator) == "table" then
    if p.creator.name and p.creator.name ~= "" then return p.creator.name end
    if p.creator.email_address and p.creator.email_address ~= "" then return p.creator.email_address end
  end
  return "Unknown"
end

local function short_date(iso)
  return (type(iso) == "string" and #iso >= 10) and iso:sub(6, 10) or ""
end

local function open_pane(label, shell_cmd)
  local res = rex.session.new_split{
    direction = cfg.split_direction,
    side = cfg.split_side,
    ratio = cfg.split_ratio,
    focus = true,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = {
        command = { "/bin/sh", "-lc", shell_cmd },
      },
    },
  }
  if res and res.block_ids and res.block_ids[1] then
    rex.session.set_block_label{ block_id = res.block_ids[1], label = label }
  end
end

local function open_thread_pane(topic_id, label)
  open_pane(
    label or cfg.pane_label,
    string.format(
      'CLICOLOR_FORCE=1 FORCE_COLOR=1 hey thread read %s --styled | less -R',
      tostring(topic_id)
    )
  )
end

local function open_tui_pane()
  open_pane(cfg.pane_label, "exec hey tui")
end

local function handle_error(err)
  if err == "NOT_LOGGED_IN" then
    local choice = rex.ui.pick{
      title = "HEY Login",
      placeholder = "Not signed in to HEY CLI",
      items = {
        { id = "login", title = "Sign in (`hey auth login`)", icon = "terminal" },
        { id = "cancel", title = "Cancel" },
      },
    }
    if choice == "login" then
      open_pane("HEY Login", "hey auth login")
    end
    return
  end
  rex.ui.pick{
    title = "HEY Error",
    items = { { id = "ok", title = tostring(err) } },
  }
end

local function fetch_overview()
  local lim = tostring(cfg.limit)
  local h_imbox = start_hey({ "box", "view", "imbox", "--limit", lim, "--json" })
  local h_feed = start_hey({ "box", "view", "feed", "--limit", lim, "--json" })
  local h_trail = start_hey({ "box", "view", "papertrail", "--limit", lim, "--json" })
  local h_screen = start_hey({ "screener", "list", "--json" })

  local d_imbox, e1 = decode_hey(h_imbox and h_imbox:wait(20))
  if e1 then return nil, e1 end
  local d_feed, e2 = decode_hey(h_feed and h_feed:wait(20))
  if e2 then return nil, e2 end
  local d_trail, e3 = decode_hey(h_trail and h_trail:wait(20))
  if e3 then return nil, e3 end
  local d_screen, e4 = decode_hey(h_screen and h_screen:wait(20))
  if e4 then return nil, e4 end

  local function parse_box(data, box_label)
    local postings = (type(data) == "table" and type(data.postings) == "table") and data.postings or {}
    local items, unread = {}, 0
    for _, p in ipairs(postings) do
      local is_seen = (p.seen == true)
      if not is_seen then unread = unread + 1 end
      items[#items + 1] = {
        box = box_label,
        box_item_id = p.id,
        topic_id = p.topic_id,
        seen = is_seen,
        subject = (p.name and p.name ~= "") and p.name or "(No subject)",
        summary = p.summary or "",
        sender = sender_of(p),
        date = short_date(p.created_at),
      }
    end
    return { items = items, unread = unread }
  end

  local screener_items = {}
  if type(d_screen) == "table" then
    for _, c in ipairs(d_screen) do
      local who = (c.name and c.name ~= "") and c.name or (c.email_address or "Unknown")
      screener_items[#screener_items + 1] = {
        clearance_id = c.id,
        topic_id = c.topic_id,
        box = "Screener",
        subject = (c.subject and c.subject ~= "") and c.subject or "(No subject)",
        sender = who .. (c.email_address and (" <" .. c.email_address .. ">") or ""),
        email = c.email_address or "",
        name = who,
      }
    end
  end

  return {
    imbox = parse_box(d_imbox, "Imbox"),
    feed = parse_box(d_feed, "The Feed"),
    papertrail = parse_box(d_trail, "Paper Trail"),
    screener = { items = screener_items, unread = #screener_items },
  }, nil
end

local function thread_flow(item)
  while true do
    local actions = {}
    if item.topic_id then
      actions[#actions + 1] = {
        id = "open",
        title = "Read in Rex Pane",
        subtitle = item.sender .. " — " .. item.subject,
        icon = "terminal",
        detail = item.box,
      }
    end
    if item.box_item_id then
      actions[#actions + 1] = {
        id = "toggle_seen",
        title = item.seen and "Mark as Unread" or "Mark as Read",
        icon = "star",
      }
    end
    if item.topic_id then
      actions[#actions + 1] = { id = "reply", title = "Reply…", icon = "plus" }
    end
    if item.box_item_id then
      actions[#actions + 1] = { id = "move", title = "Move to Box…", icon = "folder" }
      actions[#actions + 1] = { id = "trash", title = "Move to Trash", icon = "document" }
    end
    actions[#actions + 1] = { id = "back", title = "← Back" }

    local act = rex.ui.pick{
      title = (item.seen and "○ " or "● ") .. (item.box or "Thread"),
      placeholder = truncate(item.subject, 44),
      items = actions,
    }
    if not act or act == "back" then return "back" end

    if act == "open" then
      open_thread_pane(item.topic_id, truncate(item.subject, 28))
      return "opened"
    elseif act == "toggle_seen" then
      local verb = item.seen and "unseen" or "seen"
      local _, err = decode_hey(exec_hey({ verb, tostring(item.box_item_id), "--json" }))
      if err then handle_error(err) else item.seen = not item.seen end
    elseif act == "reply" then
      local msg = rex.ui.input{
        title = "Reply",
        placeholder = "Reply to " .. truncate(item.sender, 30) .. "…",
        confirm = "Send Reply",
      }
      if msg and msg ~= "" then
        local _, err = decode_hey(exec_hey({ "reply", tostring(item.topic_id), "-m", msg, "--json" }))
        if err then handle_error(err) else return "back" end
      end
    elseif act == "move" then
      local dest = rex.ui.pick{
        title = "Move",
        placeholder = truncate(item.subject, 40),
        items = {
          { id = "imbox", title = "Imbox", icon = "star" },
          { id = "feed", title = "The Feed", icon = "globe" },
          { id = "papertrail", title = "Paper Trail", icon = "document" },
          { id = "setaside", title = "Set Aside", icon = "clock" },
          { id = "replylater", title = "Reply Later", icon = "clock" },
        },
      }
      if dest then
        local _, err = decode_hey(exec_hey({ "move", tostring(item.box_item_id), "--to", dest, "--json" }))
        if err then handle_error(err) else return "back" end
      end
    elseif act == "trash" then
      local confirm = rex.ui.pick{
        title = "Trash?",
        placeholder = truncate(item.subject, 40),
        items = {
          { id = "yes", title = "Yes, Move to Trash", subtitle = item.subject },
          { id = "no", title = "Cancel" },
        },
      }
      if confirm == "yes" then
        local _, err = decode_hey(exec_hey({ "trash", tostring(item.box_item_id), "--json" }))
        if err then handle_error(err) else return "back" end
      end
    end
  end
end

local function screener_item_flow(item)
  local items = {}
  if item.topic_id then
    items[#items + 1] = { id = "open", title = "Read in Rex Pane", subtitle = item.subject, icon = "terminal", detail = "Preview" }
  end
  items[#items + 1] = { id = "approve_imbox", title = "Screen IN → Imbox", subtitle = item.sender, icon = "star", detail = "✓ Imbox" }
  items[#items + 1] = { id = "approve_feed", title = "Screen IN → The Feed", subtitle = item.sender, icon = "globe", detail = "✓ Feed" }
  items[#items + 1] = { id = "approve_trail", title = "Screen IN → Paper Trail", subtitle = item.sender, icon = "document", detail = "✓ Trail" }
  items[#items + 1] = { id = "deny", title = "Screen OUT (Deny)", subtitle = item.sender, icon = "person", detail = "✕ Out" }
  items[#items + 1] = { id = "spam", title = "Screen OUT + Spam", subtitle = item.sender, icon = "tag", detail = "✕ Spam" }
  items[#items + 1] = { id = "back", title = "← Back" }

  local act = rex.ui.pick{
    title = "Screener",
    placeholder = truncate(item.name .. " — " .. item.subject, 44),
    items = items,
  }
  if not act or act == "back" then return "back" end
  if act == "open" then
    open_thread_pane(item.topic_id, "Screener: " .. truncate(item.name, 20))
    return "opened"
  end

  local cid = tostring(item.clearance_id)
  local args
  if act == "approve_imbox" then args = { "screener", "approve", cid, "--json" }
  elseif act == "approve_feed" then args = { "screener", "approve", cid, "--box", "The Feed", "--json" }
  elseif act == "approve_trail" then args = { "screener", "approve", cid, "--box", "Paper Trail", "--json" }
  elseif act == "deny" then args = { "screener", "deny", cid, "--json" }
  elseif act == "spam" then args = { "screener", "deny", cid, "--spam", "--json" }
  end

  local _, err = decode_hey(exec_hey(args))
  if err then handle_error(err); return "back" end
  return "decided"
end

local function screener_flow(list)
  if not list then
    local data, err = decode_hey(exec_hey({ "screener", "list", "--json" }))
    if err then handle_error(err); return "back" end
    list = {}
    if type(data) == "table" then
      for _, c in ipairs(data) do
        local who = (c.name and c.name ~= "") and c.name or (c.email_address or "Unknown")
        list[#list + 1] = {
          clearance_id = c.id,
          topic_id = c.topic_id,
          box = "Screener",
          subject = (c.subject and c.subject ~= "") and c.subject or "(No subject)",
          sender = who .. (c.email_address and (" <" .. c.email_address .. ">") or ""),
          email = c.email_address or "",
          name = who,
        }
      end
    end
  end

  while true do
    if #list == 0 then return "back" end
    local items, by_id = {}, {}
    for i, s in ipairs(list) do
      local key = "scr:" .. tostring(i)
      by_id[key] = { index = i, item = s }
      items[#items + 1] = {
        id = key,
        title = "● " .. s.name,
        subtitle = s.subject .. (s.email ~= "" and ("  ·  " .. s.email) or ""),
        icon = "person",
        detail = "Screener",
      }
    end
    local picked = rex.ui.pick{
      title = "Screener (" .. tostring(#list) .. ")",
      placeholder = "Filter senders…",
      items = items,
    }
    if not picked or not by_id[picked] then return "back" end
    local entry = by_id[picked]
    local outcome = screener_item_flow(entry.item)
    if outcome == "opened" then return "opened" end
    if outcome == "decided" then table.remove(list, entry.index) end
  end
end

local function box_flow(box_data, label)
  while true do
    local ordered, unread = {}, 0
    for _, m in ipairs(box_data.items) do
      if not m.seen then unread = unread + 1; ordered[#ordered + 1] = m end
    end
    for _, m in ipairs(box_data.items) do
      if m.seen then ordered[#ordered + 1] = m end
    end
    box_data.unread = unread
    if #ordered == 0 then return "back" end

    local items, by_id = {}, {}
    for i, m in ipairs(ordered) do
      local key = "msg:" .. tostring(i)
      by_id[key] = m
      items[#items + 1] = {
        id = key,
        title = (m.seen and "○ " or "● ") .. m.subject,
        subtitle = m.sender .. (m.summary ~= "" and (" — " .. m.summary) or ""),
        detail = m.date,
      }
    end
    local picked = rex.ui.pick{
      title = label .. " (" .. tostring(unread) .. ")",
      placeholder = "Filter " .. label .. "…",
      items = items,
    }
    if not picked or not by_id[picked] then return "back" end
    if thread_flow(by_id[picked]) == "opened" then return "opened" end
  end
end

local function main_picker()
  local ov, err = fetch_overview()
  if err then handle_error(err); return end

  while true do
    ov.screener.unread = #ov.screener.items
    for _, box_data in ipairs({ ov.imbox, ov.feed, ov.papertrail }) do
      local n = 0
      for _, m in ipairs(box_data.items) do if not m.seen then n = n + 1 end end
      box_data.unread = n
    end

    local summary = string.format(
      "Imbox %d · Feed %d · Trail %d · Screener %d",
      ov.imbox.unread, ov.feed.unread, ov.papertrail.unread, ov.screener.unread
    )

    local items = {
      { id = "act:tui", title = "Open HEY TUI in Rex Pane", subtitle = "Full reader, compose, search & triage", icon = "terminal", detail = "hey tui" },
      { id = "box:screener", title = "Screener", subtitle = "Approve or deny waiting senders", icon = "person", detail = indicator(ov.screener.unread) .. " waiting" },
      { id = "box:imbox", title = "Imbox", subtitle = "Important & personal mail", icon = "star", detail = indicator(ov.imbox.unread) .. " unread" },
      { id = "box:feed", title = "The Feed", subtitle = "Newsletters & updates", icon = "globe", detail = indicator(ov.feed.unread) .. " unread" },
      { id = "box:papertrail", title = "Paper Trail", subtitle = "Receipts & confirmations", icon = "document", detail = indicator(ov.papertrail.unread) .. " unread" },
    }
    local by_id, idx = {}, 0

    for si, s in ipairs(ov.screener.items) do
      idx = idx + 1
      local key = "new_scr:" .. tostring(idx)
      by_id[key] = { kind = "screener", index = si, item = s }
      items[#items + 1] = {
        id = key,
        title = "● [Screen] " .. s.name .. " — " .. s.subject,
        subtitle = s.email,
        icon = "person",
        detail = "Screener",
      }
    end

    local function add_unread(box_data, icon)
      for _, m in ipairs(box_data.items) do
        if not m.seen then
          idx = idx + 1
          local key = "new_msg:" .. tostring(idx)
          by_id[key] = { kind = "thread", item = m }
          items[#items + 1] = {
            id = key,
            title = "● " .. m.subject,
            subtitle = m.sender .. (m.summary ~= "" and (" — " .. m.summary) or ""),
            icon = icon,
            detail = m.box .. (m.date ~= "" and (" · " .. m.date) or ""),
          }
        end
      end
    end

    add_unread(ov.imbox, "star")
    add_unread(ov.feed, "globe")
    add_unread(ov.papertrail, "document")

    local choice = rex.ui.pick{
      title = "HEY",
      placeholder = summary,
      items = items,
    }
    if not choice then return end

    local outcome
    if choice == "act:tui" then
      open_tui_pane()
      return
    elseif choice == "box:screener" then
      outcome = screener_flow(ov.screener.items)
    elseif choice == "box:imbox" then
      outcome = box_flow(ov.imbox, "Imbox")
    elseif choice == "box:feed" then
      outcome = box_flow(ov.feed, "The Feed")
    elseif choice == "box:papertrail" then
      outcome = box_flow(ov.papertrail, "Paper Trail")
    elseif by_id[choice] then
      local entry = by_id[choice]
      if entry.kind == "screener" then
        outcome = screener_item_flow(entry.item)
        if outcome == "decided" then table.remove(ov.screener.items, entry.index) end
      else
        outcome = thread_flow(entry.item)
      end
    end
    if outcome == "opened" then return end
  end
end

function M.setup(opts)
  if type(opts) == "table" then
    for k, v in pairs(opts) do cfg[k] = v end
  end

  rex.action{
    name = "hey_open",
    title = "HEY: Mail Picker",
    run = function() main_picker() end,
  }
  rex.action{
    name = "hey_screener",
    title = "HEY: Screener",
    run = function() screener_flow(nil) end,
  }
  rex.action{
    name = "hey_tui",
    title = "HEY: Open TUI Pane",
    run = function() open_tui_pane() end,
  }

  if cfg.key and cfg.key ~= false then
    rex.bind(cfg.key, "hey_open")
  end
end

return M
