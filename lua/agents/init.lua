---@mod agents agents.nvim: toggle CLI coding agents and know when they are done
local config = require('agents.config')
local session = require('agents.session')
local detect = require('agents.detect')
local notify = require('agents.notify')
local status = require('agents.status')
local ui = require('agents.ui')

local api = vim.api
local M = {}

M.did_setup = false

-- Lua API -------------------------------------------------------------------

---Toggle the default or a named agent.
---@param name? string
function M.toggle(name)
  return ui.toggle(name)
end

---Show (or start) an agent without toggling it away.
---@param name? string
function M.open(name)
  return ui.open(name)
end

---Choose an agent with vim.ui.select.
function M.pick()
  return ui.pick()
end

---Start another instance of an agent in the current project (claude#2, ...).
---@param name? string  default: the agent in the current window, else the default agent
function M.new(name)
  return ui.new(name)
end

---Find the session targeted by a name or id: explicit name/id, else the
---agent in the current window, else the default agent of this project.
---@param name? string
---@return agents.Session?
function M.target(name)
  if name and session.get(name) then
    return session.get(name)
  end
  if not name then
    local cur = session.from_buf()
    if cur then
      return cur
    end
  end
  local agent, instance = session.parse(name or config.options.default)
  if not agent then
    return nil
  end
  return (ui.current_session(agent, instance))
end

---Bracketed paste wrapper for multi-line text.
---@param text string
local function paste(text)
  if text:find('\n') then
    return '\27[200~' .. text .. '\27[201~'
  end
  return text
end

---Path of `buf` as the agent should see it: relative to the agent's project
---when the file is inside it, else shortened with ~. nil without a file.
---@param buf integer
---@param cwd string
---@return string?
local function agent_path(buf, cwd)
  local file = api.nvim_buf_get_name(buf)
  if file == '' or session.from_buf(buf) or vim.bo[buf].buftype ~= '' then
    return nil
  end
  file = vim.fs.normalize(vim.fn.fnamemodify(file, ':p'))
  return vim.fs.relpath(cwd, file) or vim.fn.fnamemodify(file, ':~')
end

---@class agents.Selection
---@field path string?       File path, relative to the agent's project (nil: no file)
---@field abs_path string?   Absolute file path
---@field start_line integer
---@field end_line integer
---@field text string        Selected text
---@field filetype string

---Default format for a selection: `path:start-end`, then the code in a fence.
---@param sel agents.Selection
---@return string
function M.format_selection(sel)
  local out = {}
  if sel.path then
    out[#out + 1] = sel.start_line == sel.end_line and ('%s:%d'):format(sel.path, sel.start_line)
      or ('%s:%d-%d'):format(sel.path, sel.start_line, sel.end_line)
  end
  -- a fence longer than any backtick run in the code
  local fence = '```'
  while sel.text:find(fence, 1, true) do
    fence = fence .. '`'
  end
  out[#out + 1] = fence .. sel.filetype
  out[#out + 1] = sel.text
  out[#out + 1] = fence
  return table.concat(out, '\n') .. '\n'
end

---Send text to an agent. Without text: `@<file path>` of the current buffer.
---@param text? string
---@param name? string
---@return boolean sent
function M.send(text, name)
  local s = M.target(name)
  if not text then
    local cwd = s and s.cwd or config.resolve_cwd(name or config.options.default)
    local rel = agent_path(api.nvim_get_current_buf(), cwd)
    if not rel then
      notify.error('send: the current buffer has no file')
      return false
    end
    text = '@' .. rel .. ' '
  end
  if not s or not session.alive(s) then
    notify.error(
      ('send: %s is not running; start it first with :Agents toggle %s'):format(
        name or config.options.default,
        name or ''
      )
    )
    return false
  end
  api.nvim_chan_send(s.job_id, paste(text))
  if not session.is_current(s) then
    s.view = nil -- go to the input, where the text landed
    ui.show(s)
  end
  return true
end

---Send lines of a buffer with their location: path, line range and content,
---formatted by `send.format` (default |agents.format_selection()|).
---@param opts { buf?: integer, start_line: integer, end_line: integer, text?: string }
---  text: the selected text (default: the whole lines)
---@param name? string
---@return boolean sent
function M.send_selection(opts, name)
  local buf = opts.buf or api.nvim_get_current_buf()
  local s = M.target(name)
  local cwd = s and s.cwd or config.resolve_cwd(name or config.options.default)
  local text = opts.text
    or table.concat(api.nvim_buf_get_lines(buf, opts.start_line - 1, opts.end_line, false), '\n')
  local file = api.nvim_buf_get_name(buf)
  local path = agent_path(buf, cwd)
  local sel = {
    path = path,
    abs_path = path and vim.fs.normalize(vim.fn.fnamemodify(file, ':p')) or nil,
    start_line = opts.start_line,
    end_line = opts.end_line,
    text = text,
    filetype = vim.bo[buf].filetype,
  }
  local format = config.options.send.format or M.format_selection
  local ok, out = pcall(format, sel)
  if not ok or type(out) ~= 'string' then
    notify.error('send.format failed: ' .. tostring(ok and 'it must return a string' or out))
    return false
  end
  return M.send(out, name)
end

---The current visual selection as send_selection() options.
---@return { start_line: integer, end_line: integer, text: string }
local function visual_selection()
  local a, b = vim.fn.getpos('v'), vim.fn.getpos('.')
  local lines = vim.fn.getregion(a, b, { type = vim.fn.mode() })
  return {
    start_line = math.min(a[2], b[2]),
    end_line = math.max(a[2], b[2]),
    text = table.concat(lines, '\n'),
  }
end

---Stop a session and wipe its buffer.
---@param name? string  agent name, instance (claude#2) or session id; default: current / default agent
---@return boolean killed
function M.kill(name)
  local s = M.target(name)
  if not s then
    notify.warn(('kill: no running session for %s'):format(name or config.options.default))
    return false
  end
  session.kill(s)
  status.redraw()
  notify.info(('%s: killed'):format(s.label))
  return true
end

---Sessions and their states.
---@param opts? { print?: boolean }
---@return { id: string, name: string, agent: string, instance: integer, cwd: string, state: string, label: string, bufnr: integer }[]
function M.list(opts)
  local out = {}
  for _, s in ipairs(session.all()) do
    out[#out + 1] = {
      id = s.id,
      name = s.label,
      agent = s.agent,
      instance = s.instance,
      cwd = s.cwd,
      state = s.status,
      label = status.label(s),
      bufnr = s.bufnr,
    }
  end
  if opts and opts.print then
    if #out == 0 then
      print('agents: no sessions')
    end
    for _, e in ipairs(out) do
      print(('%-3s %-12s %-14s %s'):format(e.id, e.name, e.label, vim.fn.fnamemodify(e.cwd, ':~')))
    end
  end
  return out
end

---Write hook config for an agent, after a review of the change.
---@param name string  agent name, or 'claude' / 'codex'
---@param opts? { yes?: boolean, on_done?: fun(written: boolean) }
---@return boolean? written  nil while the review window is open
function M.install_hooks(name, opts)
  if not name or name == '' then
    return notify.error('install-hooks: which agent? (claude, codex or devin)')
  end
  local spec = config.options.agents[name]
  local kind = spec and config.hook_kind(name, spec) or name
  return require('agents.hooks').install(kind, opts)
end

---Entry point for hooks over RPC (bin/agents-notify).
---@param id string
---@param kind string
function M.event(id, kind)
  return detect.event(id, kind)
end

---Statusline component.
---@param opts? { hl?: boolean, all?: boolean, sep?: string }
function M.statusline(opts)
  return status.statusline(opts)
end

---Tabline that names agent tabs.
function M.tabline()
  return status.tabline()
end

-- :Agents -------------------------------------------------------------------

local subcommands = {}

subcommands.toggle = function(args)
  M.toggle(args[1])
end
subcommands.open = function(args)
  M.open(args[1])
end
subcommands.pick = function()
  M.pick()
end
subcommands.new = function(args)
  M.new(args[1])
end
subcommands.send = function(args, cmd)
  if #args > 0 then
    return M.send(table.concat(args, ' '))
  end
  if cmd.range > 0 then
    local sel = { start_line = cmd.line1, end_line = cmd.line2 }
    -- :'<,'> keeps the exact (charwise / blockwise) visual selection
    if cmd.line1 == vim.fn.line("'<") and cmd.line2 == vim.fn.line("'>") then
      local lines = vim.fn.getregion(vim.fn.getpos("'<"), vim.fn.getpos("'>"), { type = vim.fn.visualmode() })
      sel.text = table.concat(lines, '\n')
    end
    return M.send_selection(sel)
  end
  M.send()
end
subcommands.kill = function(args)
  M.kill(args[1])
end
subcommands.list = function()
  M.list({ print = true })
end
subcommands['install-hooks'] = function(args)
  M.install_hooks(args[1])
end

local function complete(arglead, line)
  local words = vim.split(line:sub(1, #line - #arglead), '%s+', { trimempty = true })
  local n = #words -- words before the one being completed (incl. "Agents")
  local candidates
  if n <= 1 then
    candidates = vim.tbl_keys(subcommands)
  elseif n == 2 then
    local sub = words[2]
    if sub == 'new' then
      candidates = config.agent_names()
    elseif sub == 'toggle' or sub == 'open' or sub == 'kill' then
      local set = {}
      for _, name in ipairs(sub == 'kill' and {} or config.agent_names()) do
        set[name] = true
      end
      for _, s in ipairs(session.all()) do
        set[s.agent] = true
        set[s.label] = true
        if sub == 'kill' then
          set[s.id] = true
        end
      end
      candidates = vim.tbl_keys(set)
    elseif sub == 'install-hooks' then
      candidates = { 'claude', 'codex', 'devin' }
      for _, name in ipairs(config.agent_names()) do
        if config.hook_kind(name, config.options.agents[name]) and not vim.tbl_contains(candidates, name) then
          candidates[#candidates + 1] = name
        end
      end
    end
  end
  candidates = candidates or {}
  table.sort(candidates)
  return vim.tbl_filter(function(c)
    return vim.startswith(c, arglead)
  end, candidates)
end

local function create_command()
  api.nvim_create_user_command('Agents', function(cmd)
    local args = vim.deepcopy(cmd.fargs)
    local sub = table.remove(args, 1) or 'toggle'
    local fn = subcommands[sub]
    if not fn then
      return notify.error(('unknown subcommand %q'):format(sub))
    end
    fn(args, cmd)
  end, {
    nargs = '*',
    range = true,
    complete = complete,
    desc = 'agents.nvim: toggle | open | new | pick | send | kill | list | install-hooks',
  })
end

-- keymaps -------------------------------------------------------------------

local mapped = {} ---@type { modes: string[], lhs: string }[]

local function map(modes, lhs, rhs, desc)
  if not lhs or lhs == false or lhs == '' then
    return
  end
  vim.keymap.set(modes, lhs, rhs, { desc = desc, silent = true })
  mapped[#mapped + 1] = { modes = modes, lhs = lhs }
end

local function create_keymaps()
  for _, m in ipairs(mapped) do
    pcall(vim.keymap.del, m.modes, m.lhs)
  end
  mapped = {}
  local keys = config.options.keys
  map({ 'n', 't' }, keys.toggle, function()
    M.toggle()
  end, 'Agents: toggle default agent')
  map('n', keys.pick, M.pick, 'Agents: pick an agent')
  map('n', keys.send, function()
    M.send()
  end, 'Agents: send file path to agent')
  map('x', keys.send, function()
    local sel = visual_selection()
    api.nvim_feedkeys(api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
    M.send_selection(sel)
  end, 'Agents: send selection (path, lines, code) to agent')
  map('n', keys.kill, function()
    M.kill()
  end, 'Agents: kill current agent')
  for name, spec in pairs(config.options.agents) do
    map({ 'n', 't' }, spec.keys, function()
      M.toggle(name)
    end, 'Agents: toggle ' .. name)
  end
end

-- autocmds ------------------------------------------------------------------

local function stop_all(wait)
  local jobs = {}
  for _, s in ipairs(session.all()) do
    session.remove(s) -- no exit notifications while quitting
    if s.job_id and s.job_id > 0 then
      pcall(vim.fn.jobstop, s.job_id)
      jobs[#jobs + 1] = s.job_id
    end
  end
  if wait and #jobs > 0 then
    pcall(vim.fn.jobwait, jobs, wait)
  end
end

local function has_modified_file_buffers()
  for _, b in ipairs(api.nvim_list_bufs()) do
    if vim.bo[b].modified and vim.bo[b].buftype == '' and vim.bo[b].buflisted then
      return true
    end
  end
  return false
end

---Make the pending :quit / :qall fail. Autocmds cannot cancel a quit, but Nvim
---refuses to exit while a buffer is modified, and it checks after ExitPre.
---A modified guard buffer, removed on the next tick, does that.
---@param who string
local function block_quit(who)
  local buf = api.nvim_create_buf(true, false)
  pcall(api.nvim_buf_set_name, buf, ('agents://%s is working'):format(who))
  vim.bo[buf].modified = true
  vim.schedule(function()
    if api.nvim_buf_is_valid(buf) then
      pcall(api.nvim_buf_delete, buf, { force = true })
    end
    notify.info(('quit cancelled: %s still working'):format(who))
  end)
end

local function create_autocmds()
  local group = api.nvim_create_augroup('agents', { clear = true })

  -- entering the agent clears its done / needs-input badge
  api.nvim_create_autocmd({ 'BufEnter', 'WinEnter', 'TermEnter' }, {
    group = group,
    callback = function(args)
      local s = session.from_buf(args.buf)
      if s and args.event == 'TermEnter' then
        s.view = nil -- back at the input: the remembered position is stale
      end
      if s and not s.seen then
        s.seen = true
        status.redraw()
      end
    end,
  })

  -- the statusline caches the project directory of the current buffer
  api.nvim_create_autocmd({ 'BufEnter', 'WinEnter', 'DirChanged', 'BufFilePost', 'TermLeave' }, {
    group = group,
    callback = status.invalidate,
  })

  -- :bd! / :bw on the agent buffer stops the job and forgets the session
  api.nvim_create_autocmd('BufUnload', {
    group = group,
    callback = function(args)
      local s = session.from_buf(args.buf)
      if s then
        session.remove(s)
        if s.job_id and s.job_id > 0 then
          pcall(vim.fn.jobstop, s.job_id)
        end
        vim.schedule(status.redraw)
      end
    end,
  })

  -- Quitting: ask if an agent is mid-turn, then stop the jobs so Nvim's
  -- "job still running" check does not block the quit.
  api.nvim_create_autocmd('ExitPre', {
    group = group,
    callback = function()
      if vim.tbl_isempty(session.by_key) or has_modified_file_buffers() then
        return
      end
      local working = {}
      for _, s in ipairs(session.all()) do
        if s.status == 'working' or s.status == 'needs_input' then
          working[#working + 1] = s.label
        end
      end
      -- ExitPre does not say whether the quit was forced; :qa! etc. cannot be
      -- stopped anyway, so do not ask then.
      local last = vim.fn.histget(':', -1)
      local forced = last:match('^%s*%a+!') and (last:match('^%s*q') or last:match('^%s*wq') or last:match('^%s*x'))
      if #working > 0 and not forced then
        local msg = ('%s still working. Quit and stop %s?'):format(
          table.concat(working, ', ') .. (#working > 1 and ' are' or ' is'),
          #working > 1 and 'them' or 'it'
        )
        if vim.fn.confirm(msg, '&Yes\n&No', 2) ~= 1 then
          block_quit(table.concat(working, ', '))
          return
        end
      end
      stop_all(2000)
    end,
  })

  api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = function()
      stop_all()
    end,
  })

  api.nvim_create_autocmd('ColorScheme', {
    group = group,
    callback = status.setup_highlights,
  })
end

-- setup ---------------------------------------------------------------------

---@param opts? table
function M.setup(opts)
  local ok, err = pcall(config.setup, opts)
  if not ok then
    notify.error(tostring(err))
    return
  end
  status.setup_highlights()
  status.invalidate()
  detect.setup()
  create_command()
  create_keymaps()
  create_autocmds()
  M.did_setup = true
end

return M
