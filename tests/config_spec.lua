local h = require('helpers')
local config = require('agents.config')

return {
  {
    'defaults work with claude alone',
    function()
      local o = config.setup({})
      h.eq('claude', o.default)
      h.eq({ 'claude' }, o.agents.claude.cmd)
      h.eq('tab', o.layout)
      h.eq('<C-\\><C-a>', o.keys.toggle)
    end,
  },
  {
    'user agents replace the default list',
    function()
      local o = config.setup({ agents = { codex = { cmd = { 'codex' } } } })
      h.eq(nil, o.agents.claude)
      h.eq('codex', o.default)
    end,
  },
  {
    'default is required with several agents',
    function()
      local ok, err = pcall(config.setup, { agents = { a = { cmd = 'a' }, b = { cmd = 'b' } } })
      h.ok(not ok)
      h.ok(tostring(err):find('default'), err)
      ok, err = pcall(config.setup, { default = 'c', agents = { a = { cmd = 'a' }, b = { cmd = 'b' } } })
      h.ok(not ok)
      h.ok(tostring(err):find('"c"'), err)
    end,
  },
  {
    'validation rejects bad values',
    function()
      h.ok(not pcall(config.setup, { layout = 'grid' }))
      h.ok(not pcall(config.setup, { agents = { a = { cmd = {} } } }))
      h.ok(not pcall(config.setup, { agents = { a = { cmd = 'a', detect = 'magic' } } }))
      h.ok(not pcall(config.setup, { restart_on_toggle = 'sometimes' }))
      h.ok(not pcall(config.setup, { keys = { toggle = 1 } }))
      h.ok(pcall(config.setup, { keys = { toggle = false, pick = false } }))
    end,
  },
  {
    'string shorthand and per-agent overrides',
    function()
      local o = config.setup({
        default = 'claude',
        agents = { claude = 'claude', review = { cmd = 'claude --model opus', layout = 'float' } },
      })
      h.eq('claude', o.agents.claude.cmd)
      h.eq('float', config.layout('review'))
      h.eq('tab', config.layout('claude'))
    end,
  },
  {
    'hook kind is inferred from name and executable',
    function()
      config.setup({
        default = 'claude',
        agents = {
          claude = { cmd = { 'claude' } },
          review = { cmd = 'claude --model opus' },
          env = { cmd = 'FOO=1 claude' },
          cx = { cmd = { '/usr/local/bin/codex' } },
          other = { cmd = { 'aider' } },
          off = { cmd = { 'claude' }, hook = false },
        },
      })
      local a = config.options.agents
      h.eq('claude', config.hook_kind('claude', a.claude))
      h.eq('claude', config.hook_kind('review', a.review))
      h.eq('claude', config.hook_kind('env', a.env), 'env assignments are skipped')
      h.eq('codex', config.hook_kind('cx', a.cx))
      h.eq(nil, config.hook_kind('other', a.other))
      h.eq(nil, config.hook_kind('off', a.off))
      h.ok(config.detectors('claude').hook)
      h.ok(not config.detectors('other').hook)
      h.ok(config.detectors('other').idle)
    end,
  },
  {
    'executable skips env assignments',
    function()
      h.eq('claude', config.executable('FOO=1 claude --x'))
      h.eq('codex', config.executable({ 'codex', 'resume' }))
    end,
  },
  {
    'cwd resolution',
    function()
      config.setup({ cwd = 'cwd' })
      h.eq(vim.fs.normalize(vim.fn.getcwd()), config.resolve_cwd('claude'))
      config.setup({
        cwd = function()
          return '/tmp'
        end,
      })
      h.eq('/tmp', config.resolve_cwd('claude'))
      config.setup({ cwd = 'git_root' })
      local here = vim.fn.getcwd()
      h.eq(vim.fs.normalize(vim.fs.root(here, '.git') or here), config.resolve_cwd('claude'))
    end,
  },
  {
    'job env keeps claude off the alternate screen unless asked',
    function()
      config.setup({
        default = 'claude',
        agents = {
          claude = { cmd = { 'claude' } },
          review = { cmd = 'claude --model opus', hook = false },
          full = { cmd = { 'claude' }, alt_screen = true },
          own = { cmd = { 'claude' }, env = { CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN = false, FOO = 'bar' } },
          codex = { cmd = { 'codex' } },
        },
      })
      local on = { CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN = '1' }
      h.eq(on, config.job_env('claude'))
      h.eq(on, config.job_env('review'), 'by executable, even with hook = false')
      h.eq({}, config.job_env('full'))
      h.eq({ FOO = 'bar' }, config.job_env('own'), 'env = false removes it')
      h.eq({}, config.job_env('codex'))
      config.setup({ alt_screen = true })
      h.eq({}, config.job_env('claude'), 'global switch')
      h.ok(not pcall(config.setup, { alt_screen = 'no' }))
    end,
  },
}
