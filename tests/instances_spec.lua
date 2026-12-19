local h = require('helpers')
local agents = require('agents')
local session = require('agents.session')
local api = vim.api

---A fake git repository.
local function repo(name)
  local dir = vim.fs.normalize(vim.fn.tempname() .. '-' .. name)
  vim.fn.mkdir(dir .. '/.git', 'p')
  vim.fn.mkdir(dir .. '/src', 'p')
  return dir
end

---A plain shell terminal (like :terminal) started in `dir`, made current.
local function shell_in(dir)
  local buf = api.nvim_create_buf(true, false)
  api.nvim_set_current_buf(buf)
  vim.fn.jobstart({ 'sh' }, { term = true, cwd = dir })
  return buf
end

local function wait_cwd(buf, dir)
  local pid = vim.b[buf].terminal_job_pid
  h.wait(function()
    return require('agents.config').process_cwd(pid) == dir
  end, 'shell cwd ' .. dir)
end

return {
  {
    ':Agents new starts numbered instances; toggle goes to the most recent',
    function()
      h.setup()
      local home = api.nvim_get_current_win()
      agents.toggle()
      local one = session.from_buf()
      h.eq('fake', one.label)
      agents.toggle()

      vim.cmd('Agents new fake')
      local two = session.from_buf()
      h.eq('fake#2', two.label)
      h.eq(2, two.instance)
      h.eq('fake#2', vim.t.agent_name)
      h.eq('agents://fake#2', api.nvim_buf_get_name(two.bufnr))
      h.eq(3, vim.fn.tabpagenr('$'))
      h.eq(one.cwd, two.cwd)

      agents.toggle() -- back from fake#2
      h.eq(home, api.nvim_get_current_win())
      agents.toggle() -- most recently used: fake#2
      h.eq(two.bufnr, api.nvim_get_current_buf())
      agents.toggle()

      agents.toggle('fake#1') -- that exact instance
      h.eq(one.bufnr, api.nvim_get_current_buf())
      agents.toggle()
      agents.toggle('fake') -- now fake#1 is the most recent
      h.eq(one.bufnr, api.nvim_get_current_buf())

      agents.new() -- from inside an agent: another of the same agent
      local three = session.from_buf()
      h.eq('fake#3', three.label)
      h.eq(3, #session.all())

      -- each instance gets its own hook events and notifications
      agents.toggle()
      agents.event(two.id, 'done')
      vim.wait(50)
      h.eq('done', two.status)
      h.eq('starting', one.status)
      h.eq(1, #h.notes_with('fake#2: done'))
      h.ok(agents.statusline({ hl = false }):find('fake#2 ✓', 1, true), agents.statusline({ hl = false }))

      -- kill by instance name; its number is reused
      vim.cmd('Agents kill fake#2')
      h.eq(2, #session.all())
      h.eq(1, #h.notes_with('fake#2: killed'))
      agents.new('fake')
      h.eq('fake#2', session.from_buf().label)
    end,
  },
  {
    'instances: completion, list, unknown names',
    function()
      h.setup()
      agents.toggle()
      agents.new()
      local c = vim.fn.getcompletion('Agents toggle ', 'cmdline')
      h.ok(vim.tbl_contains(c, 'fake') and vim.tbl_contains(c, 'fake#2'), vim.inspect(c))
      h.eq({ 'fake' }, vim.fn.getcompletion('Agents new ', 'cmdline'))
      h.ok(vim.tbl_contains(vim.fn.getcompletion('Agents ', 'cmdline'), 'new'))
      local names = vim.tbl_map(function(e)
        return e.name
      end, agents.list())
      h.eq({ 'fake', 'fake#2' }, names)
      agents.toggle('nope#2')
      agents.new('nope')
      h.eq(2, #h.notes_with('unknown agent'))
      h.eq(2, #session.all())
    end,
  },
  {
    'exited instance restarts as the same instance',
    function()
      h.setup({ restart_on_toggle = true })
      agents.toggle()
      agents.toggle()
      agents.new()
      local two = session.from_buf()
      h.ready(two)
      h.say(two, 'exit 0')
      h.wait(function()
        return two.status == 'exited'
      end)
      agents.toggle() -- restart in place
      local again = session.from_buf()
      h.eq('fake#2', again.label)
      h.ok(session.alive(again))
      h.eq(2, #session.all())
    end,
  },
  {
    'git_root follows the terminal you are in, not :pwd (PSync workflow)',
    function()
      h.setup({ cwd = 'git_root' })
      local a, b, elsewhere = repo('a'), repo('b'), vim.fn.tempname()
      vim.fn.mkdir(elsewhere, 'p')
      vim.cmd.cd(elsewhere) -- global cwd is neither project

      local term_a = shell_in(a .. '/src')
      wait_cwd(term_a, a .. '/src')
      agents.toggle()
      local sa = session.from_buf()
      h.eq(a, sa.cwd, 'agent runs in repo A')
      agents.toggle()
      h.eq(term_a, api.nvim_get_current_buf(), 'back to terminal A')

      vim.cmd('tabnew')
      local term_b = shell_in(b)
      wait_cwd(term_b, b)
      agents.toggle()
      local sb = session.from_buf()
      h.eq(b, sb.cwd, 'agent runs in repo B')
      agents.toggle()

      -- back in terminal A, without changing :pwd: A's agent, no new session
      vim.cmd('tabfirst')
      api.nvim_set_current_buf(term_a)
      agents.toggle()
      h.eq(sa.bufnr, api.nvim_get_current_buf())
      h.eq(2, #session.all())
      agents.toggle()

      -- cd inside terminal A moves it to project B
      api.nvim_chan_send(vim.bo[term_a].channel, 'cd ' .. b .. '\r')
      wait_cwd(term_a, b)
      agents.toggle()
      h.eq(sb.bufnr, api.nvim_get_current_buf())
      agents.toggle()

      -- a file buffer uses its own repository too
      vim.cmd.edit(a .. '/src/main.lua')
      agents.toggle()
      h.eq(sa.bufnr, api.nvim_get_current_buf())
      agents.toggle()

      -- statusline shows the agents of the project you are looking at
      local line = agents.statusline({ hl = false })
      h.eq(1, select(2, line:gsub('fake', '')), 'only repo A\'s agent: ' .. line)
      h.eq(2, select(2, agents.statusline({ hl = false, all = true }):gsub('fake', '')))
      vim.cmd.cd(h.root)
    end,
  },
  {
    'git_root: terminal outside git uses its directory; scratch buffer uses :pwd',
    function()
      h.setup({ cwd = 'git_root' })
      local plain = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(plain, 'p')
      local term = shell_in(plain)
      wait_cwd(term, plain)
      h.eq(plain, require('agents.config').resolve_cwd('fake'))
      vim.cmd('enew')
      local here = vim.fn.getcwd()
      h.eq(vim.fs.normalize(vim.fs.root(here, '.git') or here), require('agents.config').resolve_cwd('fake'))
    end,
  },
  {
    'statusline resolves the project once, again after a buffer or cwd change',
    function()
      h.setup({ cwd = 'git_root' })
      local a, b = repo('a'), repo('b')
      vim.cmd.edit(a .. '/src/main.lua')
      agents.toggle()
      agents.toggle()
      vim.cmd.edit(b .. '/src/main.lua')
      agents.toggle()
      agents.toggle()

      local config = require('agents.config')
      local resolve, calls = config.resolve_cwd, 0
      config.resolve_cwd = function(...)
        calls = calls + 1
        return resolve(...)
      end
      local ok, err = pcall(function()
        for _ = 1, 5 do
          h.ok(agents.statusline({ hl = false }):find('fake', 1, true))
        end
        h.eq(1, calls, 'cached between redraws')

        -- another file: the cache follows the buffer
        local cwd = vim.fn.getcwd()
        vim.cmd.edit(a .. '/src/main.lua')
        local sa = session.find('fake', a)
        h.eq(sa.label .. ' ' .. require('agents.status').badge(sa), agents.statusline({ hl = false }))
        h.eq(2, calls)

        -- :cd with a scratch buffer
        vim.cmd.enew()
        agents.statusline()
        vim.cmd.cd(b)
        h.eq(1, select(2, agents.statusline({ hl = false }):gsub('fake', '')))
        h.eq(4, calls)
        vim.cmd.cd(cwd)
      end)
      config.resolve_cwd = resolve
      assert(ok, err)
    end,
  },
}
