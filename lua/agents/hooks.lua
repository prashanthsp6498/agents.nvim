---@mod agents.hooks Built-in hook support for Claude Code and Codex
local notify = require('agents.notify')

local M = {}

local MARKER = 'agents-notify'

---Absolute path of bin/agents-notify shipped with the plugin.
---@return string
function M.script()
  local src = debug.getinfo(1, 'S').source:sub(2)
  local root = vim.fn.fnamemodify(src, ':p:h:h:h')
  return vim.fs.joinpath(root, 'bin', 'agents-notify')
end

---@param path string
---@return string?
local function read(path)
  local f = io.open(path, 'r')
  if not f then
    return nil
  end
  local data = f:read('*a')
  f:close()
  return data
end

---@param path string
---@param data string
---@return boolean ok, string? err
local function write(path, data)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  local f, err = io.open(path, 'w')
  if not f then
    return false, err
  end
  f:write(data)
  f:close()
  return true
end

---@param s string
local function shellescape(s)
  return "'" .. s:gsub("'", [['\'']]) .. "'"
end

-- claude --------------------------------------------------------------------

function M.claude_settings_path()
  local dir = vim.env.CLAUDE_CONFIG_DIR
  if not dir or dir == '' then
    dir = vim.fs.joinpath(vim.env.HOME or vim.fn.expand('~'), '.claude')
  end
  return vim.fs.joinpath(dir, 'settings.json')
end

-- Claude Code hook event (and tool matcher) -> agents-notify argument.
-- AskUserQuestion does not fire Notification (that covers permission prompts
-- and the idle reminder), so the question tool is hooked directly: before it
-- runs Claude waits for an answer, after it the turn goes on.
M.CLAUDE_EVENTS = {
  { event = 'Stop', kind = 'done' },
  { event = 'Notification', kind = 'needs_input' },
  { event = 'UserPromptSubmit', kind = 'working' },
  { event = 'PreToolUse', matcher = 'AskUserQuestion', kind = 'needs_input' },
  { event = 'PostToolUse', matcher = 'AskUserQuestion', kind = 'working' },
}

-- Devin CLI hook event (and tool-name regex) -> agents-notify argument.
-- Devin has no Notification event; PermissionRequest covers approvals, and its
-- question tool is ask_user_question. Devin also reads Claude Code's hooks
-- (read_config_from.claude), but those match Claude's tool names.
M.DEVIN_EVENTS = {
  { event = 'Stop', kind = 'done' },
  { event = 'UserPromptSubmit', kind = 'working' },
  { event = 'PermissionRequest', kind = 'needs_input' },
  { event = 'PreToolUse', matcher = '^ask_user_question$', kind = 'needs_input' },
  { event = 'PostToolUse', matcher = '^ask_user_question$', kind = 'working' },
}

function M.devin_config_path()
  return vim.fs.joinpath(vim.env.HOME or vim.fn.expand('~'), '.config', 'devin', 'config.json')
end

-- JSON hook files (Claude Code format, also used by Devin) -------------------

---The agents-notify program a hook command runs still exists. A plugin
---manager can move the plugin, leaving an old absolute path behind.
---@param prog string?  program path, as written in the config
---@return boolean
local function script_ok(prog)
  if not prog or not prog:find(MARKER, 1, true) then
    return false
  end
  return prog == M.script() or vim.fn.executable(vim.fs.normalize(prog)) == 1
end

---Program of a shell command: its first word, unquoted.
---@param cmd string
---@return string?
local function command_program(cmd)
  return cmd:match("^%s*'([^']*)'") or cmd:match('^%s*"([^"]*)"') or cmd:match('^%s*(%S+)')
end

---State of the agents-notify hook in `groups` for `matcher` ('' / nil: no
---matcher): 'ok', 'stale' (its script is gone) or nil (none), and the stale
---hooks.
---@param groups table?
---@param matcher? string
---@return 'ok'|'stale'|nil state, table[] stale
local function marker_state(groups, matcher)
  local stale = {}
  for _, group in ipairs(type(groups) == 'table' and groups or {}) do
    if type(group) == 'table' and (group.matcher or '') == (matcher or '') then
      for _, h in ipairs(type(group.hooks) == 'table' and group.hooks or {}) do
        if type(h) == 'table' and type(h.command) == 'string' and h.command:find(MARKER, 1, true) then
          if script_ok(command_program(h.command)) then
            return 'ok', {}
          end
          stale[#stale + 1] = h
        end
      end
    end
  end
  return #stale > 0 and 'stale' or nil, stale
end

---The text has // or /* */ comments outside strings.
---@param text string
local function has_comments(text)
  local ok_plain = pcall(vim.json.decode, text)
  return not ok_plain and pcall(vim.json.decode, text, { skip_comments = true })
end

---@param text string?
---@return table? settings, string? err
local function decode_json(text)
  if not text or vim.trim(text) == '' then
    return vim.empty_dict()
  end
  local ok, data = pcall(vim.json.decode, text, { skip_comments = true })
  if not ok or type(data) ~= 'table' then
    return nil, 'cannot parse JSON: ' .. tostring(data)
  end
  return data
end

---A hook kind stored as `"hooks": { Event: [ { matcher, hooks: [...] } ] }`
---in a JSON file.
---@param path fun(): string
---@param events { event: string, matcher?: string, kind: string }[]
local function json_kind(path, events)
  local kind = { path = path, events = events }

  ---@param text string?
  ---@return string? new_text, string? err
  function kind.merge(text)
    if text and has_comments(text) then
      return nil,
        'the file has comments, which rewriting it would drop; add the hooks yourself'
          .. ' (see :help agents-install-hooks), nothing was written'
    end
    local data, err = decode_json(text)
    if not data then
      return nil, err
    end
    if data.hooks ~= nil and type(data.hooks) ~= 'table' then
      return nil, '"hooks" is not an object'
    end
    if data.hooks == nil or (vim.tbl_isempty(data.hooks) and getmetatable(data.hooks) == nil) then
      data.hooks = vim.empty_dict()
    end
    local script = shellescape(M.script())
    for _, e in ipairs(events) do
      local groups = data.hooks[e.event]
      if groups ~= nil and type(groups) ~= 'table' then
        return nil, ('"hooks.%s" is not a list'):format(e.event)
      end
      groups = groups or {}
      local command = script .. ' ' .. e.kind
      local state, stale = marker_state(groups, e.matcher)
      if state == nil then
        groups[#groups + 1] = {
          matcher = e.matcher,
          hooks = { { type = 'command', command = command } },
        }
      else
        for _, h in ipairs(stale) do
          h.command = command -- point it at this copy of the plugin
        end
      end
      data.hooks[e.event] = groups
    end
    return vim.json.encode(data, { indent = '  ', sort_keys = true }) .. '\n'
  end

  ---State of the Stop hook: 'ok', 'stale' or nil.
  local function stop_state()
    local data = decode_json(read(path()))
    return data and type(data.hooks) == 'table' and marker_state(data.hooks.Stop) or nil
  end

  function kind.installed()
    return stop_state() == 'ok'
  end

  ---Hooks are installed but run a script that no longer exists.
  function kind.stale()
    return stop_state() == 'stale'
  end

  ---Hooks this version installs that the file lacks, e.g.
  ---"PreToolUse (AskUserQuestion)". Empty when up to date or not installed.
  ---@return string[]
  function kind.missing()
    local data = decode_json(read(path()))
    if not data or type(data.hooks) ~= 'table' or marker_state(data.hooks.Stop) ~= 'ok' then
      return {}
    end
    local missing = {}
    for _, e in ipairs(events) do
      if marker_state(data.hooks[e.event], e.matcher) ~= 'ok' then
        missing[#missing + 1] = e.matcher and ('%s (%s)'):format(e.event, e.matcher) or e.event
      end
    end
    return missing
  end

  -- same settings, only formatted differently: nothing to write
  function kind.same(a, b)
    local da, db = decode_json(a), decode_json(b)
    return da ~= nil and db ~= nil and vim.deep_equal(da, db)
  end

  return kind
end

M.claude = json_kind(M.claude_settings_path, M.CLAUDE_EVENTS)
M.devin = json_kind(M.devin_config_path, M.DEVIN_EVENTS)

-- kept for callers and tests
M.claude_merge = M.claude.merge
M.claude_installed = M.claude.installed
M.claude_missing = M.claude.missing

-- codex ---------------------------------------------------------------------

function M.codex_config_path()
  local dir = vim.env.CODEX_HOME
  if not dir or dir == '' then
    dir = vim.fs.joinpath(vim.env.HOME or vim.fn.expand('~'), '.codex')
  end
  return vim.fs.joinpath(dir, 'config.toml')
end

---Top-level `notify = ...` line of a TOML document, if any.
---@param text string
---@return string? line
local function codex_notify_line(text)
  for line in (text .. '\n'):gmatch('(.-)\r?\n') do
    if line:match('^%s*%[') then
      return nil -- first table header: top-level keys end here
    end
    if line:match('^%s*notify%s*=') or line:match('^%s*"notify"%s*=') then
      return line
    end
  end
end

---Program of a `notify = ["prog", ...]` line.
---@param line string
---@return string?
local function codex_notify_program(line)
  local q, prog = line:match('=%s*%[%s*(["\'])(.-)%1')
  return q and prog
end

---@param text string
---@return string[]
local function lines_of(text)
  local lines = vim.split(text, '\n', { plain = true })
  if lines[#lines] == '' then
    table.remove(lines)
  end
  return lines
end

-- Codex sends approval requests only as terminal notifications, and only with
-- [tui] notifications on. In Nvim's terminal, notification_method = "auto"
-- may pick the bell, which Nvim does not report, so ask for OSC 9.
M.CODEX_TUI = {
  { key = 'notifications', value = 'true', ok = { ['true'] = true } },
  { key = 'notification_method', value = '"osc9"', ok = { ['"osc9"'] = true, ["'osc9'"] = true } },
}

---Value of `key` in the [tui] table (or as top-level `tui.key`), and where the
---[tui] header is.
---@param lines string[]
---@param key string
---@return string? value, integer? header_index
local function codex_tui_value(lines, key)
  local section, header
  for i, line in ipairs(lines) do
    local name = line:match('^%s*%[%s*([^%]]-)%s*%]')
    if name then
      section = name
      if name == 'tui' then
        header = i
      end
    else
      local v
      if section == 'tui' then
        v = line:match('^%s*' .. key .. '%s*=%s*(.-)%s*$')
      elseif section == nil then
        v = line:match('^%s*tui%.' .. key .. '%s*=%s*(.-)%s*$')
      end
      if v then
        return (v:gsub('%s+#.*$', '')), header
      end
    end
  end
  return nil, header
end

---@param text string?
---@return string? new_text, string? err, string[] notes
function M.codex_merge(text)
  text = text or ''
  local notes = {}
  local lines = lines_of(text)

  -- notify = [...]: Codex runs it when a turn completes
  local line = codex_notify_line(text)
  local notify_line = ('notify = %s'):format(vim.json.encode({ M.script(), 'done' })) -- a JSON string array is valid TOML
  if not line then
    table.insert(lines, 1, notify_line)
  elseif line:find(MARKER, 1, true) then
    if not script_ok(codex_notify_program(line)) then
      for i, l in ipairs(lines) do
        if l == line then
          lines[i] = notify_line -- point it at this copy of the plugin
          break
        end
      end
    end
  else
    notes[#notes + 1] = 'a notify program is already set; Codex allows only one, so it was left alone'
      .. ' ("done" comes from OSC 9 notifications instead)'
  end

  -- [tui] notifications over OSC 9, for "needs input"
  local add = {}
  for _, t in ipairs(M.CODEX_TUI) do
    local v = codex_tui_value(lines, t.key)
    if v == nil then
      add[#add + 1] = ('%s = %s'):format(t.key, t.value)
    elseif not t.ok[v] then
      notes[#notes + 1] = ('tui.%s is %s and was left alone; set it to %s for "needs input" notifications'):format(
        t.key,
        v,
        t.value
      )
    end
  end
  if #add > 0 then
    local _, header = codex_tui_value(lines, 'notifications')
    if header then
      for i = #add, 1, -1 do
        table.insert(lines, header + 1, add[i])
      end
    else
      if #lines > 0 and lines[#lines] ~= '' then
        lines[#lines + 1] = ''
      end
      lines[#lines + 1] = '[tui]'
      vim.list_extend(lines, add)
    end
  end
  return table.concat(lines, '\n') .. '\n', nil, notes
end

---[tui] settings this version wants that config.toml lacks.
---@return string[]
function M.codex_missing()
  local text = read(M.codex_config_path())
  if not text then
    return {}
  end
  local lines, missing = lines_of(text), {}
  for _, t in ipairs(M.CODEX_TUI) do
    if not t.ok[codex_tui_value(lines, t.key) or ''] then
      missing[#missing + 1] = ('tui.%s = %s'):format(t.key, t.value)
    end
  end
  return missing
end

---State of the notify line: 'ok', 'stale' or nil.
local function codex_state()
  local text = read(M.codex_config_path())
  local line = text and codex_notify_line(text)
  if not line or not line:find(MARKER, 1, true) then
    return nil
  end
  return script_ok(codex_notify_program(line)) and 'ok' or 'stale'
end

function M.codex_installed()
  return codex_state() == 'ok'
end

function M.codex_stale()
  return codex_state() == 'stale'
end

-- common --------------------------------------------------------------------

M.kinds = {
  claude = M.claude,
  devin = M.devin,
  codex = {
    path = M.codex_config_path,
    merge = M.codex_merge,
    installed = M.codex_installed,
    stale = M.codex_stale,
    missing = M.codex_missing,
  },
}

---@param kind string
---@return boolean
function M.installed(kind)
  local k = M.kinds[kind]
  if not k then
    return false
  end
  local ok, res = pcall(k.installed)
  return ok and res == true
end

---Hooks are installed but run an agents-notify that no longer exists.
---@param kind string
---@return boolean
function M.stale(kind)
  local k = M.kinds[kind]
  if not k then
    return false
  end
  local ok, res = pcall(k.stale)
  return ok and res == true
end

local REVIEW_HINT = ' y write · n / q cancel · f diff / full file · scroll as usual '

---Open a focused, scrollable review of the change and call `on_answer(true)`
---on `y`, `on_answer(false)` on `n` / `q` / <Esc> or when the window is closed.
---`f` switches between the diff and the whole new file.
---@param path string
---@param old string
---@param new string
---@param on_answer fun(yes: boolean)
---@return integer buf, integer win
function M.review(path, old, new, on_answer)
  local api = vim.api
  local short = vim.fn.fnamemodify(path, ':~')
  local diff = vim.diff(old, new, { ctxlen = 3 }) --[[@as string]]
  local views = {
    diff = {
      ft = 'diff',
      lines = vim.list_extend({ '--- ' .. short, '+++ ' .. short }, vim.split(diff, '\n', { trimempty = true })),
    },
    full = {
      ft = vim.filetype.match({ filename = path }) or '',
      lines = vim.split(new, '\n', { trimempty = false }),
    },
  }
  if views.full.lines[#views.full.lines] == '' then
    table.remove(views.full.lines)
  end

  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  pcall(api.nvim_buf_set_name, buf, 'agents://install-hooks/' .. short)

  local current
  local function show(name)
    current = name
    local v = views[name]
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, v.lines)
    vim.bo[buf].modifiable = false
    vim.bo[buf].modified = false
    vim.bo[buf].filetype = v.ft
  end
  show('diff')

  local longest = 0
  for _, v in pairs(views) do
    for _, l in ipairs(v.lines) do
      longest = math.max(longest, vim.fn.strdisplaywidth(l))
    end
  end
  local max_h = math.max(5, vim.o.lines - vim.o.cmdheight - 6)
  local width = math.max(#REVIEW_HINT + 2, math.min(vim.o.columns - 4, longest + 2))
  -- sized for the longer view, so switching with `f` keeps the window
  local height = math.min(max_h, math.max(#views.diff.lines, #views.full.lines))
  local win = api.nvim_open_win(buf, true, {
    relative = 'editor',
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - vim.o.cmdheight - height) / 2) - 1),
    col = math.floor((vim.o.columns - width) / 2),
    border = 'rounded',
    title = (' install hooks: %s (a .bak copy is saved first) '):format(short),
    title_pos = 'center',
    footer = REVIEW_HINT,
    footer_pos = 'center',
  })
  vim.wo[win].wrap = false
  vim.wo[win].cursorline = true

  local answered = false
  local function answer(yes)
    if answered then
      return
    end
    answered = true
    if api.nvim_win_is_valid(win) then
      pcall(api.nvim_win_close, win, true)
    end
    on_answer(yes)
  end

  local function map(lhs, fn, desc)
    vim.keymap.set('n', lhs, fn, { buffer = buf, nowait = true, desc = desc })
  end
  map('y', function()
    answer(true)
  end, 'Write the file')
  for _, lhs in ipairs({ 'n', 'q', '<Esc>' }) do
    map(lhs, function()
      answer(false)
    end, 'Cancel')
  end
  map('f', function()
    show(current == 'diff' and 'full' or 'diff')
  end, 'Toggle diff / full file')

  -- :q, <C-w>c, :bwipe ... all count as "no"
  api.nvim_create_autocmd({ 'WinClosed', 'BufWipeout' }, {
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(function()
        answer(false)
      end)
    end,
  })
  return buf, win
end

---Back up and write a reviewed change.
---@param kind string
---@param path string
---@param old string?
---@param new string
---@return boolean written
local function apply(kind, path, old, new)
  if read(path) ~= old then
    notify.warn(('install-hooks %s: %s changed while you reviewed it; nothing written, run it again'):format(kind, path))
    return false
  end
  if old then
    local ok, werr = write(path .. '.bak', old)
    if not ok then
      notify.error('install-hooks: cannot write backup: ' .. tostring(werr))
      return false
    end
  end
  local ok, werr = write(path, new)
  if not ok then
    notify.error('install-hooks: cannot write ' .. path .. ': ' .. tostring(werr))
    return false
  end
  notify.info(('install-hooks %s: wrote %s'):format(kind, path))
  return true
end

---Install hooks for an agent kind, after the user reviews the change.
---Returns true / false when done at once (nothing to do, an error, or
---opts.yes), nil while the review window is open; opts.on_done gets the result.
---@param kind string 'claude' | 'codex' | 'devin'
---@param opts? { yes?: boolean, on_done?: fun(written: boolean) }  yes: skip the review (tests)
---@return boolean? written
function M.install(kind, opts)
  opts = opts or {}
  local k = M.kinds[kind]
  if not k then
    notify.error(('install-hooks: no built-in hook support for %q (supported: claude, codex, devin)'):format(kind))
    return false
  end
  if vim.fn.executable(M.script()) ~= 1 then
    notify.error('install-hooks: ' .. M.script() .. ' is missing or not executable')
    return false
  end
  local path = k.path()
  local old = read(path)
  local new, err, notes = k.merge(old)
  if not new then
    notify.warn(('install-hooks %s: %s'):format(kind, err))
    return false
  end
  for _, note in ipairs(notes or {}) do
    notify.warn(('install-hooks %s: %s'):format(kind, note))
  end
  if new == old or (k.same and old and k.same(old, new)) then
    notify.info(('install-hooks %s: already installed in %s'):format(kind, path))
    return false
  end
  local done = opts.on_done or function() end
  if opts.yes then
    local written = apply(kind, path, old, new)
    done(written)
    return written
  end
  M.review(path, old or '', new, function(yes)
    if not yes then
      notify.info('install-hooks: nothing written')
      return done(false)
    end
    done(apply(kind, path, old, new))
  end)
  return nil
end

-- one-time notice -----------------------------------------------------------

local function notice_file(kind)
  return vim.fs.joinpath(vim.fn.stdpath('state'), 'agents.nvim', 'hook-notice-' .. kind)
end

local stale_warned = {} ---@type table<string, boolean>

---Suggest :Agents install-hooks once per agent kind (remembered on disk).
---Hooks whose script is gone are broken, so that warning comes once per
---Nvim session instead.
---@param kind string
function M.maybe_notice(kind)
  if not M.kinds[kind] or M.installed(kind) then
    return
  end
  if M.stale(kind) then
    if not stale_warned[kind] then
      stale_warned[kind] = true
      notify.warn(
        ('%s hooks run an agents-notify that no longer exists (the plugin moved). Run :Agents install-hooks %s to fix them.'):format(
          kind,
          kind
        )
      )
    end
    return
  end
  local file = notice_file(kind)
  if vim.uv.fs_stat(file) then
    return
  end
  write(file, os.date('%Y-%m-%d') .. '\n')
  notify.info(
    ('%s hooks are not installed, so "done" is guessed from idle output. Run :Agents install-hooks %s for exact notifications.'):format(
      kind,
      kind
    )
  )
end

return M
