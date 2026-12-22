-- Drives a child Nvim with real keypresses, to check the toggle in normal and
-- terminal mode and the "Enter starts a turn" input tracking.
local h = require('helpers')

local function child()
  local ch = vim.fn.jobstart({ vim.v.progpath, '--embed', '--headless', '--clean' }, { rpc = true })
  assert(ch > 0, 'cannot start child nvim')
  local function lua(code, ...)
    return vim.rpcrequest(ch, 'nvim_exec_lua', code, { ... })
  end
  lua(
    [[
    local root, fake = ...
    vim.opt.rtp:prepend(root)
    vim.env.CLAUDE_CONFIG_DIR = vim.fn.tempname()
    _G.notes = {}
    vim.notify = function(m) table.insert(_G.notes, m) end
    require('agents').setup({
      agents = { fake = { cmd = { 'sh', fake } } },
      cwd = 'cwd',
      idle = { ms = 300, min_output = 50 },
      hook_notice = false,
    })
  ]],
    h.root,
    h.fake
  )
  local function input(keys)
    vim.rpcrequest(ch, 'nvim_input', keys)
    vim.wait(150)
  end
  local function state()
    return lua([[
      local s = require('agents.session').all()[1]
      return {
        mode = vim.api.nvim_get_mode().mode,
        tab = vim.fn.tabpagenr(),
        tabs = vim.fn.tabpagenr('$'),
        in_agent = s ~= nil and vim.api.nvim_get_current_buf() == s.bufnr,
        status = s and s.status,
      }
    ]])
  end
  return ch, input, state, lua
end

local tests = {
  {
    'toggle key works in normal and terminal mode',
    function()
      local ch, input, state, lua = child()
      input('<C-\\><C-a>')
      local st = state()
      h.eq({ mode = 't', tab = 2, tabs = 2, in_agent = true, status = 'starting' }, st)
      h.wait(function()
        return lua([[return require('agents.session').all()[1].last_output_at ~= nil]])
      end, 'banner')

      input('<C-\\><C-a>') -- from terminal mode: back to the code tab
      st = state()
      h.eq(1, st.tab)
      h.eq('n', st.mode)
      h.eq(2, st.tabs)

      input('<C-\\><C-a>') -- jump back, in terminal mode
      st = state()
      h.eq(2, st.tab)
      h.eq('t', st.mode)

      input('work<CR>') -- typed into the agent: Enter starts a turn
      h.wait(function()
        return state().status == 'working'
      end, 'working')
      input('<C-\\><C-a>')
      h.wait(function()
        return state().status == 'done'
      end, 'idle done')
      local notes = lua('return _G.notes')
      h.ok(vim.tbl_contains(notes, 'fake: idle (probably done)'), vim.inspect(notes))

      input('<C-\\><C-n>') -- built-in escape still works
      input('<C-\\><C-a>')
      input('<C-\\><C-n>')
      st = state()
      h.eq('nt', st.mode) -- normal mode in the agent's terminal
      h.ok(st.in_agent)
      vim.fn.jobstop(ch)
    end,
  },
  {
    'visual <leader>as sends path, line range and selection',
    function()
      local ch, input, state, lua = child()
      local dir = vim.fn.tempname()
      vim.fn.mkdir(dir, 'p')
      vim.fn.writefile({ 'local a = 1', 'local beta = 2', 'return beta' }, dir .. '/sample.lua')
      lua([[vim.g.mapleader = ' '
        vim.cmd.cd((...))
        require('agents').setup({
          agents = { fake = { cmd = { 'sh', select(2, ...) } } }, cwd = 'cwd', start_insert = false, hook_notice = false })]],
        dir, h.fake)
      input('<C-\\><C-a>')
      h.wait(function()
        return lua([[return require('agents.session').all()[1].last_output_at ~= nil]])
      end, 'banner')
      input('<C-\\><C-a>')
      lua([[vim.cmd.edit('sample.lua')]])
      input('2GwvjE<Space>as') -- charwise, line 2 col 7 .. line 3 end
      h.eq(true, state().in_agent, 'send shows the agent')
      h.eq('nt', state().mode)
      local agent_buf = lua([[return require('agents.session').all()[1].bufnr]])
      local text
      h.wait(function()
        text = table.concat(vim.rpcrequest(ch, 'nvim_buf_get_lines', agent_buf, 0, -1, false), '\n')
        return text:find('got: ```', 1, true) and select(2, text:gsub('got: ```', '')) >= 2
      end, 'selection echoed')
      local i = text:find('got: sample.lua:2-3', 1, true)
      h.ok(i, text)
      h.ok(text:find('got: ```lua\ngot: beta = 2\ngot: return beta\ngot: ```', i, true), text)
      vim.fn.jobstop(ch)
    end,
  },
}

for _, layout in ipairs({ 'tab', 'vsplit', 'float' }) do
  table.insert(tests, {
    'toggling back keeps the scroll position: ' .. layout,
    function()
      local ch, input, state, lua = child()
      lua([[require('agents.config').options.layout = ...]], layout)
      local function view()
        return lua([[local v = vim.fn.winsaveview(); return { v.lnum, v.topline }]])
      end
      input('<C-\\><C-a>')
      h.eq(layout, lua([[return require('agents.session').all()[1].layout]]))
      input('work<CR>work<CR>work<CR>')
      h.wait(function()
        return lua([[return vim.api.nvim_buf_line_count(0)]]) > 60
      end, 'scrollback')

      input('<C-\\><C-n>20Gzt5j')
      local before = view()
      h.eq({ 25, 20 }, before)
      input('<C-\\><C-a>')
      h.eq(false, state().in_agent)
      -- output that arrives meanwhile does not move the view
      lua([[vim.api.nvim_chan_send(require('agents.session').all()[1].job_id, 'work\r')]])
      vim.wait(200)
      input('<C-\\><C-a>')
      h.eq(true, state().in_agent)
      h.eq('nt', state().mode)
      h.eq(before, view())

      -- left from the input: back to the input
      input('i')
      input('<C-\\><C-a>')
      input('<C-\\><C-a>')
      h.eq('t', state().mode)

      -- sending goes to the input even if the user had scrolled up
      input('<C-\\><C-n>20G')
      input('<C-\\><C-a>')
      lua([[require('agents').send('hi')]])
      vim.wait(150)
      h.eq('t', state().mode)
      vim.fn.jobstop(ch)
    end,
  })
end

-- install-hooks review window, driven by keys
local function review_child(settings_lines)
  local ch, input, _, lua = child()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local path = dir .. '/settings.json'
  vim.fn.writefile(settings_lines, path)
  lua(
    [[
    vim.env.CLAUDE_CONFIG_DIR = ...
    vim.o.lines, vim.o.columns = 20, 100 -- small screen: the diff does not fit
    _G.result = 'pending'
    require('agents').install_hooks('claude', { on_done = function(w) _G.result = w end })
  ]],
    dir
  )
  local function info()
    return lua([[
      local win = vim.api.nvim_get_current_win()
      return {
        float = vim.api.nvim_win_get_config(win).relative ~= '',
        ft = vim.bo.filetype,
        line = vim.fn.line('.'),
        last = vim.fn.line('$'),
        height = vim.api.nvim_win_get_height(win),
        result = _G.result,
      }
    ]])
  end
  return ch, input, info, path
end

local many = { '{' }
for i = 1, 40 do
  many[#many + 1] = ('  "key%02d": %d,'):format(i, i)
end
many[#many + 1] = '  "theme": "dark"'
many[#many + 1] = '}'

table.insert(tests, {
  'install-hooks review: focused, scrollable, f toggles, y writes',
  function()
    local ch, input, info, path = review_child(many)
    local i = info()
    h.ok(i.float, 'review window is focused')
    h.eq('diff', i.ft)
    h.ok(i.last > i.height, 'content is taller than the window: ' .. vim.inspect(i))
    input('G')
    h.eq(i.last, info().line, 'G scrolls to the end')
    input('gg/agents-notify<CR>')
    h.ok(info().line > 1, 'search works')
    input('f')
    h.eq('json', info().ft, 'f shows the full file')
    input('f')
    h.eq('diff', info().ft)
    h.eq('pending', info().result, 'nothing written while reviewing')
    h.eq(many, vim.fn.readfile(path))
    input('y')
    h.wait(function()
      return info().result == true
    end, 'written')
    h.ok(not info().float, 'window closed')
    h.ok(table.concat(vim.fn.readfile(path), '\n'):find('agents-notify', 1, true))
    h.eq(many, vim.fn.readfile(path .. '.bak'))
    vim.fn.jobstop(ch)
  end,
})

for _, how in ipairs({ 'q', '<Esc>', ':q<CR>' }) do
  table.insert(tests, {
    'install-hooks review: ' .. how .. ' cancels',
    function()
      local ch, input, info, path = review_child({ '{"theme":"dark"}' })
      input(how)
      h.wait(function()
        return info().result == false
      end, 'cancelled')
      h.ok(not info().float)
      h.eq({ '{"theme":"dark"}' }, vim.fn.readfile(path))
      h.eq(0, vim.fn.filereadable(path .. '.bak'))
      vim.fn.jobstop(ch)
    end,
  })
end

return tests
