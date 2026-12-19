---@mod agents.health :checkhealth agents
local M = {}

function M.check()
  local health = vim.health
  local config = require('agents.config')
  local hooks = require('agents.hooks')

  health.start('agents.nvim')
  local v = vim.version()
  local vs = ('%d.%d.%d'):format(v.major, v.minor, v.patch)
  if vim.fn.has('nvim-0.13') == 1 then
    health.ok('Neovim ' .. vs)
  else
    health.error('Neovim ' .. vs .. ': 0.13+ is required')
  end
  if not require('agents').did_setup then
    health.warn("setup() has not been called; showing defaults. Call require('agents').setup({})")
  end
  if vim.v.servername == '' then
    health.warn('v:servername is empty: hooks cannot reach Neovim; osc / idle detection is used instead')
  else
    health.ok('RPC server: ' .. vim.v.servername)
  end

  health.start('agents.nvim: commands')
  local kinds = {}
  for _, name in ipairs(config.agent_names()) do
    local spec = config.options.agents[name]
    local exe = config.executable(spec.cmd)
    local cmd = type(spec.cmd) == 'table' and table.concat(spec.cmd, ' ') or spec.cmd
    local set, detectors = config.detectors(name), {}
    for _, d in ipairs({ 'hook', 'osc', 'idle', 'exit' }) do
      if set[d] then
        detectors[#detectors + 1] = d
      end
    end
    local info = ('%s: `%s` (layout %s, detect %s)'):format(name, cmd, config.layout(name), table.concat(detectors, ', '))
    if exe and vim.fn.executable(exe) == 1 then
      health.ok(info .. ' -> ' .. vim.fn.exepath(exe))
    else
      health.error(info, { ('`%s` is not on $PATH'):format(exe or '?') })
    end
    local kind = config.hook_kind(name, spec)
    if kind and config.detectors(name).hook then
      kinds[kind] = true
    end
  end

  health.start('agents.nvim: hooks')
  local script = hooks.script()
  if vim.fn.executable(script) == 1 then
    health.ok('notify script: ' .. script)
  else
    health.error('notify script missing or not executable: ' .. script, { 'chmod +x ' .. script })
  end
  if vim.tbl_isempty(kinds) then
    health.info('no configured agent uses hooks (claude / codex / devin)')
  end
  for _, kind in ipairs(vim.tbl_keys(kinds)) do
    local path = hooks.kinds[kind].path()
    local missing = {}
    if hooks.installed(kind) then
      missing = hooks.kinds[kind].missing()
    end
    if #missing > 0 then
      health.warn(
        ('%s hooks in %s are from an older version; missing: %s'):format(kind, path, table.concat(missing, ', ')),
        { ':Agents install-hooks ' .. kind .. ' (adds only what is missing)' }
      )
    elseif hooks.installed(kind) then
      health.ok(('%s hooks installed in %s'):format(kind, path))
    elseif hooks.stale(kind) then
      health.error(
        ('%s hooks in %s run an agents-notify that no longer exists, so they fail; "done" falls back to the idle heuristic'):format(kind, path),
        { ':Agents install-hooks ' .. kind .. ' (points them at ' .. script .. ')' }
      )
    else
      health.warn(
        ('%s hooks are not installed in %s; "done" falls back to the idle heuristic'):format(kind, path),
        { ':Agents install-hooks ' .. kind }
      )
    end
  end
end

return M
