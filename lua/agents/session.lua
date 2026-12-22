---@mod agents.session Registry of running agent sessions
local config = require('agents.config')

local M = {}

---@alias agents.State 'starting'|'working'|'done'|'needs_input'|'exited'

---@class agents.Session
---@field id string            Session id, passed to the agent as $AGENTS_NVIM_ID
---@field agent string         Agent name from setup()
---@field instance integer     1 for the first session of an agent in a project, 2.. for :Agents new
---@field label string         Display name: agent, or agent#instance for extra instances
---@field cwd string           Resolved project directory
---@field key string           Registry key: agent, cwd and instance
---@field used integer          Last time the user started / showed it (for "most recent")
---@field bufnr integer
---@field job_id integer
---@field win integer?         Window of a vsplit / float layout
---@field tabpage integer?     Tab of a tab layout
---@field layout string
---@field status agents.State
---@field source string?       Detector that set the current status
---@field seen boolean         The user has looked at the current status
---@field exit_code integer?
---@field last_output_at integer?
---@field prev_tab integer?
---@field prev_win integer?
---@field view table?         winsaveview() if toggled away from Normal mode; nil: return to the input
---@field hooks boolean        Hook events are expected / have arrived
---@field osc_seen boolean
---@field bytes integer        Output bytes since the last submitted prompt
---@field input_pending boolean User submitted input; next output means 'working'
---@field armed boolean         A turn is in progress; idle may report its end
---@field last_done_notify integer?
---@field shown_exited boolean  The exited buffer has been shown once
---@field timer uv.uv_timer_t?

---@type table<string, agents.Session>  by key
M.by_key = {}
---@type table<string, agents.Session>  by id
M.by_id = {}

local counter = 0
local clock = 0

function M.next_id()
  counter = counter + 1
  return tostring(counter)
end

---@param agent string
---@param cwd string
---@param instance integer
function M.key(agent, cwd, instance)
  return agent .. '\0' .. cwd .. '\0' .. instance
end

---@param agent string
---@param instance integer
function M.label(agent, instance)
  return instance == 1 and agent or (agent .. '#' .. instance)
end

---Split "claude" / "claude#2" into a configured agent and an instance.
---@param name string
---@return string? agent, integer? instance  instance is nil for a bare name
function M.parse(name)
  if config.options.agents[name] then
    return name, nil
  end
  local agent, n = name:match('^(.+)#(%d+)$')
  n = tonumber(n)
  if agent and config.options.agents[agent] and n and n >= 1 then
    return agent, n
  end
  return nil, nil
end

---Mark a session as the one used most recently.
---@param s agents.Session
function M.touch(s)
  clock = clock + 1
  s.used = clock
end

---Instances of an agent in a project, by instance number.
---@param agent string
---@param cwd string
---@return agents.Session[]
function M.instances(agent, cwd)
  local list = {}
  for _, s in pairs(M.by_key) do
    if s.agent == agent and s.cwd == cwd then
      list[#list + 1] = s
    end
  end
  table.sort(list, function(a, b)
    return a.instance < b.instance
  end)
  return list
end

---A session of an agent in a project: the given instance, or the most
---recently used one.
---@param agent string
---@param cwd string
---@param instance? integer
---@return agents.Session?
function M.find(agent, cwd, instance)
  if instance then
    return M.by_key[M.key(agent, cwd, instance)]
  end
  local best
  for _, s in ipairs(M.instances(agent, cwd)) do
    if not best or (s.used or 0) > (best.used or 0) then
      best = s
    end
  end
  return best
end

---Lowest instance number not in use for an agent in a project.
---@param agent string
---@param cwd string
---@return integer
function M.free_instance(agent, cwd)
  local n = 1
  while M.by_key[M.key(agent, cwd, n)] do
    n = n + 1
  end
  return n
end

---@param id string|integer
---@return agents.Session?
function M.get(id)
  return M.by_id[tostring(id)]
end

---Session that owns a buffer.
---@param buf integer?
---@return agents.Session?
function M.from_buf(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local id = vim.b[buf].agent_id
  local s = id and M.by_id[tostring(id)]
  if s and s.bufnr == buf then
    return s
  end
end

---All sessions, sorted by agent name, cwd, instance.
---@return agents.Session[]
function M.all()
  local list = vim.tbl_values(M.by_key)
  table.sort(list, function(a, b)
    if a.agent ~= b.agent then
      return a.agent < b.agent
    elseif a.cwd ~= b.cwd then
      return a.cwd < b.cwd
    end
    return a.instance < b.instance
  end)
  return list
end

---@param s agents.Session
function M.alive(s)
  return s.status ~= 'exited' and s.job_id and s.job_id > 0 and vim.fn.jobwait({ s.job_id }, 0)[1] == -1
end

---Window currently showing the session's buffer, preferring the current tab.
---@param s agents.Session
---@return integer?
function M.visible_win(s)
  if not vim.api.nvim_buf_is_valid(s.bufnr) then
    return nil
  end
  local cur = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(cur) == s.bufnr then
    return cur
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(w) == s.bufnr then
      return w
    end
  end
end

---The agent's window is the current window.
---@param s agents.Session
function M.is_current(s)
  return vim.api.nvim_get_current_buf() == s.bufnr
end

---Reasons the agent cannot start, or nil.
---@param agent string
---@param cwd string
---@return string?
function M.check(agent, cwd)
  local spec = config.options.agents[agent]
  if not spec then
    return ('unknown agent %q'):format(agent)
  end
  local exe = config.executable(spec.cmd)
  if not exe or vim.fn.executable(exe) ~= 1 then
    return ('%s: command not found: %s'):format(agent, exe or '?')
  end
  if vim.fn.isdirectory(cwd) ~= 1 then
    return ('%s: directory does not exist: %s'):format(agent, cwd)
  end
end

---Start the agent job in the current window, which must show an empty buffer.
---@param agent string
---@param cwd string
---@param handlers { on_exit: fun(s: agents.Session, code: integer) }
---@param instance? integer  default 1; an existing instance is restarted in place
---@return agents.Session? session, string? err
function M.start(agent, cwd, handlers, instance)
  local err = M.check(agent, cwd)
  if err then
    return nil, err
  end
  local spec = config.options.agents[agent]
  local exe = config.executable(spec.cmd)

  instance = instance or 1
  local key = M.key(agent, cwd, instance)
  local label = M.label(agent, instance)
  -- a restart reuses the session table; leave it untouched until the job runs
  local s = M.by_key[key] or {} ---@type agents.Session
  local id = M.next_id()

  local env = vim.tbl_extend('force', config.job_env(agent), {
    AGENTS_NVIM_ID = id,
    AGENTS_NVIM_BIN = vim.v.progpath,
  })

  local buf = vim.api.nvim_get_current_buf()
  local ok, job = pcall(vim.fn.jobstart, spec.cmd, {
    term = true,
    cwd = cwd,
    env = env,
    on_exit = function(_, code)
      vim.schedule(function()
        -- ignore exits of a job that has since been replaced
        if M.by_id[id] == s then
          handlers.on_exit(s, code)
        end
      end)
    end,
  })
  if not ok or job <= 0 then
    return nil, ('%s: failed to start %s%s'):format(label, exe, ok and '' or (': ' .. tostring(job)))
  end

  if s.id then
    M.by_id[s.id] = nil
  end
  s.id = id
  s.agent = agent
  s.instance = instance
  s.label = label
  s.cwd = cwd
  s.key = key
  s.layout = config.layout(agent)
  s.status = 'starting'
  s.source = nil
  s.seen = true
  s.exit_code = nil
  s.bytes = 0
  s.input_pending = false
  s.armed = false
  s.osc_seen = false
  s.shown_exited = false
  s.last_output_at = nil
  s.last_done_notify = nil
  s.bufnr = buf
  s.job_id = job
  M.by_key[key] = s
  M.by_id[id] = s
  M.touch(s)

  vim.b[buf].agent_id = id
  vim.b[buf].agent_name = s.label
  vim.bo[buf].bufhidden = 'hide'
  M.name_buffer(s)
  return s
end

---Give the terminal buffer a readable, unique name: agents://<label>[ (<dir>)].
---@param s agents.Session
function M.name_buffer(s)
  local base = 'agents://' .. s.label
  local candidates = { base, ('%s (%s)'):format(base, vim.fs.basename(s.cwd)), ('%s #%s'):format(base, s.id) }
  local taken = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if b ~= s.bufnr then
      taken[vim.api.nvim_buf_get_name(b)] = true
    end
  end
  for _, name in ipairs(candidates) do
    if not taken[name] then
      pcall(vim.api.nvim_buf_set_name, s.bufnr, name)
      return
    end
  end
end

---Forget a session (does not touch the job or buffer).
---@param s agents.Session
function M.remove(s)
  if s.timer then
    s.timer:stop()
    if not s.timer:is_closing() then
      s.timer:close()
    end
    s.timer = nil
  end
  if M.by_key[s.key] == s then
    M.by_key[s.key] = nil
  end
  if M.by_id[s.id] == s then
    M.by_id[s.id] = nil
  end
end

---Stop the job and wipe the buffer.
---@param s agents.Session
function M.kill(s)
  M.remove(s)
  if s.job_id and s.job_id > 0 then
    pcall(vim.fn.jobstop, s.job_id)
  end
  if vim.api.nvim_buf_is_valid(s.bufnr) then
    pcall(vim.api.nvim_buf_delete, s.bufnr, { force = true })
  end
end

---Reset the registry (tests).
function M._reset()
  for _, s in pairs(M.by_key) do
    M.kill(s)
  end
  M.by_key, M.by_id = {}, {}
end

return M
