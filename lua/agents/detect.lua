---@mod agents.detect Turn-completion detection: hook, osc, idle, exit
local config = require('agents.config')
local session = require('agents.session')
local notify = require('agents.notify')
local status = require('agents.status')

local M = {}

local uv = vim.uv or vim.loop
local DEBOUNCE_MS = 2000
local augroup = vim.api.nvim_create_augroup('agents.detect', { clear = true })

local USER_EVENTS = {
  starting = 'AgentsStarted',
  done = 'AgentsDone',
  needs_input = 'AgentsNeedsInput',
  exited = 'AgentsExited',
}

---@param s agents.Session
---@param state string
local function fire_user(s, state)
  local pattern = USER_EVENTS[state]
  if not pattern then
    return
  end
  pcall(vim.api.nvim_exec_autocmds, 'User', {
    pattern = pattern,
    modeline = false,
    data = { id = s.id, agent = s.agent, name = s.label, state = state, cwd = s.cwd, bufnr = s.bufnr },
  })
end

---@param s agents.Session
local function stop_timer(s)
  if s.timer then
    s.timer:stop()
  end
end

---Hook events are trusted for this session (installed, or already received).
---@param s agents.Session
local function hooks_active(s)
  return s.hooks == true
end

---Change a session's state, update badges, notify and fire User events.
---@param s agents.Session
---@param state agents.State
---@param source? string  'hook' | 'osc' | 'idle' | 'exit' | 'input' | 'start'
function M.set_state(s, state, source)
  if session.get(s.id) ~= s then
    return
  end
  local prev = s.status
  if prev == 'exited' and state ~= 'exited' then
    return
  end
  local now = uv.now()

  -- an already-reported done from a reliable source wins over the heuristic
  if state == 'done' and source == 'idle' and prev == 'done' then
    return
  end

  s.status = state
  s.source = source
  s.seen = session.is_current(s)
  if state ~= 'working' then
    s.armed = false
    stop_timer(s)
  end
  status.redraw()

  if state == prev and state ~= 'done' then
    return
  end

  if state == 'done' then
    -- at most one 'done' per session per DEBOUNCE_MS (hook + idle firing together)
    if s.last_done_notify and now - s.last_done_notify < DEBOUNCE_MS then
      return
    end
    s.last_done_notify = now
    if config.options.checktime then
      pcall(vim.cmd.checktime)
    end
    notify.state(s, 'done')
  elseif state == 'needs_input' then
    notify.state(s, 'needs_input')
  elseif state == 'exited' then
    notify.state(s, 'exit')
  end
  fire_user(s, state)
end

-- hook ----------------------------------------------------------------------

local HOOK_KINDS = {
  done = 'done',
  stop = 'done',
  needs_input = 'needs_input',
  notification = 'needs_input',
  working = 'working',
  prompt = 'working',
}

---Entry point for bin/agents-notify (over RPC). Unknown ids are ignored.
---@param id string|integer
---@param kind string
function M.event(id, kind)
  vim.schedule(function()
    local s = session.get(id)
    if not s then
      return
    end
    local state = HOOK_KINDS[tostring(kind)]
    if not state then
      return
    end
    s.hooks = true
    -- Claude's Notification hook also fires for "waiting for your input" after
    -- a finished turn; that is not a permission request.
    if state == 'needs_input' and s.status == 'done' then
      return
    end
    if state == 'working' then
      s.input_pending = false
      s.armed = true
      s.bytes = 0
    end
    M.set_state(s, state, 'hook')
  end)
  return 0
end

-- osc -----------------------------------------------------------------------

-- Phrases agents use when they wait for the user (lowercase Lua patterns).
-- Kept specific: a turn-complete notification can carry the agent's last
-- message, and "added input validation" is not a question.
M.NEEDS_INPUT_PATTERNS = {
  '^approval requested', -- Codex: "Approval requested: <command>" / "... by <server>"
  '^codex wants to', -- Codex: "Codex wants to edit <file>"
  'needs your permission', -- Claude: "Claude needs your permission to use Bash"
  'needs your approval',
  'needs your input',
  'waiting for your input', -- Claude's idle reminder (ignored after a finished turn)
}

---Classify the text of a desktop-notification escape.
---@param msg string
---@return 'done'|'needs_input'|nil
function M.classify(msg)
  local lower = vim.trim(msg:lower())
  for _, p in ipairs(M.NEEDS_INPUT_PATTERNS) do
    if lower:find(p) then
      return 'needs_input'
    end
  end
  return 'done'
end

---Parse an OSC sequence into a notification body (nil if not a notification).
---@param seq string
---@return string?
function M.parse_osc(seq)
  local payload = seq:match('^\27%](.*)$')
  if not payload then
    return nil
  end
  payload = payload:gsub('\27\\$', ''):gsub('\7$', '')
  local code, rest = payload:match('^(%d+);(.*)$')
  if code == '9' then
    -- OSC 9;4 is ConEmu progress reporting, not a notification
    if rest:match('^4;') or rest:match('^%d+;') then
      return nil
    end
    return rest
  elseif code == '777' then
    local body = rest:match('^notify;[^;]*;(.*)$')
    return body or rest:match('^notify;(.*)$')
  end
  return nil
end

---@param s agents.Session
---@param seq string
function M.on_osc(s, seq)
  if not config.detectors(s.agent).osc then
    return
  end
  local body = M.parse_osc(seq)
  if not body then
    return
  end
  local state = M.classify(body)
  if not state then
    return
  end
  s.osc_seen = true
  if state == 'needs_input' and s.status == 'done' and s.source ~= 'idle' then
    return
  end
  -- With hooks, "done" is exact and comes from them. A notification whose
  -- wording we do not know would otherwise read as done (Devin's are not
  -- documented); it may still add "needs input" (Codex approvals).
  if state == 'done' and hooks_active(s) then
    return
  end
  M.set_state(s, state, 'osc')
end

-- idle ----------------------------------------------------------------------

---@param s agents.Session
local function idle_enabled(s)
  return config.detectors(s.agent).idle and not hooks_active(s) and not s.osc_seen
end

---@param s agents.Session
local function arm_timer(s)
  if not idle_enabled(s) then
    return
  end
  if not s.timer then
    s.timer = assert(uv.new_timer())
  end
  s.timer:stop()
  s.timer:start(
    config.options.idle.ms,
    0,
    vim.schedule_wrap(function()
      if session.get(s.id) ~= s or not s.armed then
        return
      end
      if s.bytes >= config.options.idle.min_output and s.status == 'working' then
        M.set_state(s, 'done', 'idle')
      end
    end)
  )
end

---Terminal output arrived.
---@param s agents.Session
---@param bytes integer
function M.on_output(s, bytes)
  s.last_output_at = uv.now()
  s.bytes = s.bytes + bytes
  if s.status == 'exited' then
    return
  end
  if s.input_pending then
    s.input_pending = false
    s.armed = true
    if s.status ~= 'working' then
      M.set_state(s, 'working', 'input')
    end
  end
  if s.armed and s.status == 'working' then
    arm_timer(s)
  end
end

---A key was typed into the agent's terminal.
---@param s agents.Session
---@param key string
function M.on_input(s, key)
  if s.status == 'exited' then
    return
  end
  -- Enter submits a prompt; any key answers a permission question.
  if key == '\r' or key == '\n' then
    s.bytes = 0
    s.input_pending = true
  elseif s.status == 'needs_input' then
    s.input_pending = true
  end
  if s.armed then
    arm_timer(s)
  end
end

-- exit ----------------------------------------------------------------------

---@param s agents.Session
---@param code integer
function M.on_exit(s, code)
  s.exit_code = code
  s.armed = false
  stop_timer(s)
  M.set_state(s, 'exited', 'exit')
end

-- wiring --------------------------------------------------------------------

---Attach detectors to a freshly started session.
---@param s agents.Session
function M.attach(s)
  local buf = s.bufnr
  local d = config.detectors(s.agent)
  local kind = config.hook_kind(s.agent, config.options.agents[s.agent])
  s.hooks = false
  if d.hook and kind and vim.v.servername ~= '' then
    local ok, hooks = pcall(require, 'agents.hooks')
    s.hooks = ok and hooks.installed(kind) or false
  end

  vim.api.nvim_buf_attach(buf, false, {
    on_lines = function(_, b, _, first, _, new_last)
      local cur = session.from_buf(b)
      if not cur then
        return true -- detach
      end
      local n = 0
      for _, line in ipairs(vim.api.nvim_buf_get_lines(b, first, new_last, false)) do
        n = n + #line
      end
      if n > 0 then
        M.on_output(cur, n)
      end
    end,
  })

  vim.api.nvim_create_autocmd('TermRequest', {
    group = augroup,
    buffer = buf,
    callback = function(args)
      local cur = session.from_buf(args.buf)
      if not cur then
        return true
      end
      local seq = type(args.data) == 'table' and args.data.sequence or args.data
      if type(seq) == 'string' then
        M.on_osc(cur, seq)
      end
    end,
  })

  fire_user(s, 'starting')
end

local key_ns
local after_escape = false
function M.setup()
  if key_ns then
    return
  end
  key_ns = vim.api.nvim_create_namespace('agents.keys')
  vim.on_key(function(_, typed)
    if not typed or typed == '' then
      return
    end
    if vim.api.nvim_get_mode().mode ~= 't' then
      after_escape = false
      return
    end
    -- <C-\> is Nvim's terminal escape prefix: it and the key after it
    -- (<C-n>, <C-o>, the toggle mapping) never reach the agent.
    local escape = after_escape
    after_escape = typed:sub(-1) == '\28'
    if escape or typed:find('\28', 1, true) then
      return
    end
    local s = session.from_buf()
    if s then
      M.on_input(s, typed)
    end
  end, key_ns)
end

return M
