---@mod agents.notify Notifications through vim.notify
local config = require('agents.config')
local session = require('agents.session')

local M = {}

local LEVELS = {
  done = vim.log.levels.INFO,
  needs_input = vim.log.levels.WARN,
  exit = vim.log.levels.INFO,
}

---@param s agents.Session
---@param kind 'done'|'needs_input'|'exit'
function M.message(s, kind)
  if kind == 'done' then
    return s.source == 'idle' and ('%s: idle (probably done)'):format(s.label) or ('%s: done'):format(s.label)
  elseif kind == 'needs_input' then
    return ('%s: needs input'):format(s.label)
  else
    return ('%s: exited (code %s)'):format(s.label, tostring(s.exit_code))
  end
end

---Notify about a state change, following the notify.* rules.
---@param s agents.Session
---@param kind 'done'|'needs_input'|'exit'
---@return boolean sent
function M.state(s, kind)
  local opts = config.options.notify
  if not vim.tbl_contains(opts.on, kind) then
    return false
  end
  if opts.only_when_hidden and session.is_current(s) then
    return false
  end
  local msg = M.message(s, kind)
  local level = LEVELS[kind]
  if kind == 'exit' and s.exit_code ~= 0 then
    level = vim.log.levels.WARN
  end
  vim.notify(msg, level, { title = 'agents: ' .. s.label })
  if opts.callback then
    local ok, err = pcall(opts.callback, { id = s.id, agent = s.agent, name = s.label, state = kind, message = msg, cwd = s.cwd })
    if not ok then
      M.error('notify.callback failed: ' .. tostring(err))
    end
  end
  return true
end

---@param msg string
function M.error(msg)
  vim.notify(msg, vim.log.levels.ERROR, { title = 'agents' })
end

---@param msg string
function M.info(msg)
  vim.notify(msg, vim.log.levels.INFO, { title = 'agents' })
end

---@param msg string
function M.warn(msg)
  vim.notify(msg, vim.log.levels.WARN, { title = 'agents' })
end

return M
