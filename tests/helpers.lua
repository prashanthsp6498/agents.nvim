local M = {}

M.root = vim.env.AGENTS_TEST_ROOT
M.fake = M.root .. '/tests/fake_agent.sh'

-- keep tests away from the real ~/.claude and ~/.codex
M.tmp = vim.fn.tempname()
vim.fn.mkdir(M.tmp, 'p')
vim.env.CLAUDE_CONFIG_DIR = M.tmp .. '/claude'
vim.env.CODEX_HOME = M.tmp .. '/codex'
vim.env.XDG_STATE_HOME = M.tmp .. '/state'

---@type { msg: string, level: integer, opts: table }[]
M.notes = {}
vim.notify = function(msg, level, opts)
  table.insert(M.notes, { msg = msg, level = level, opts = opts })
end

function M.eq(expected, actual, msg)
  if not vim.deep_equal(expected, actual) then
    error(
      ('%sexpected %s, got %s'):format(msg and (msg .. ': ') or '', vim.inspect(expected), vim.inspect(actual)),
      2
    )
  end
end

function M.ok(v, msg)
  if not v then
    error(msg or 'expected truthy value', 2)
  end
end

---@param fn fun(): any
---@param msg? string
---@param ms? integer
function M.wait(fn, msg, ms)
  if not vim.wait(ms or 5000, fn, 20) then
    error('timed out waiting for ' .. (msg or 'condition'), 2)
  end
end

---Notifications whose message contains `text`.
function M.notes_with(text)
  return vim.tbl_filter(function(n)
    return n.msg:find(text, 1, true) ~= nil
  end, M.notes)
end

function M.setup(opts)
  opts = vim.tbl_deep_extend('force', {
    agents = {
      fake = { cmd = { 'sh', M.fake }, env = { AGENTS_TEST_ROOT = M.root } },
    },
    start_insert = false,
    restart_on_toggle = true,
    cwd = 'cwd',
    hook_notice = false,
  }, opts or {})
  require('agents').setup(opts)
  return opts
end

---Wait until the fake agent printed its banner.
function M.ready(s)
  M.wait(function()
    return table.concat(vim.api.nvim_buf_get_lines(s.bufnr, 0, -1, false), '\n'):find('fake agent ready') ~= nil
  end, 'agent banner')
end

---Send a line to the fake agent.
function M.say(s, line)
  vim.api.nvim_chan_send(s.job_id, line .. '\r')
end

function M.buftext(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
end

function M.reset()
  require('agents.session')._reset()
  vim.cmd('silent! tabonly!')
  vim.cmd('silent! only!')
  vim.cmd('silent! enew!')
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if b ~= vim.api.nvim_get_current_buf() then
      pcall(vim.api.nvim_buf_delete, b, { force = true })
    end
  end
  M.notes = {}
end

return M
