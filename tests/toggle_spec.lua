local h = require('helpers')
local agents = require('agents')
local session = require('agents.session')
local api = vim.api

local function only_session()
  local all = session.all()
  h.eq(1, #all, 'session count')
  return all[1]
end

return {
  {
    'tab: start, back, jump, reopen after tab closed',
    function()
      h.setup()
      local home_win = api.nvim_get_current_win()
      agents.toggle()
      local s = only_session()
      h.eq(2, vim.fn.tabpagenr('$'))
      h.eq(s.bufnr, api.nvim_get_current_buf())
      h.eq('fake', vim.t.agent_name)
      h.eq('hide', vim.bo[s.bufnr].bufhidden)
      h.eq(s.id, vim.b[s.bufnr].agent_id)
      h.ready(s)

      agents.toggle() -- back
      h.eq(home_win, api.nvim_get_current_win())
      h.eq(2, vim.fn.tabpagenr('$'))
      h.ok(session.alive(s), 'alive after toggle back')

      agents.toggle() -- jump
      h.eq(s.bufnr, api.nvim_get_current_buf())
      h.eq(2, vim.fn.tabpagenr('$'))
      h.eq(1, #session.all(), 'no second session')

      vim.cmd('tabclose')
      h.eq(1, vim.fn.tabpagenr('$'))
      h.ok(api.nvim_buf_is_valid(s.bufnr))
      h.ok(session.alive(s), 'alive after tab closed')

      agents.toggle() -- reopen in a new tab
      h.eq(2, vim.fn.tabpagenr('$'))
      h.eq(s.bufnr, api.nvim_get_current_buf())
      h.eq('fake', vim.t.agent_name)
    end,
  },
  {
    'tab: back when only the agent tab is left',
    function()
      h.setup()
      agents.toggle()
      local s = only_session()
      vim.cmd('tabonly')
      agents.toggle()
      h.ok(api.nvim_get_current_buf() ~= s.bufnr)
      h.ok(session.alive(s))
    end,
  },
  {
    'vsplit: open, close, reopen',
    function()
      h.setup({ layout = 'vsplit', vsplit = { side = 'right', width = 0.4 } })
      local home = api.nvim_get_current_win()
      agents.toggle()
      local s = only_session()
      h.eq(2, #api.nvim_tabpage_list_wins(0))
      h.eq(1, vim.fn.tabpagenr('$'))
      h.eq(math.floor(vim.o.columns * 0.4), api.nvim_win_get_width(0))
      agents.toggle()
      h.eq(1, #api.nvim_tabpage_list_wins(0))
      h.eq(home, api.nvim_get_current_win())
      h.ok(session.alive(s))
      agents.toggle()
      h.eq(2, #api.nvim_tabpage_list_wins(0))
      h.eq(s.bufnr, api.nvim_get_current_buf())
    end,
  },
  {
    'float: open, :q keeps agent, reopen',
    function()
      h.setup({ agents = { fake = { layout = 'float' } } })
      agents.toggle()
      local s = only_session()
      h.ok(api.nvim_win_get_config(0).relative ~= '', 'is float')
      vim.cmd('quit')
      h.ok(session.alive(s), 'alive after :q')
      h.ok(api.nvim_win_get_config(0).relative == '', 'float closed')
      agents.toggle()
      h.eq(s.bufnr, api.nvim_get_current_buf())
      agents.toggle()
      h.ok(api.nvim_win_get_config(0).relative == '')
    end,
  },
  {
    'main key from any agent goes back; named toggle is per agent',
    function()
      h.setup({
        default = 'fake',
        agents = { other = { cmd = { 'sh', h.fake }, layout = 'tab' } },
      })
      agents.toggle('other')
      local o = only_session()
      agents.toggle() -- from inside "other": back, not start "fake"
      h.eq(1, #session.all())
      h.ok(api.nvim_get_current_buf() ~= o.bufnr)
      agents.toggle()
      h.eq(2, #session.all())
      h.eq('fake', session.from_buf().agent)
    end,
  },
  {
    'one session per agent per project',
    function()
      h.setup({ cwd = 'cwd' })
      local a = vim.fn.tempname()
      local b = vim.fn.tempname()
      vim.fn.mkdir(a, 'p')
      vim.fn.mkdir(b, 'p')
      vim.cmd.cd(a)
      agents.toggle()
      agents.toggle()
      vim.cmd.cd(b)
      agents.toggle()
      agents.toggle()
      h.eq(2, #session.all())
      vim.cmd.cd(a)
      agents.toggle()
      h.eq(vim.fs.normalize(a), session.from_buf().cwd)
      agents.toggle()
      vim.cmd.cd(h.root)
    end,
  },
  {
    'missing command is reported and opens nothing',
    function()
      h.setup({ agents = { fake = { cmd = { 'definitely-not-a-command-xyz' } } } })
      agents.toggle()
      h.eq(0, #session.all())
      h.eq(1, vim.fn.tabpagenr('$'))
      h.eq(1, #h.notes_with('command not found: definitely-not-a-command-xyz'))
    end,
  },
  {
    'exit: show output, next toggle restarts',
    function()
      h.setup({ restart_on_toggle = true })
      agents.toggle()
      local s = only_session()
      h.ready(s)
      agents.toggle() -- back
      h.say(s, 'exit 3')
      h.wait(function()
        return s.status == 'exited'
      end, 'exited')
      h.eq(3, s.exit_code)
      h.eq(1, #h.notes_with('fake: exited (code 3)'))
      local old_buf, old_id = s.bufnr, s.id
      agents.toggle() -- show last output
      h.eq(old_buf, api.nvim_get_current_buf())
      h.eq('exited', s.status)
      agents.toggle() -- restart
      local n = only_session()
      h.ok(n.id ~= old_id, 'new id')
      h.ok(n.bufnr ~= old_buf, 'new buffer')
      h.ok(not api.nvim_buf_is_valid(old_buf), 'old buffer wiped')
      h.ok(session.alive(n))
      h.eq(n.bufnr, api.nvim_get_current_buf())
    end,
  },
  {
    'exit: a failed restart leaves the exited session as it was',
    function()
      h.setup({ restart_on_toggle = true })
      agents.toggle()
      local s = only_session()
      h.ready(s)
      h.say(s, 'exit 3')
      h.wait(function()
        return s.status == 'exited'
      end, 'exited')
      local old_id, old_buf = s.id, s.bufnr
      local jobstart = vim.fn.jobstart
      vim.fn.jobstart = function()
        return -1
      end
      local ok, err = pcall(agents.toggle) -- restart fails
      vim.fn.jobstart = jobstart
      assert(ok, err)
      h.eq(1, #h.notes_with('failed to start'))
      h.eq(old_id, s.id)
      h.eq(old_buf, s.bufnr)
      h.eq('exited', s.status)
      h.eq(s, session.get(old_id))
      agents.toggle() -- a later restart still works
      local n = only_session()
      h.ok(n.id ~= old_id and session.alive(n))
      h.eq(nil, session.get(old_id))
    end,
  },
  {
    'exit: restart_on_toggle=false goes back instead',
    function()
      h.setup({ restart_on_toggle = false })
      agents.toggle()
      local s = only_session()
      h.ready(s)
      h.say(s, 'exit 0')
      h.wait(function()
        return s.status == 'exited'
      end)
      agents.toggle()
      h.ok(api.nvim_get_current_buf() ~= s.bufnr)
      h.eq('exited', s.status)
    end,
  },
  {
    'kill and :bd! stop the job and drop the session',
    function()
      h.setup()
      agents.toggle()
      local s = only_session()
      local job = s.job_id
      agents.kill()
      h.eq(0, #session.all())
      h.ok(not api.nvim_buf_is_valid(s.bufnr))
      h.wait(function()
        return vim.fn.jobwait({ job }, 0)[1] ~= -1
      end, 'job stopped')

      agents.toggle()
      s = only_session()
      job = s.job_id
      vim.cmd('bdelete! ' .. s.bufnr)
      h.eq(0, #session.all())
      h.wait(function()
        return vim.fn.jobwait({ job }, 0)[1] ~= -1
      end, 'job stopped after :bd!')
    end,
  },
  {
    'send: text, path, and not-running error',
    function()
      h.setup()
      h.ok(not agents.send('hello'))
      h.eq(1, #h.notes_with('is not running'))
      agents.toggle()
      local s = only_session()
      h.ready(s)
      agents.toggle()
      vim.cmd.edit(h.root .. '/README.md')
      h.ok(agents.send())
      h.eq(s.bufnr, api.nvim_get_current_buf(), 'send shows the agent')
      h.say(s, '')
      h.wait(function()
        return h.buftext(s.bufnr):find('got: @README.md', 1, true) ~= nil
      end, 'path echoed')
      h.ok(agents.send('plain text'))
      h.say(s, '')
      h.wait(function()
        return h.buftext(s.bufnr):find('got: plain text', 1, true) ~= nil
      end, 'text echoed')
    end,
  },
  {
    ':Agents command and completion',
    function()
      h.setup()
      vim.cmd('Agents toggle fake')
      h.eq(1, #session.all())
      local subs = vim.fn.getcompletion('Agents ', 'cmdline')
      h.ok(vim.tbl_contains(subs, 'install-hooks'))
      h.ok(vim.tbl_contains(subs, 'toggle'))
      h.eq({ 'fake' }, vim.fn.getcompletion('Agents toggle f', 'cmdline'))
      local list = agents.list()
      h.eq('fake', list[1].agent)
      vim.cmd('Agents kill fake')
      h.eq(0, #session.all())
    end,
  },
  {
    'keymaps are created and can be disabled',
    function()
      h.setup({ keys = { pick = false }, agents = { fake = { keys = '<leader>af' } } })
      h.ok(vim.fn.maparg('<C-\\><C-a>', 't') ~= '', 'toggle in t mode')
      h.ok(vim.fn.maparg('<C-\\><C-a>', 'n') ~= '', 'toggle in n mode')
      h.ok(vim.fn.maparg('<leader>af', 't') ~= '', 'per-agent key')
      h.eq('', vim.fn.maparg('<leader>al', 'n'))
      h.ok(vim.fn.maparg('<leader>as', 'x') ~= '')
    end,
  },
  {
    'format_selection: location, language, safe fence',
    function()
      local f = agents.format_selection
      h.eq('lua/x.lua:3-5\n```lua\na\nb\nc\n```\n',
        f({ path = 'lua/x.lua', start_line = 3, end_line = 5, text = 'a\nb\nc', filetype = 'lua' }))
      h.eq('x.py:7\n```python\nprint(1)\n```\n',
        f({ path = 'x.py', start_line = 7, end_line = 7, text = 'print(1)', filetype = 'python' }))
      -- no file: just the code
      h.eq('```\nhi\n```\n', f({ start_line = 1, end_line = 1, text = 'hi', filetype = '' }))
      -- code containing ``` gets a longer fence
      h.eq('README.md:1-3\n````markdown\n```sh\nls\n```\n````\n',
        f({ path = 'README.md', start_line = 1, end_line = 3, text = '```sh\nls\n```', filetype = 'markdown' }))
    end,
  },
  {
    'send_selection: range from a file, relative path, custom format',
    function()
      h.setup()
      agents.toggle()
      local s = session.all()[1]
      h.ready(s)
      agents.toggle()
      vim.cmd.edit(h.root .. '/tests/fake_agent.sh')
      local sent = {}
      local orig = api.nvim_chan_send
      api.nvim_chan_send = function(_, data)
        table.insert(sent, data)
      end
      local ok = pcall(function()
        vim.cmd('2,3Agents send')
      end)
      api.nvim_chan_send = orig
      h.ok(ok)
      local lines = api.nvim_buf_get_lines(vim.fn.bufnr('fake_agent.sh'), 1, 3, false)
      h.eq('\27[200~tests/fake_agent.sh:2-3\n```sh\n' .. table.concat(lines, '\n') .. '\n```\n\27[201~', sent[1])
      h.eq(s.bufnr, api.nvim_get_current_buf(), 'agent shown')

      h.setup({ send = { format = function(sel)
        return ('%s#L%d-%d'):format(sel.path, sel.start_line, sel.end_line)
      end } })
      vim.cmd('wincmd p')
      vim.cmd.edit(h.root .. '/tests/fake_agent.sh')
      sent = {}
      api.nvim_chan_send = function(_, data)
        table.insert(sent, data)
      end
      ok = pcall(agents.send_selection, { start_line = 4, end_line = 9 })
      api.nvim_chan_send = orig
      h.ok(ok)
      h.eq({ 'tests/fake_agent.sh#L4-9' }, sent)
      h.ok(not pcall(require('agents.config').setup, { send = { format = 'nope' } }))
    end,
  },
  {
    'the job gets the plugin env and the agent env',
    function()
      -- an agent named claude, running the fake script
      h.setup({
        default = 'claude',
        agents = { claude = { cmd = { 'sh', '-c', 'echo "ALT=$CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN FOO=$FOO"; sleep 5' }, env = { FOO = 'bar' } } },
      })
      agents.toggle()
      local s = session.all()[1]
      h.wait(function()
        return h.buftext(s.bufnr):find('ALT=1 FOO=bar', 1, true) ~= nil
      end, 'env in job')
    end,
  },
}

