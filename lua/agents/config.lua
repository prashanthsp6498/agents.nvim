---@mod agents.config Defaults, merging and validation
local M = {}

---@class agents.AgentSpec
---@field cmd string|string[]      Command: list (no shell) or string (run through 'shell')
---@field layout? 'tab'|'vsplit'|'float'
---@field detect? string|string[]  Detectors: 'hook', 'osc', 'idle', 'exit'
---@field hook? 'claude'|'codex'|'devin'|false  Hook flavour; inferred from the name / executable
---@field keys? string|false       Toggle key for this agent (n and t mode)
---@field cwd? 'git_root'|'cwd'|string|fun():string
---@field env? table<string,string|false>  false removes a variable the plugin would set
---@field alt_screen? boolean     Let the agent use the terminal's alternate screen

M.defaults = {
  default = nil, ---@type string?

  agents = {
    claude = { cmd = { 'claude' } },
  },

  keys = {
    toggle = '<C-\\><C-a>',
    pick = '<leader>al',
    send = '<leader>as',
    kill = '<leader>ak',
  },

  layout = 'tab',
  vsplit = { side = 'right', width = 0.4 },
  float = { width = 0.85, height = 0.85, border = 'rounded' },

  start_insert = true,
  -- false: keep agents on the normal screen so Nvim's scrollback (k, <C-u>,
  -- search) reaches old output. A full-screen TUI on the alternate screen has
  -- no scrollback in a terminal buffer. Known switch: Claude Code.
  alt_screen = false,
  restart_on_toggle = 'ask',
  cwd = 'git_root',

  notify = {
    on = { 'done', 'needs_input', 'exit' },
    only_when_hidden = true,
    callback = nil, ---@type fun(ev: {id: string, agent: string, state: string, message: string})?
  },

  idle = { ms = 4000, min_output = 200 },

  send = {
    -- fun(sel: agents.Selection): string, formats a visual selection / range.
    -- Default: require('agents').format_selection (path:lines + fenced code).
    format = nil,
  },

  checktime = true, -- run :checktime when an agent finishes a turn
  hook_notice = true, -- one-time notice when hooks for claude/codex are missing
}

M.LAYOUTS = { tab = true, vsplit = true, float = true }
M.DETECTORS = { hook = true, osc = true, idle = true, exit = true }
M.HOOK_KINDS = { claude = true, codex = true, devin = true }

---@type table
M.options = vim.deepcopy(M.defaults)

local function is_cwd_opt(v)
  return v == nil or type(v) == 'function' or type(v) == 'string'
end

local function is_layout(v)
  return v == nil or M.LAYOUTS[v] == true
end

local function is_key(v)
  return v == nil or v == false or type(v) == 'string'
end

---Infer the hook flavour of an agent: by name, then by executable.
---@param name string
---@param spec? agents.AgentSpec  nil for an agent no longer in the config
---@return 'claude'|'codex'|nil
function M.hook_kind(name, spec)
  spec = spec or {}
  if spec.hook == false then
    return nil
  end
  if spec.hook then
    return spec.hook
  end
  if M.HOOK_KINDS[name] then
    return name
  end
  local exe = type(spec.cmd) == 'table' and spec.cmd[1] or spec.cmd and tostring(spec.cmd):match('^%s*(%S+)')
  exe = exe and vim.fs.basename(exe)
  if exe and M.HOOK_KINDS[exe] then
    return exe
  end
  return nil
end

---Executable name of a command (first word for shell strings).
---@param cmd string|string[]
---@return string?
function M.executable(cmd)
  if type(cmd) == 'table' then
    return cmd[1]
  end
  -- skip leading VAR=value assignments
  for word in tostring(cmd):gmatch('%S+') do
    if not word:match('^[%w_]+=') then
      return word
    end
  end
end

-- Environment that keeps a known agent off the alternate screen.
M.NO_ALT_SCREEN_ENV = {
  claude = { CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN = '1' },
}

---Environment for an agent's job: plugin defaults, then the agent's `env`
---(where false removes a variable).
---@param name string
---@return table<string, string>
function M.job_env(name)
  local spec = M.options.agents[name] or {}
  local env = {}
  local alt = spec.alt_screen
  if alt == nil then
    alt = M.options.alt_screen
  end
  -- by name / executable, even with hook = false
  local probe = vim.deepcopy(spec)
  probe.hook = nil
  local kind = probe.cmd and M.hook_kind(name, probe)
  if not alt and kind and M.NO_ALT_SCREEN_ENV[kind] then
    env = vim.deepcopy(M.NO_ALT_SCREEN_ENV[kind])
  end
  for k, v in pairs(spec.env or {}) do
    if v == false then
      env[k] = nil
    else
      env[k] = tostring(v)
    end
  end
  return env
end

---Detectors enabled for an agent, as a set. A session can outlive its agent's
---config (setup() run again without it); it keeps the default detectors.
---@param name string
---@return table<string, boolean>
function M.detectors(name)
  local spec = M.options.agents[name] or {}
  local list = spec.detect
  if type(list) == 'string' then
    list = { list }
  end
  if not list then
    list = M.hook_kind(name, spec) and { 'hook', 'osc', 'idle', 'exit' } or { 'osc', 'idle', 'exit' }
  end
  local set = {}
  for _, d in ipairs(list) do
    set[d] = true
  end
  return set
end

---@param user table?
---@return table
function M.setup(user)
  user = user or {}
  vim.validate('opts', user, 'table')

  local agents = user.agents
  local opts = vim.tbl_deep_extend('force', vim.deepcopy(M.defaults), user)
  -- A user agents table replaces the defaults instead of merging into them.
  if agents then
    opts.agents = vim.deepcopy(agents)
  end

  vim.validate('agents', opts.agents, 'table')
  vim.validate('keys', opts.keys, 'table')
  vim.validate('layout', opts.layout, is_layout, "'tab' | 'vsplit' | 'float'")
  vim.validate('vsplit', opts.vsplit, 'table')
  vim.validate('float', opts.float, 'table')
  vim.validate('start_insert', opts.start_insert, 'boolean')
  vim.validate('alt_screen', opts.alt_screen, 'boolean')
  vim.validate('restart_on_toggle', opts.restart_on_toggle, function(v)
    return v == true or v == false or v == 'ask'
  end, "true | false | 'ask'")
  vim.validate('cwd', opts.cwd, is_cwd_opt, "'git_root' | 'cwd' | path | function")
  vim.validate('notify', opts.notify, 'table')
  vim.validate('notify.on', opts.notify.on, 'table')
  vim.validate('notify.callback', opts.notify.callback, 'function', true)
  vim.validate('send', opts.send, 'table')
  vim.validate('send.format', opts.send.format, 'function', true)
  vim.validate('idle', opts.idle, 'table')
  vim.validate('idle.ms', opts.idle.ms, 'number')
  vim.validate('idle.min_output', opts.idle.min_output, 'number')
  for k, v in pairs(opts.keys) do
    vim.validate('keys.' .. k, v, is_key, 'string or false')
  end

  local names = {}
  for name, spec in pairs(opts.agents) do
    local p = 'agents.' .. name
    if type(spec) == 'string' then
      spec = { cmd = spec }
      opts.agents[name] = spec
    end
    vim.validate(p, spec, 'table')
    vim.validate(p .. '.cmd', spec.cmd, function(v)
      return (type(v) == 'string' and v ~= '') or (type(v) == 'table' and #v > 0)
    end, 'non-empty string or list')
    vim.validate(p .. '.layout', spec.layout, is_layout, "'tab' | 'vsplit' | 'float'")
    vim.validate(p .. '.keys', spec.keys, is_key, 'string or false')
    vim.validate(p .. '.cwd', spec.cwd, is_cwd_opt, "'git_root' | 'cwd' | path | function")
    vim.validate(p .. '.env', spec.env, 'table', true)
    vim.validate(p .. '.alt_screen', spec.alt_screen, 'boolean', true)
    vim.validate(p .. '.hook', spec.hook, function(v)
      return v == nil or v == false or M.HOOK_KINDS[v] == true
    end, "'claude' | 'codex' | 'devin' | false")
    vim.validate(p .. '.detect', spec.detect, function(v)
      if v == nil then
        return true
      end
      local list = type(v) == 'string' and { v } or v
      if type(list) ~= 'table' then
        return false
      end
      for _, d in ipairs(list) do
        if not M.DETECTORS[d] then
          return false
        end
      end
      return true
    end, "'hook' | 'osc' | 'idle' | 'exit' or a list of them")
    names[#names + 1] = name
  end

  if #names == 0 then
    error('agents.nvim: `agents` must contain at least one agent', 0)
  end
  if opts.default == nil then
    if #names == 1 then
      opts.default = names[1]
    else
      error('agents.nvim: `default` is required when more than one agent is configured', 0)
    end
  end
  if not opts.agents[opts.default] then
    error(('agents.nvim: default agent %q is not in `agents`'):format(opts.default), 0)
  end

  M.options = opts
  return opts
end

---Sorted list of configured agent names, default first.
---@return string[]
function M.agent_names()
  local names = vim.tbl_keys(M.options.agents)
  local default = M.options.default
  table.sort(names, function(a, b)
    if a == default then
      return true
    elseif b == default then
      return false
    end
    return a < b
  end)
  return names
end

---Layout of an agent (per-agent override or global).
---@param name string
function M.layout(name)
  local spec = M.options.agents[name]
  return (spec and spec.layout) or M.options.layout
end

local lsof_cache = {} ---@type table<integer, { dir: string?, at: integer }>

---Working directory of a process: /proc on Linux, lsof elsewhere (cached 1s).
---@param pid integer
---@return string?
function M.process_cwd(pid)
  local dir = vim.uv.fs_readlink('/proc/' .. pid .. '/cwd')
  if dir then
    return dir
  end
  if vim.fn.executable('lsof') ~= 1 then
    return nil
  end
  local now = vim.uv.now()
  local hit = lsof_cache[pid]
  if hit and now - hit.at < 1000 then
    return hit.dir
  end
  local out = vim.fn.system({ 'lsof', '-a', '-p', tostring(pid), '-d', 'cwd', '-Fn' })
  dir = vim.v.shell_error == 0 and out:match('\nn([^\n]+)') or nil
  lsof_cache[pid] = { dir = dir, at = now }
  return dir
end

---Where the current buffer "lives": an agent's project, a terminal's working
---directory, or a file's directory. nil for other buffers.
---@return string? dir, 'agent'|'terminal'|'file'|nil kind
function M.buffer_dir()
  local buf = vim.api.nvim_get_current_buf()
  local s = require('agents.session').from_buf(buf)
  if s then
    return s.cwd, 'agent'
  end
  local bt = vim.bo[buf].buftype
  if bt == 'terminal' then
    local pid = vim.b[buf].terminal_job_pid
    local dir = pid and M.process_cwd(pid)
    if dir and vim.fn.isdirectory(dir) == 1 then
      return dir, 'terminal'
    end
  elseif bt == '' then
    local name = vim.api.nvim_buf_get_name(buf)
    if name ~= '' and not name:match('^%a[%w+.-]*://') then
      local dir = vim.fs.dirname(vim.fn.fnamemodify(name, ':p'))
      if vim.fn.isdirectory(dir) == 1 then
        return dir, 'file'
      end
    end
  end
end

---Resolve the project directory for an agent.
---
---'git_root' follows the current buffer, not just :pwd: the git root of a
---terminal's working directory or a file's directory. A terminal outside git
---uses its own directory; anything else falls back to the git root of
---getcwd(), then getcwd().
---@param name string
---@return string
function M.resolve_cwd(name)
  local spec = M.options.agents[name] or {}
  local c = spec.cwd
  if c == nil then
    c = M.options.cwd
  end
  if type(c) == 'function' then
    c = c()
  end
  local here = vim.fn.getcwd()
  local dir
  if c == 'git_root' then
    local bdir, kind = M.buffer_dir()
    if kind == 'agent' then
      dir = bdir
    else
      dir = (bdir and vim.fs.root(bdir, '.git'))
        or (kind == 'terminal' and bdir)
        or vim.fs.root(here, '.git')
        or here
    end
  elseif c == 'cwd' or c == nil or c == '' then
    dir = here
  else
    dir = vim.fn.fnamemodify(vim.fs.normalize(c), ':p')
  end
  dir = vim.fs.normalize(dir)
  if #dir > 1 then
    dir = dir:gsub('/$', '')
  end
  return dir
end

return M
