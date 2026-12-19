local h = require('helpers')
local agents = require('agents')
local session = require('agents.session')
local detect = require('agents.detect')
local hooks = require('agents.hooks')

local function start(opts)
  h.setup(opts)
  agents.toggle()
  local s = session.all()[1]
  h.ready(s)
  agents.toggle() -- hide it, so notifications are not suppressed
  return s
end

local function wait_state(s, state)
  h.wait(function()
    return s.status == state
  end, 'state ' .. state .. ' (is ' .. tostring(s.status) .. ')')
end

return {
  {
    'hook: agents-notify calls back over $NVIM',
    function()
      local s = start()
      local events = {}
      vim.api.nvim_create_autocmd('User', {
        pattern = { 'AgentsDone', 'AgentsNeedsInput' },
        callback = function(a)
          table.insert(events, { a.match, a.data.agent, a.data.state, a.data.id })
        end,
      })
      h.say(s, 'hook working')
      wait_state(s, 'working')
      h.say(s, 'hook needs_input')
      wait_state(s, 'needs_input')
      h.eq(1, #h.notes_with('fake: needs input'))
      h.say(s, 'hook done')
      wait_state(s, 'done')
      h.eq('hook', s.source)
      h.ok(s.hooks, 'hooks marked active')
      h.eq(1, #h.notes_with('fake: done'))
      h.eq({ { 'AgentsNeedsInput', 'fake', 'needs_input', s.id }, { 'AgentsDone', 'fake', 'done', s.id } }, events)
      h.ok(agents.statusline({ hl = false }):find('fake ✓', 1, true), agents.statusline({ hl = false }))
    end,
  },
  {
    'hook: unknown ids and kinds are ignored; done is debounced',
    function()
      local s = start()
      agents.event('9999', 'done')
      agents.event(s.id, 'bogus')
      vim.wait(50)
      h.eq('starting', s.status)
      agents.event(s.id, 'done')
      agents.event(s.id, 'done')
      vim.wait(50)
      h.eq('done', s.status)
      h.eq(1, #h.notes_with('fake: done'))
      -- Claude's "waiting for your input" after a finished turn is not a question
      agents.event(s.id, 'needs_input')
      vim.wait(50)
      h.eq('done', s.status)
    end,
  },
  {
    'osc: OSC 9 / 777 notifications, progress ignored',
    function()
      local s = start()
      h.say(s, 'osc Agent turn complete')
      wait_state(s, 'done')
      h.eq('osc', s.source)
      agents.event(s.id, 'working')
      wait_state(s, 'working')
      h.say(s, 'osc777 Claude needs your permission to use Bash')
      wait_state(s, 'needs_input')
      h.eq(nil, detect.parse_osc('\27]9;4;1;50'))
      h.eq('hi', detect.parse_osc('\27]9;hi'))
      h.eq('body', detect.parse_osc('\27]777;notify;title;body'))
      h.eq(nil, detect.parse_osc('\27]0;window title'))
    end,
  },
  {
    'osc: needs-input phrases of Claude and Codex; turn summaries stay done',
    function()
      local c = detect.classify
      h.eq('needs_input', c('Approval requested: cargo test'))
      h.eq('needs_input', c('Approval requested by github'))
      h.eq('needs_input', c('Codex wants to edit src/main.rs'))
      h.eq('needs_input', c('Claude needs your permission to use Bash'))
      h.eq('needs_input', c('Claude is waiting for your input'))
      h.eq('done', c('Agent turn complete'))
      h.eq('done', c('Added input validation and a confirm dialog'))
      h.eq('done', c('Fixed the file permission bug'))
    end,
  },
  {
    'idle: quiet after output following Enter means done (heuristic)',
    function()
      local s = start({ idle = { ms = 300, min_output = 100 } })
      detect.on_input(s, '\r') -- as if the user pressed Enter in the terminal
      h.say(s, 'work')
      wait_state(s, 'working')
      wait_state(s, 'done')
      h.eq('idle', s.source)
      h.eq(1, #h.notes_with('fake: idle (probably done)'))
      h.ok(agents.statusline({ hl = false }):find('idle?', 1, true))
    end,
  },
  {
    'idle: no done without a submitted prompt or with little output',
    function()
      local s = start({ idle = { ms = 200, min_output = 100000 } })
      h.say(s, 'work') -- output without user input: stays starting
      vim.wait(400)
      h.eq('starting', s.status)
      detect.on_input(s, '\r')
      h.say(s, 'work')
      wait_state(s, 'working')
      vim.wait(500)
      h.eq('working', s.status, 'below min_output')
    end,
  },
  {
    'idle is disabled once hooks report',
    function()
      local s = start({ idle = { ms = 200, min_output = 10 } })
      agents.event(s.id, 'working')
      wait_state(s, 'working')
      h.say(s, 'work')
      vim.wait(500)
      h.eq('working', s.status)
    end,
  },
  {
    'notifications skipped while the agent window is current',
    function()
      h.setup()
      agents.toggle()
      local s = session.all()[1]
      agents.event(s.id, 'done')
      vim.wait(50)
      h.eq('done', s.status)
      h.ok(s.seen)
      h.eq(0, #h.notes_with('fake: done'))
    end,
  },
  {
    'entering the agent clears the badge',
    function()
      local s = start()
      agents.event(s.id, 'done')
      vim.wait(50)
      h.ok(not s.seen)
      agents.toggle()
      h.ok(s.seen)
      h.ok(agents.statusline({ hl = false }):find('fake ○', 1, true), agents.statusline({ hl = false }))
    end,
  },
  {
    'notify callback and on-list',
    function()
      local got = {}
      local s = start({
        notify = {
          on = { 'needs_input' },
          callback = function(ev)
            table.insert(got, ev.state)
          end,
        },
      })
      agents.event(s.id, 'done')
      vim.wait(50)
      agents.event(s.id, 'working')
      agents.event(s.id, 'needs_input')
      vim.wait(50)
      h.eq({ 'needs_input' }, got)
      h.eq(0, #h.notes_with('fake: done'))
    end,
  },
  {
    'install-hooks: claude merge keeps existing hooks and is idempotent',
    function()
      local existing = vim.json.encode({
        theme = 'dark',
        hooks = { Stop = { { hooks = { { type = 'command', command = 'say done' } } } } },
      })
      local merged = assert(hooks.claude_merge(existing))
      local data = vim.json.decode(merged)
      h.eq('dark', data.theme)
      h.eq(2, #data.hooks.Stop)
      h.eq('say done', data.hooks.Stop[1].hooks[1].command)
      h.ok(data.hooks.Stop[2].hooks[1].command:find('agents-notify', 1, true))
      h.ok(data.hooks.Notification[1].hooks[1].command:find('needs_input', 1, true))
      h.ok(data.hooks.UserPromptSubmit[1].hooks[1].command:find('working', 1, true))
      h.eq(merged, hooks.claude_merge(merged), 'idempotent')
      h.ok(hooks.claude_merge('') ~= nil, 'empty file')
      h.ok(not hooks.claude_merge('{ broken'), 'invalid JSON refused')
    end,
  },
  {
    'install-hooks: AskUserQuestion hooks, upgrade of an older install',
    function()
      local function cmd_of(data, event, matcher)
        for _, g in ipairs(data.hooks[event] or {}) do
          if (g.matcher or '') == (matcher or '') then
            for _, hk in ipairs(g.hooks) do
              if hk.command:find('agents-notify', 1, true) then
                return hk.command
              end
            end
          end
        end
      end
      local fresh = vim.json.decode(assert(hooks.claude_merge('')))
      h.ok(cmd_of(fresh, 'PreToolUse', 'AskUserQuestion'):find('needs_input$'))
      h.ok(cmd_of(fresh, 'PostToolUse', 'AskUserQuestion'):find('working$'))
      h.eq(nil, cmd_of(fresh, 'PreToolUse', nil), 'no hook on every tool')

      -- an install from before: Stop / Notification / UserPromptSubmit only,
      -- plus the user's own PreToolUse hook for Bash
      local script = "'" .. hooks.script() .. "'"
      local old = vim.json.encode({
        hooks = {
          Stop = { { hooks = { { type = 'command', command = script .. ' done' } } } },
          Notification = { { hooks = { { type = 'command', command = script .. ' needs_input' } } } },
          UserPromptSubmit = { { hooks = { { type = 'command', command = script .. ' working' } } } },
          PreToolUse = { { matcher = 'Bash', hooks = { { type = 'command', command = 'audit.sh' } } } },
        },
      })
      local path = hooks.claude_settings_path()
      vim.fn.mkdir(vim.fs.dirname(path), 'p')
      vim.fn.writefile({ old }, path)
      h.eq({ 'PreToolUse (AskUserQuestion)', 'PostToolUse (AskUserQuestion)' }, hooks.claude_missing())
      h.ok(hooks.install('claude', { yes = true }))
      local data = vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
      h.eq(2, #data.hooks.PreToolUse, 'own Bash hook kept, ours added')
      h.eq('audit.sh', data.hooks.PreToolUse[1].hooks[1].command)
      h.ok(cmd_of(data, 'PreToolUse', 'AskUserQuestion'))
      h.eq(1, #data.hooks.Stop, 'no duplicates')
      h.eq({}, hooks.claude_missing())

      -- same settings in different formatting: nothing to write
      vim.fn.writefile(vim.split(vim.json.encode(data), '\n'), path)
      h.notes = {}
      h.eq(false, hooks.install('claude', { yes = true }))
      h.eq(1, #h.notes_with('already installed'))
    end,
  },
  {
    'hook: AskUserQuestion asks (needs_input), answering resumes (working)',
    function()
      local s = start()
      h.say(s, 'hook working')
      wait_state(s, 'working')
      h.say(s, 'hook needs_input') -- PreToolUse AskUserQuestion
      wait_state(s, 'needs_input')
      h.eq(1, #h.notes_with('fake: needs input'))
      h.say(s, 'hook working') -- PostToolUse AskUserQuestion
      wait_state(s, 'working')
      h.say(s, 'hook done')
      wait_state(s, 'done')
    end,
  },
  {
    'install-hooks: devin hooks in ~/.config/devin/config.json',
    function()
      local new = assert(hooks.devin.merge('{"version": 1}'))
      local data = vim.json.decode(new)
      h.eq(1, data.version, 'other settings kept')
      local function cmd(event, matcher)
        for _, g in ipairs(data.hooks[event] or {}) do
          if (g.matcher or '') == (matcher or '') then
            return g.hooks[1].command
          end
        end
      end
      h.ok(cmd('Stop'):find('agents%-notify\' done$'))
      h.ok(cmd('UserPromptSubmit'):find('working$'))
      h.ok(cmd('PermissionRequest'):find('needs_input$'))
      h.ok(cmd('PreToolUse', '^ask_user_question$'):find('needs_input$'))
      h.ok(cmd('PostToolUse', '^ask_user_question$'):find('working$'))
      h.eq(nil, data.hooks.Notification, 'Devin has no Notification event')
      h.eq(new, hooks.devin.merge(new), 'idempotent')

      -- a commented (JSONC) file is never rewritten: comments would be lost
      local res, err = hooks.devin.merge('{\n  // my settings\n  "version": 1\n}')
      h.eq(nil, res)
      h.ok(err:find('comments'), err)

      -- install + health helpers against a temp HOME
      local home = vim.env.HOME
      vim.env.HOME = h.tmp .. '/home'
      local ok, e = pcall(function()
        local path = hooks.devin_config_path()
        h.eq(h.tmp .. '/home/.config/devin/config.json', path)
        vim.fn.mkdir(vim.fs.dirname(path), 'p')
        vim.fn.writefile({ '{"version": 1}' }, path)
        h.ok(not hooks.installed('devin'))
        h.ok(hooks.install('devin', { yes = true }))
        h.ok(hooks.installed('devin'))
        h.eq({}, hooks.kinds.devin.missing())
        h.eq({ '{"version": 1}' }, vim.fn.readfile(path .. '.bak'))
      end)
      vim.env.HOME = home
      assert(ok, e)
    end,
  },
  {
    'devin: hook kind inferred from the name and executable',
    function()
      local config = require('agents.config')
      config.setup({
        default = 'devin',
        agents = { devin = { cmd = { 'devin' } }, dv = { cmd = 'devin --model x' } },
      })
      h.eq('devin', config.hook_kind('devin', config.options.agents.devin))
      h.eq('devin', config.hook_kind('dv', config.options.agents.dv))
      h.ok(config.detectors('devin').hook)
      h.ok(vim.tbl_contains(vim.fn.getcompletion('Agents install-hooks ', 'cmdline'), 'devin'))
    end,
  },
  {
    'osc: with hooks active, a notification cannot end the turn but can ask',
    function()
      local s = start()
      agents.event(s.id, 'working') -- hooks report for this session
      wait_state(s, 'working')
      h.say(s, 'osc Devin is ready') -- unknown wording: would read as done
      vim.wait(300)
      h.eq('working', s.status)
      h.say(s, 'osc Approval requested: rm -rf build')
      wait_state(s, 'needs_input')
      h.eq('osc', s.source)
    end,
  },
  {
    'install-hooks: claude writes file and .bak',
    function()
      h.setup({ agents = { claude = { cmd = { 'sh' } } }, default = 'claude' })
      local path = hooks.claude_settings_path()
      vim.fn.mkdir(vim.fs.dirname(path), 'p')
      vim.fn.writefile({ '{"theme":"dark"}' }, path)
      h.ok(not hooks.installed('claude'))
      h.ok(agents.install_hooks('claude', { yes = true }))
      h.ok(hooks.installed('claude'))
      h.eq({ '{"theme":"dark"}' }, vim.fn.readfile(path .. '.bak'))
      h.ok(not agents.install_hooks('claude', { yes = true }), 'second run writes nothing')
    end,
  },
  {
    'install-hooks: codex sets notify and [tui] OSC 9 notifications',
    function()
      local function has(text, line)
        return vim.tbl_contains(vim.split(text, '\n'), line)
      end
      -- fresh config: notify at the top, [tui] table appended
      local new, err, notes = hooks.codex_merge('model = "x"\n[projects."/a"]\ntrust_level = "trusted"\n')
      h.eq(nil, err)
      h.eq({}, notes)
      h.ok(new:match('^notify = %[".-agents%-notify","done"%]\nmodel'), new)
      h.ok(new:match('\n%[tui%]\nnotifications = true\nnotification_method = "osc9"\n$'), new)
      h.eq(new, (hooks.codex_merge(new)), 'idempotent')

      -- existing [tui]: missing keys go under its header, other keys kept
      new = hooks.codex_merge('[tui]\nanimations = false\n[other]\nnotifications = 5\n')
      h.ok(new:find('[tui]\nnotifications = true\nnotification_method = "osc9"\nanimations = false\n[other]\nnotifications = 5\n', 1, true), new)

      -- the user's own choices are left alone, with a note
      new, err, notes = hooks.codex_merge('notify = ["other"]\n[tui]\nnotifications = false\nnotification_method = "bel"\n')
      h.eq(nil, err)
      h.ok(has(new, 'notify = ["other"]') and has(new, 'notifications = false') and has(new, 'notification_method = "bel"'), new)
      h.eq(3, #notes, vim.inspect(notes))
      h.ok(notes[1]:find('already set'))

      -- dotted top-level keys count as set
      new = hooks.codex_merge('tui.notifications = true\ntui.notification_method = "osc9"\n')
      h.ok(not new:find('[tui]', 1, true), new)

      -- a notify key inside another table is not the top-level one
      h.ok(hooks.codex_merge('[tui]\nnotify = true\n'):match('^notify = '))
    end,
  },
  {
    'install-hooks: codex writes the file; health lists missing tui settings',
    function()
      local path = hooks.codex_config_path()
      vim.fn.mkdir(vim.fs.dirname(path), 'p')
      -- an install from before: notify only
      local value = vim.json.encode({ hooks.script(), 'done' })
      vim.fn.writefile({ 'notify = ' .. value, 'model = "x"' }, path)
      h.ok(hooks.installed('codex'))
      h.eq({ 'tui.notifications = true', 'tui.notification_method = "osc9"' }, hooks.codex_missing())
      h.ok(hooks.install('codex', { yes = true }))
      h.eq({}, hooks.codex_missing())
      h.eq({ 'notify = ' .. value, 'model = "x"' }, vim.fn.readfile(path .. '.bak'))
      h.eq(false, hooks.install('codex', { yes = true }), 'nothing left to add')
    end,
  },
  {
    'install-hooks: hooks whose script moved are stale and get repaired',
    function()
      local path = hooks.claude_settings_path()
      vim.fn.mkdir(vim.fs.dirname(path), 'p')
      local old = "'/old/plugin/bin/agents-notify'"
      local function group(kind, matcher)
        return { matcher = matcher, hooks = { { type = 'command', command = old .. ' ' .. kind } } }
      end
      vim.fn.writefile({
        vim.json.encode({
          hooks = {
            Stop = { group('done') },
            Notification = { group('needs_input') },
            UserPromptSubmit = { group('working') },
            PreToolUse = { group('needs_input', 'AskUserQuestion') },
            PostToolUse = { group('working', 'AskUserQuestion') },
          },
        }),
      }, path)
      h.ok(not hooks.installed('claude'), 'a missing script is not installed')
      h.ok(hooks.stale('claude'))

      -- a session does not wait for hooks that cannot fire
      h.setup({ agents = { claude = { cmd = { 'sh', h.fake } } }, default = 'claude', hook_notice = true })
      agents.toggle()
      local s = session.all()[1]
      h.eq(false, s.hooks)
      vim.wait(100)
      h.eq(1, #h.notes_with('no longer exists'))

      h.ok(hooks.install('claude', { yes = true }))
      h.ok(hooks.installed('claude') and not hooks.stale('claude'))
      h.eq({}, hooks.claude_missing())
      local data = vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
      h.eq(1, #data.hooks.Stop, 'repaired in place, not added')
      h.eq("'" .. hooks.script() .. "' done", data.hooks.Stop[1].hooks[1].command)

      -- an unquoted path to an existing script is fine
      vim.fn.writefile({ vim.json.encode({ hooks = { Stop = { { hooks = { { command = hooks.script() .. ' done' } } } } } }) }, path)
      h.ok(hooks.installed('claude'))

      -- codex: the notify line is rewritten
      local cpath = hooks.codex_config_path()
      vim.fn.mkdir(vim.fs.dirname(cpath), 'p')
      vim.fn.writefile({ 'notify = ["/old/plugin/bin/agents-notify", "done"]', 'model = "x"' }, cpath)
      h.ok(not hooks.installed('codex') and hooks.stale('codex'))
      h.ok(hooks.install('codex', { yes = true }))
      h.ok(hooks.installed('codex'))
      local lines = vim.fn.readfile(cpath)
      h.eq('notify = ' .. vim.json.encode({ hooks.script(), 'done' }), lines[1])
      h.eq('model = "x"', lines[2])
    end,
  },
  {
    'a session keeps working after setup() drops its agent',
    function()
      local s = start({ idle = { ms = 200, min_output = 10 } })
      agents.setup({ agents = { other = { cmd = { 'sh', h.fake } } }, start_insert = false, hook_notice = false })
      h.eq(nil, require('agents.config').options.agents.fake)
      vim.v.errmsg = ''
      detect.on_input(s, '\r')
      h.say(s, 'work')
      wait_state(s, 'working')
      wait_state(s, 'done')
      h.eq('idle', s.source)
      h.say(s, 'osc Task finished')
      h.wait(function()
        return s.source == 'osc'
      end, 'osc done')
      h.eq('', vim.v.errmsg)
    end,
  },
  {
    'one-time hook notice',
    function()
      os.remove(hooks.claude_settings_path())
      h.setup({ agents = { claude = { cmd = { 'sh', h.fake } } }, default = 'claude', hook_notice = true })
      agents.toggle()
      vim.wait(100)
      h.eq(1, #h.notes_with('Agents install-hooks claude'))
      agents.toggle()
      agents.kill()
      agents.toggle()
      vim.wait(100)
      h.eq(1, #h.notes_with('Agents install-hooks claude'))
    end,
  },
}
