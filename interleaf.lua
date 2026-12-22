-- Interleaf for Rex: open a `.leaf` file in the built-in syntax-highlighted
-- editor (`interleaf edit`), and toggle Raw <-> Pretty with the same key.
-- Zero external dependencies.

local M = {}

local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"
local EXTRA_PATH = "$HOME/.local/share/mise/shims:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"
local CTRL_P = "\16"

local cfg = {
  bin = nil,
  file = nil,
  remote = false,
  theme = "",
  pane_prefix = "Interleaf",
  key = "alt+cmd+l",
  resume = true,
  resume_dir = nil,
}

local function trim(s)
  if type(s) ~= "string" then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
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

function M.isEditorBlock(block)
  if type(block) ~= "table" then return false end
  local lbl = block.label or ""
  return lbl == cfg.pane_prefix or lbl:sub(1, #cfg.pane_prefix + 4) == (cfg.pane_prefix .. " · ")
end

function M.findEditorInWindow(list_result, window_id)
  if type(list_result) ~= "table" or type(list_result.blocks) ~= "table" then
    return nil
  end
  for _, b in ipairs(list_result.blocks) do
    if b.placement == "placed" and (window_id == nil or b.window_id == window_id) and M.isEditorBlock(b) then
      return b
    end
  end
  return nil
end

function M.extractLeafFromTitle(title, cwd, home)
  if type(title) ~= "string" or title == "" then return nil end
  for tok in title:gmatch("[%w%._~/%-]+%.leaf") do
    if #tok > 5 then
      return M.joinPath(cwd, tok, home)
    end
  end
  return nil
end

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

function M.buildEditArgv(opts)
  opts = opts or {}
  local explicit_bin = type(opts.bin) == "string" and opts.bin or ""
  local script = table.concat({
    'export PATH="' .. EXTRA_PATH .. ':$PATH"',
    'bin="$1"; shift',
    'if [ -z "$bin" ]; then',
    '  if command -v interleaf >/dev/null 2>&1; then bin="interleaf"',
    '  else printf "interleaf CLI not found. Install: MISE_USE_VERSIONS_HOST=0 mise use -g packslip:dpshde/interleaf@latest\\nPress Enter to close." >&2; read -r _; exit 127; fi',
    'fi',
    'exec "$bin" "$@"',
  }, "\n")
  local argv = { "/bin/sh", "-lc", script, "interleaf-edit", explicit_bin }
  if opts.remote then
    argv[#argv + 1] = "--remote"
  elseif type(opts.file) == "string" and opts.file ~= "" then
    argv[#argv + 1] = "-f"
    argv[#argv + 1] = opts.file
  end
  argv[#argv + 1] = "edit"
  if opts.pretty then
    argv[#argv + 1] = "--pretty"
  end
  local theme = trim(opts.theme)
  if theme ~= "" then
    argv[#argv + 1] = "--theme=" .. theme
  end
  return argv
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

local function focused_info(ctx)
  if not ctx or not ctx.block_id then return nil, nil, nil end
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
  return cwd, home, title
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
        title = "Interleaf: Open .leaf file",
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

local function edit_or_toggle(ctx, args)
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

  local has_file_override = type(args.file) == "string" and trim(args.file) ~= ""

  -- Already inside the Interleaf editor pane: send Ctrl+P to toggle Raw <-> Pretty in-place.
  if cur_block and M.isEditorBlock(cur_block) and not has_file_override then
    rex.block.call(TERMINAL, "write", { block_id = cur_id, data = CTRL_P })
    return { toggled = true, block_id = cur_id }
  end

  -- Editor already open in this window: focus it.
  if not has_file_override then
    local existing = M.findEditorInWindow(listed, cur_win)
    if existing then
      rex.session.focus_block{ block_id = existing.block_id }
      return { focused = true, block_id = existing.block_id }
    end
  end

  -- Open the syntax-highlighted `.leaf` editor.
  local cwd, home, title = focused_info(ctx)
  local file, why = detect_leaf_file(ctx, args.file, cwd, home, title)
  if why == "cancelled" then return end

  local label = M.paneLabel(file)
  local argv = M.buildEditArgv({
    bin = (ctx and ctx.server ~= nil) and "" or (cfg.bin or ""),
    file = file,
    remote = cfg.remote,
    pretty = args.pretty == true,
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
    error("interleaf: couldn't open editor: " .. tostring(err or "failed"), 0)
  end
  local new_id = created.block_ids and created.block_ids[1] or nil
  if new_id then
    pcall(rex.session.set_block_label, { block_id = new_id, label = label })
    pcall(rex.session.focus_block, { block_id = new_id })
  end
  return { opened = true, block_id = new_id, file = file }
end

function M.setup(opts)
  if type(opts) == "table" then
    for k, v in pairs(opts) do cfg[k] = v end
  end

  if cfg.resume ~= false then
    rex.set("resume.trust.interleaf", M.buildResumeRule(cfg))
  end

  rex.action{
    name = "interleaf_edit",
    title = "Interleaf: Edit .leaf / Toggle Pretty",
    description = "Open a `.leaf` file in the syntax-highlighted editor, or toggle Raw <-> Pretty when already focused in it.",
    category = "Interleaf",
    keywords = "interleaf leaf editor syntax highlight raw pretty toggle",
    args = {
      file = "string?",
      pretty = "boolean?",
      theme = "string?",
    },
    run = edit_or_toggle,
  }

  if cfg.key and cfg.key ~= false and cfg.key ~= "" then
    rex.bind(cfg.key, "interleaf_edit")
  end
end

return M
