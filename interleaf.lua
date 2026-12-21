-- Interleaf for Rex: Raw ($EDITOR) <-> Pretty preview toggle for `.leaf` files,
-- plus offline BSB passage lookup from the command palette. Zero external
-- dependencies; delegates all `.leaf` and Scripture work to the `interleaf` CLI.

local M = {}

local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"
local EXTRA_PATH = "$HOME/.local/share/mise/shims:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"

local cfg = {
  bin = nil,
  file = nil,
  remote = false,
  theme = "",          -- "" / "ink" (dark) or "paper" (light)
  pane_prefix = "Interleaf",
  key = "alt+cmd+l",
  passage_key = nil,
  resume = true,
  resume_dir = nil,
}

local cached_bin = false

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

function M.basename(path)
  if type(path) ~= "string" or path == "" then return "" end
  return path:match("([^/]+)$") or path
end

function M.joinPath(dir, rel, home)
  rel = trim(rel)
  if rel == "" then return nil end
  if rel:sub(1, 1) == "/" then return rel end
  if rel:sub(1, 2) == "~/" and type(home) == "string" and home ~= "" then
    return home:gsub("/+$", "") .. "/" .. rel:sub(3)
  end
  if type(dir) == "string" and dir ~= "" then
    return dir:gsub("/+$", "") .. "/" .. rel:gsub("^%./", "")
  end
  return rel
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

function M.paneLabel(file)
  local base = M.basename(file)
  if base ~= "" then return cfg.pane_prefix .. " · " .. base end
  return cfg.pane_prefix
end

function M.isPrettyBlock(block)
  if type(block) ~= "table" then return false end
  local lbl = block.label or ""
  return lbl == cfg.pane_prefix or lbl:sub(1, #cfg.pane_prefix + 4) == (cfg.pane_prefix .. " · ")
end

function M.findPrettyInWindow(list_result, window_id)
  if type(list_result) ~= "table" or type(list_result.blocks) ~= "table" then
    return nil
  end
  for _, b in ipairs(list_result.blocks) do
    if b.placement == "placed" and (window_id == nil or b.window_id == window_id) and M.isPrettyBlock(b) then
      return b
    end
  end
  return nil
end

-- Extract a `.leaf` filename/path from a terminal title (nvim, hx, vim, micro,
-- less, frex) and resolve it against cwd/home.
function M.extractLeafFromTitle(title, cwd, home)
  if type(title) ~= "string" or title == "" then return nil end
  for tok in title:gmatch("[%w%._~/%-]+%.leaf") do
    if #tok > 5 then
      return M.joinPath(cwd, tok, home)
    end
  end
  return nil
end

-- Collect sorted `.leaf` filenames from `com.superlogical.terminal.list_dir`.
function M.collectLeafFiles(list_result)
  local out = {}
  if type(list_result) ~= "table" or list_result.status ~= "ok" or type(list_result.entries) ~= "table" then
    return out
  end
  for _, e in ipairs(list_result.entries) do
    if e.file and type(e.name) == "string" and e.name:lower():sub(-5) == ".leaf" then
      out[#out + 1] = e.name
    end
  end
  table.sort(out, function(a, b)
    if a == "study.leaf" then return true end
    if b == "study.leaf" then return false end
    return a < b
  end)
  return out
end

function M.isInterleafVersionOutput(out)
  return type(out) == "string" and out:lower():find("interleaf", 1, true) ~= nil
end

-- Locate Interleaf's CLI binary, preferring `interleaf` (v0.7.0+) and only
-- accepting legacy `leaf` when `--version` confirms it is Interleaf (never `leaf-reader`).
function M.findInterleaf(explicit_bin, home, exists_fn, version_fn)
  local check = exists_fn or file_exists
  if type(explicit_bin) == "string" and explicit_bin ~= "" then
    return explicit_bin
  end
  local h = home or os.getenv("HOME") or ""
  for _, p in ipairs({
    h .. "/.local/share/mise/shims/interleaf",
    h .. "/.local/bin/interleaf",
    "/opt/homebrew/bin/interleaf",
    "/usr/local/bin/interleaf",
  }) do
    if check(p) then return p end
  end
  if version_fn then
    if M.isInterleafVersionOutput(version_fn("interleaf")) then
      return "interleaf"
    end
    for _, p in ipairs({
      h .. "/.local/share/mise/shims/leaf",
      h .. "/.local/bin/leaf",
      "/opt/homebrew/bin/leaf",
      "/usr/local/bin/leaf",
      "leaf",
    }) do
      if (p == "leaf" or check(p)) and M.isInterleafVersionOutput(version_fn(p)) then
        return p
      end
    end
  end
  return nil
end

function M.buildReadTargetArgs(opts)
  opts = opts or {}
  local args = {}
  if opts.remote then
    args[#args + 1] = "--remote"
  elseif type(opts.file) == "string" and opts.file ~= "" then
    args[#args + 1] = "-f"
    args[#args + 1] = opts.file
  end
  return args
end

-- Builds a self-contained `/bin/sh -lc` command that renders a `.leaf` file
-- via `interleaf read --pretty` (falling back to `--md` on v0.7.0) into
-- `less -R -K --mouse`, clearing $LESS so short files never auto-exit.
function M.buildPrettyPagerArgv(opts)
  opts = opts or {}
  local prompt = M.paneLabel(opts.file):gsub("%%", "%%%%")
  local width = tostring(opts.width or 78)
  local theme = trim(opts.theme)
  local explicit_bin = type(opts.bin) == "string" and opts.bin or ""
  local script = table.concat({
    'export PATH="' .. EXTRA_PATH .. ':$PATH"',
    'bin="$1"; prompt="$2"; width="$3"; theme="$4"; shift 4',
    'if [ -z "$bin" ]; then',
    '  if command -v interleaf >/dev/null 2>&1; then bin="interleaf"',
    '  elif command -v leaf >/dev/null 2>&1 && leaf --version 2>/dev/null | grep -qi interleaf; then bin="leaf"',
    '  else printf "interleaf CLI not found. Install: mise use -g packslip:dpshde/interleaf@latest\\nPress Enter to close." >&2; read -r _; exit 127; fi',
    'fi',
    'theme_flag=""; [ -n "$theme" ] && theme_flag="--theme=$theme"',
    'if out=$("$bin" read --pretty --width "$width" ${theme_flag:+"$theme_flag"} "$@" 2>&1); then',
    '  printf "%s" "$out" | LESS="" less -R -K --mouse -Ps "$prompt"',
    'elif out=$("$bin" read --md "$@" 2>&1); then',
    '  printf "%s" "$out" | LESS="" less -R -K --mouse -Ps "$prompt"',
    'else',
    '  printf "%s\\n\\nPress Enter to close." "$out" >&2; read -r _; exit 1',
    'fi',
  }, "\n")
  local argv = { "/bin/sh", "-lc", script, "interleaf-pretty", explicit_bin, prompt, width, theme }
  for _, a in ipairs(M.buildReadTargetArgs(opts)) do
    argv[#argv + 1] = a
  end
  return argv
end

-- Runs `interleaf` (or verified legacy Interleaf `leaf`, never `leaf-reader`)
-- on any host regardless of Rex server's bare PATH.
function M.buildRemoteInterleafArgv(subargs)
  local script = table.concat({
    'export PATH="' .. EXTRA_PATH .. ':$PATH"',
    'if command -v interleaf >/dev/null 2>&1; then exec interleaf "$@"; fi',
    'if command -v leaf >/dev/null 2>&1 && leaf --version 2>/dev/null | grep -qi interleaf; then exec leaf "$@"; fi',
    'printf "interleaf CLI not found. Install: mise use -g packslip:dpshde/interleaf@latest\\n" >&2',
    'exit 127',
  }, "; ")
  local argv = { "/bin/sh", "-lc", script, "interleaf" }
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

function M.buildResumeRule(opts)
  opts = opts or {}
  local rule = {
    command = { "interleaf" },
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

local function probe_version(bin)
  local r = rex.exec({ bin, "--version" }, { timeout = 5 })
  if r and r.ok then return r.stdout end
  return nil
end

local function resolve_local_bin()
  if cached_bin ~= false then return cached_bin end
  cached_bin = M.findInterleaf(cfg.bin, os.getenv("HOME"), file_exists, probe_version)
  return cached_bin
end

local function focused_info(ctx)
  if not ctx or not ctx.block_id then return nil, nil, nil, 78 end
  local proc = rex.block.call(TERMINAL, "process", { block_id = ctx.block_id })
  local cwd, home
  if type(proc) == "table" then
    home = proc.home
    if type(proc.foreground) == "table" and type(proc.foreground.cwd) == "string" and proc.foreground.cwd ~= "" then
      cwd = proc.foreground.cwd
    end
  end
  if not cwd then
    local pwd = rex.block.call(TERMINAL, "pwd", { block_id = ctx.block_id })
    if type(pwd) == "table" then cwd = M.pathFromPwd(pwd.pwd) end
  end
  local tinfo = rex.block.call(TERMINAL, "title", { block_id = ctx.block_id })
  local title = type(tinfo) == "table" and tinfo.title or nil
  local sinfo = rex.block.call(TERMINAL, "size", { block_id = ctx.block_id })
  local cols = (type(sinfo) == "table" and type(sinfo.columns) == "number" and sinfo.columns >= 40)
    and math.min(sinfo.columns, 82) or 78
  return cwd, home, title, cols
end

local function detect_leaf_file(ctx, explicit_file, cwd, home, title)
  if type(explicit_file) == "string" and trim(explicit_file) ~= "" then
    return M.joinPath(cwd, explicit_file, home)
  end
  local from_title = M.extractLeafFromTitle(title, cwd, home)
  if from_title then return from_title end

  if ctx and ctx.block_id then
    local dir = rex.block.call(TERMINAL, "list_dir", { block_id = ctx.block_id, files = true })
    local files = M.collectLeafFiles(dir)
    if #files == 1 then
      return M.joinPath(dir.path or cwd, files[1], home)
    elseif #files > 1 then
      local items = {}
      for _, name in ipairs(files) do
        items[#items + 1] = { id = name, title = name, subtitle = dir.path or cwd or "", icon = "document" }
      end
      local picked = rex.ui.pick{
        title = "Interleaf: Preview .leaf file",
        placeholder = "Filter .leaf files…",
        items = items,
      }
      if picked == nil then return nil, "cancelled" end
      return M.joinPath(dir.path or cwd, picked, home)
    end
  end

  if type(cfg.file) == "string" and cfg.file ~= "" then
    return M.joinPath(cwd, cfg.file, home)
  end
  return nil
end

local function toggle_raw_pretty(ctx, args)
  args = args or {}
  local cur_id = ctx and ctx.block_id or nil
  local listed = rex.session.list_blocks{}
  local cur_block, cur_win
  if type(listed) == "table" and type(listed.blocks) == "table" then
    for _, b in ipairs(listed.blocks) do
      if b.block_id == cur_id then
        cur_block = b
        cur_win = b.window_id
        break
      end
    end
  end

  -- Pretty -> Raw: close the preview pane; Rex automatically unzooms and
  -- restores focus to your $EDITOR pane (cursor & unsaved edits untouched).
  local existing_pretty = (cur_block and M.isPrettyBlock(cur_block)) and cur_block
    or M.findPrettyInWindow(listed, cur_win)
  if existing_pretty and not (args.file and trim(args.file) ~= "") then
    local _, cerr = rex.call("block.close", {
      session_id = ctx.session_id,
      block_id = existing_pretty.block_id,
      keep_last = true,
    })
    if cerr == nil then
      return { mode = "raw", closed = existing_pretty.block_id }
    end
  end

  -- Raw -> Pretty: freshly render just this `.leaf` file in a zoomed pager.
  local cwd, home, title, cols = focused_info(ctx)
  local file, why = detect_leaf_file(ctx, args.file, cwd, home, title)
  if why == "cancelled" then return end

  local label = M.paneLabel(file)
  local argv = M.buildPrettyPagerArgv({
    bin = (ctx and ctx.server ~= nil) and "" or (cfg.bin or ""),
    file = file,
    remote = cfg.remote,
    width = cols,
    theme = args.theme or cfg.theme,
  })
  local options = { command = argv }
  if cwd and cwd ~= "" then options.cwd = cwd end

  local created, err = rex.session.new_split{
    anchor_id = cur_id,
    direction = "horizontal",
    side = "after",
    ratio = 0.5,
    focus = true,
    layout = rex.layout.block{ flavor = SHELL, label = label, options = options },
  }
  if err ~= nil or type(created) ~= "table" then
    error("interleaf: couldn't open pretty preview: " .. tostring(err or "failed"), 0)
  end
  local pretty_id = created.block_ids and created.block_ids[1] or nil
  if pretty_id then
    pcall(rex.session.set_block_label, { block_id = pretty_id, label = label })
    if args.split ~= true then
      pcall(rex.session.zoom_block, { block_id = pretty_id, zoom = true })
    else
      pcall(rex.session.focus_block, { block_id = pretty_id })
    end
  end
  return { mode = "pretty", block_id = pretty_id, file = file }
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
    local _, werr = rex.block.call(TERMINAL, "write", { block_id = ctx.block_id, data = text })
    if werr ~= nil then error("interleaf: paste failed: " .. tostring(werr), 0) end
  end
end

local function fetch_passage(ctx, ref)
  local local_bin = resolve_local_bin()
  if local_bin then
    local r, err = rex.exec(M.buildPassageArgv(local_bin, ref), { timeout = 15 })
    if r == nil then error("interleaf: " .. tostring(err), 0) end
    if not r.ok then
      local msg = trim(r.stderr)
      error(msg ~= "" and msg or ("interleaf passage failed (exit " .. tostring(r.code) .. ")"), 0)
    end
    local doc, derr = rex.json.decode(r.stdout)
    if type(doc) ~= "table" then
      error("interleaf: invalid passage JSON: " .. tostring(derr), 0)
    end
    local p, ferr = M.formatPassage(doc)
    if not p then error("interleaf: " .. tostring(ferr), 0) end
    return p
  end

  if type(rex.exec.session) == "function" then
    local sr, serr = rex.exec.session(
      M.buildRemoteInterleafArgv({ "passage", ref, "--json" }),
      { block = ctx and ctx.block_id or nil, timeout = 15 }
    )
    if sr == nil then error("interleaf: " .. tostring(serr), 0) end
    if not sr.ok then
      local msg = trim(sr.output)
      error(msg ~= "" and msg or ("interleaf passage failed (exit " .. tostring(sr.code) .. ")"), 0)
    end
    local doc = rex.json.decode(sr.output)
    if type(doc) == "table" then
      local p = M.formatPassage(doc)
      if p then return p end
    end
    local pr = rex.exec.session(
      M.buildRemoteInterleafArgv({ "passage", ref, "--plain" }),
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

  error("interleaf CLI not found. Install: mise use -g packslip:dpshde/interleaf@latest", 0)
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
  else
    error("interleaf: unknown action " .. tostring(action), 0)
  end

  return { ref = p.ref, label = p.label, action = action }
end

function M.setup(opts)
  if type(opts) == "table" then
    for k, v in pairs(opts) do cfg[k] = v end
  end
  cached_bin = false

  if cfg.resume ~= false then
    rex.set("resume.trust.interleaf", M.buildResumeRule(cfg))
  end

  rex.action{
    name = "interleaf_toggle",
    title = "Interleaf: Toggle Raw / Pretty",
    description = "Keep your $EDITOR for raw `.leaf`; toggle a clean zoomed preview (`interleaf read --pretty`) with expanded BSB verses, colored marks, notes, and xrefs.",
    category = "Interleaf",
    keywords = "interleaf leaf bible toggle raw pretty preview reader editor",
    args = {
      file = "string?",
      split = "boolean?",
      theme = "string?",
    },
    run = toggle_raw_pretty,
  }

  rex.action{
    name = "interleaf_passage",
    title = "Interleaf: Pull Scripture Passage…",
    description = "Look up offline BSB text via `interleaf passage` to read, paste, or copy.",
    category = "Interleaf",
    keywords = "interleaf bible verse passage scripture bsb quote lookup",
    args = {
      ref = "string?",
      action = "string?",
    },
    run = pull_passage,
  }

  if cfg.key and cfg.key ~= false and cfg.key ~= "" then
    rex.bind(cfg.key, "interleaf_toggle")
  end
  if cfg.passage_key and cfg.passage_key ~= false and cfg.passage_key ~= "" then
    rex.bind(cfg.passage_key, "interleaf_passage")
  end
end

return M
