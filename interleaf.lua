-- Interleaf for Rex: focus or open a `leaf` study pane and pull offline BSB
-- passages from the command palette. Zero external dependencies; delegates
-- all .leaf and Scripture work to the `leaf` CLI binary.

local M = {}

local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"
local EXTRA_PATH = "$HOME/.local/share/mise/shims:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"

local cfg = {
  bin = nil,
  file = nil,
  remote = false,
  pane_label = "Interleaf",
  split_direction = "horizontal",
  split_side = "after",
  split_ratio = 0.5,
  key = "alt+cmd+l",
  passage_key = nil,
  resume = true,
  resume_dir = nil,
}

local function trim(s)
  if type(s) ~= "string" then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function file_exists(path)
  if type(path) ~= "string" or path == "" then return false end
  local f = io.open(path, "r")
  if f then f:close(); return true end
  return false
end

function M.findLeaf(explicit_bin, home, exists_fn)
  local check = exists_fn or file_exists
  if type(explicit_bin) == "string" and explicit_bin ~= "" then
    return explicit_bin
  end
  local h = home or os.getenv("HOME") or ""
  local candidates = {
    h .. "/.local/share/mise/shims/leaf",
    h .. "/.local/bin/leaf",
    "/opt/homebrew/bin/leaf",
    "/usr/local/bin/leaf",
  }
  for _, p in ipairs(candidates) do
    if check(p) then return p end
  end
  return "leaf"
end

function M.pathFromPwd(pwd)
  if type(pwd) ~= "string" or pwd == "" then return nil end
  if pwd:sub(1, 7) ~= "file://" then return pwd end
  local rest = pwd:sub(8)
  if rest:sub(1, 1) ~= "/" then
    rest = rest:match("^[^/]*(/.*)$") or rest
  end
  rest = rest:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end)
  return rest ~= "" and rest or nil
end

function M.buildOpenArgv(bin, opts)
  opts = opts or {}
  local argv = { bin }
  if opts.remote then
    argv[#argv + 1] = "--remote"
  elseif type(opts.file) == "string" and opts.file ~= "" then
    argv[#argv + 1] = "-f"
    argv[#argv + 1] = opts.file
  end
  local passage = trim(opts.passage)
  if passage ~= "" then
    argv[#argv + 1] = passage
  end
  return argv
end

-- Wraps a `leaf` invocation for remote hosts whose bare Rex server PATH may
-- omit ~/.local/share/mise/shims or ~/.local/bin. Arguments pass verbatim via "$@".
function M.buildRemoteLeafArgv(subargs)
  local argv = {
    "/bin/sh",
    "-lc",
    'export PATH="' .. EXTRA_PATH .. ':$PATH"; exec leaf "$@"',
    "leaf",
  }
  for _, a in ipairs(subargs or {}) do
    argv[#argv + 1] = a
  end
  return argv
end

function M.buildPassageArgv(bin, ref)
  return { bin, "passage", trim(ref), "--json" }
end

function M.formatPassage(doc)
  if type(doc) ~= "table" or type(doc.verses) ~= "table" or #doc.verses == 0 then
    return nil, "no verses returned"
  end
  local label = trim(doc.label)
  if label == "" then label = trim(doc.ref) end
  local tr = trim(doc.translation)
  local plain
  if #doc.verses == 1 then
    plain = trim(doc.verses[1].Text or doc.verses[1].text or "")
  else
    local cross = doc.startChapter ~= nil and doc.endChapter ~= nil
      and doc.startChapter ~= doc.endChapter
    local parts = {}
    for _, v in ipairs(doc.verses) do
      local txt = trim(v.Text or v.text or "")
      local num = v.Num or v.num or ""
      if cross then
        local ch = v.Chapter or v.chapter or ""
        parts[#parts + 1] = "[" .. tostring(ch) .. ":" .. tostring(num) .. "] " .. txt
      else
        parts[#parts + 1] = "[" .. tostring(num) .. "] " .. txt
      end
    end
    plain = table.concat(parts, " ")
  end
  local suffix = tr ~= "" and (label .. " (" .. tr .. ")") or label
  local cited = plain .. " — " .. suffix
  return {
    ref = trim(doc.ref),
    label = label,
    translation = tr,
    plain = plain,
    cited = cited,
  }
end

function M.findPlacedBlock(list_result, label)
  if type(list_result) ~= "table" or type(list_result.blocks) ~= "table" then
    return nil
  end
  for _, b in ipairs(list_result.blocks) do
    if b.placement == "placed" and b.label == label and type(b.block_id) == "string" then
      return b
    end
  end
  return nil
end

function M.buildResumeRule(opts)
  opts = opts or {}
  local rule = {
    command = { "leaf" },
    flags = {
      ["-f"] = { "keep", values = 1 },
      ["--file"] = { "keep", values = 1 },
      ["--remote"] = "keep",
    },
  }
  if type(opts.resume_dir) == "string" and opts.resume_dir ~= "" then
    rule.dir = opts.resume_dir
  end
  return rule
end

local function focused_cwd(ctx)
  if not ctx or not ctx.block_id then return nil end
  local proc = rex.block.call(TERMINAL, "process", { block_id = ctx.block_id })
  if type(proc) == "table" and type(proc.foreground) == "table"
    and type(proc.foreground.cwd) == "string" and proc.foreground.cwd ~= "" then
    return proc.foreground.cwd
  end
  local pwd = rex.block.call(TERMINAL, "pwd", { block_id = ctx.block_id })
  if type(pwd) == "table" then return M.pathFromPwd(pwd.pwd) end
  return nil
end

local function paste_into_block(ctx, text)
  if not ctx or not ctx.block_id then
    error("interleaf: no focused terminal block to paste into", 0)
  end
  local _, err = rex.call("block.event", {
    session_id = ctx.session_id,
    block_id = ctx.block_id,
    event = { type = "paste", payload = { text = text } },
  })
  if err ~= nil then
    local _, werr = rex.block.call(TERMINAL, "write", {
      block_id = ctx.block_id,
      data = text,
    })
    if werr ~= nil then error("interleaf: paste failed: " .. tostring(werr), 0) end
  end
end

local function open_pane(ctx, args)
  args = args or {}
  local has_override = (type(args.passage) == "string" and trim(args.passage) ~= "")
    or (type(args.file) == "string" and args.file ~= "")
    or args.float == true

  if not has_override then
    local listed = rex.session.list_blocks{}
    local existing = M.findPlacedBlock(listed, cfg.pane_label)
    if existing then
      rex.session.focus_block{ block_id = existing.block_id }
      return { focused = true, block_id = existing.block_id }
    end
  end

  local open_opts = {
    file = args.file or cfg.file,
    remote = cfg.remote,
    passage = args.passage,
  }
  local argv
  if ctx and ctx.server ~= nil and not cfg.bin then
    local bare = M.buildOpenArgv("leaf", open_opts)
    local subargs = {}
    for i = 2, #bare do subargs[#subargs + 1] = bare[i] end
    argv = M.buildRemoteLeafArgv(subargs)
  else
    argv = M.buildOpenArgv(M.findLeaf(cfg.bin), open_opts)
  end

  local options = { command = argv }
  local cwd = focused_cwd(ctx)
  if cwd and cwd ~= "" then options.cwd = cwd end

  local block_layout = rex.layout.block{
    flavor = SHELL,
    label = cfg.pane_label,
    options = options,
  }

  local created, err
  if args.float then
    created, err = rex.session.new_layer{
      bounds = { 0.1, 0.1, 0.8, 0.8 },
      focus = true,
      layout = block_layout,
    }
  else
    created, err = rex.session.new_split{
      anchor_id = ctx and ctx.block_id or nil,
      direction = cfg.split_direction,
      side = cfg.split_side,
      ratio = cfg.split_ratio,
      focus = true,
      layout = block_layout,
    }
  end
  if err ~= nil or type(created) ~= "table" then
    error("interleaf: couldn't open leaf pane: " .. tostring(err or "failed"), 0)
  end
  local new_id = created.block_ids and created.block_ids[1] or nil
  if new_id then
    pcall(rex.session.set_block_label, { block_id = new_id, label = cfg.pane_label })
    pcall(rex.session.focus_block, { block_id = new_id })
  end
  return { opened = true, block_id = new_id, argv = argv }
end

local function fetch_passage(ctx, ref)
  local bin = M.findLeaf(cfg.bin)
  local r, err = rex.exec(M.buildPassageArgv(bin, ref), { timeout = 15 })
  if r ~= nil then
    if not r.ok then
      local msg = trim(r.stderr)
      error(msg ~= "" and msg or ("leaf passage failed (exit " .. tostring(r.code) .. ")"), 0)
    end
    local doc, derr = rex.json.decode(r.stdout)
    if type(doc) ~= "table" then
      error("interleaf: invalid passage JSON: " .. tostring(derr), 0)
    end
    local p, ferr = M.formatPassage(doc)
    if not p then error("interleaf: " .. tostring(ferr), 0) end
    return p
  end

  -- Fallback when running from a Mac without local `leaf` against a remote host that has it.
  if type(rex.exec.session) == "function" then
    local sr, serr = rex.exec.session(
      M.buildRemoteLeafArgv({ "passage", ref, "--json" }),
      { block = ctx and ctx.block_id or nil, timeout = 15 }
    )
    if sr == nil then error("interleaf: " .. tostring(serr or err), 0) end
    if not sr.ok then
      local msg = trim(sr.output)
      error(msg ~= "" and msg or ("leaf passage failed (exit " .. tostring(sr.code) .. ")"), 0)
    end
    local doc = rex.json.decode(sr.output)
    if type(doc) == "table" then
      local p = M.formatPassage(doc)
      if p then return p end
    end
    -- If terminal line-wrapping broke JSON, fall back to plain text.
    local pr = rex.exec.session(
      M.buildRemoteLeafArgv({ "passage", ref, "--plain" }),
      { block = ctx and ctx.block_id or nil, timeout = 15 }
    )
    if pr and pr.ok then
      local plain = trim(pr.output):gsub("%s+", " ")
      return {
        ref = ref,
        label = ref,
        translation = "BSB",
        plain = plain,
        cited = plain .. " — " .. ref .. " (BSB)",
      }
    end
  end

  error("interleaf: " .. tostring(err), 0)
end

local function pull_passage(ctx, args)
  args = args or {}
  local ref = trim(args.ref)
  if ref == "" then
    local typed = rex.ui.input{
      title = "Interleaf: Pull Scripture Passage",
      placeholder = "Romans 8:28-30, jn 3:16, ps 23…",
      confirm = "Pull passage",
    }
    if typed == nil then return end
    ref = trim(typed)
    if ref == "" then return end
  end

  local p = fetch_passage(ctx, ref)

  local action = trim(args.action)
  if action == "" then
    local title = p.translation ~= "" and (p.label .. " (" .. p.translation .. ")") or p.label
    local picked = rex.ui.pick{
      title = title,
      placeholder = p.plain,
      items = {
        { id = "paste_cited", title = "Paste with reference", subtitle = p.cited, icon = "document" },
        { id = "paste_plain", title = "Paste text only", subtitle = p.plain, icon = "document" },
        { id = "copy", title = "Copy with reference", subtitle = p.cited, icon = "link" },
        { id = "open", title = "Open in Interleaf TUI", subtitle = "leaf " .. p.ref, icon = "terminal" },
      },
    }
    if picked == nil then return end
    action = picked
  end

  if action == "paste_cited" then
    paste_into_block(ctx, p.cited)
  elseif action == "paste_plain" then
    paste_into_block(ctx, p.plain)
  elseif action == "copy" then
    local cr, cerr = rex.exec({ "pbcopy" }, { stdin = p.cited, timeout = 5 })
    if cr == nil or not cr.ok then
      error("interleaf: pbcopy failed: " .. tostring(cerr or (cr and cr.stderr) or ""), 0)
    end
  elseif action == "open" then
    return open_pane(ctx, { passage = p.ref })
  else
    error("interleaf: unknown action " .. tostring(action), 0)
  end

  return { ref = p.ref, label = p.label, action = action }
end

function M.setup(opts)
  if type(opts) == "table" then
    for k, v in pairs(opts) do cfg[k] = v end
  end

  if cfg.resume ~= false then
    rex.set("resume.trust.leaf", M.buildResumeRule(cfg))
  end

  rex.action{
    name = "leaf_open",
    title = "Interleaf: Open Study Pane",
    description = "Focus an existing Interleaf pane in this session, or open `leaf` in a split (or floating layer).",
    category = "Interleaf",
    keywords = "interleaf bible leaf study tui scripture reader",
    args = {
      passage = "string?",
      file = "string?",
      float = "boolean?",
    },
    run = open_pane,
  }

  rex.action{
    name = "leaf_passage",
    title = "Interleaf: Pull Scripture Passage…",
    description = "Look up offline BSB text via `leaf passage` to read, paste, copy, or jump into the Interleaf TUI.",
    category = "Interleaf",
    keywords = "interleaf bible verse passage scripture bsb quote lookup",
    args = {
      ref = "string?",
      action = "string?",
    },
    run = pull_passage,
  }

  if cfg.key and cfg.key ~= false and cfg.key ~= "" then
    rex.bind(cfg.key, "leaf_open")
  end
  if cfg.passage_key and cfg.passage_key ~= false and cfg.passage_key ~= "" then
    rex.bind(cfg.passage_key, "leaf_passage")
  end
end

return M
