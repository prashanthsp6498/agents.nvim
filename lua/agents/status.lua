---@mod agents.status Statusline and tabline components
local session = require('agents.session')

local M = {}

M.highlights = {
  AgentsStarting = { link = 'Comment' },
  AgentsWorking = { link = 'DiagnosticWarn' },
  AgentsRunning = { link = 'Normal' },
  AgentsDone = { link = 'DiagnosticOk' },
  AgentsIdle = { link = 'DiagnosticHint' },
  AgentsNeedsInput = { link = 'DiagnosticError' },
  AgentsExited = { link = 'Comment' },
}

function M.setup_highlights()
  for name, hl in pairs(M.highlights) do
    hl = vim.tbl_extend('force', { default = true }, hl)
    vim.api.nvim_set_hl(0, name, hl)
  end
end

---Badge for a session: text and highlight group.
---@param s agents.Session
---@return string text, string hl, string label
function M.badge(s)
  local st = s.status
  if st == 'starting' and not s.last_output_at then
    return '…', 'AgentsStarting', 'starting'
  elseif st == 'working' then
    return '●', 'AgentsWorking', 'working'
  elseif st == 'exited' then
    return '✗', 'AgentsExited', 'exited'
  elseif not s.seen and st == 'needs_input' then
    return '!', 'AgentsNeedsInput', 'needs input'
  elseif not s.seen and st == 'done' then
    if s.source == 'idle' then
      return 'idle?', 'AgentsIdle', 'idle?'
    end
    return '✓', 'AgentsDone', 'done'
  end
  return '○', 'AgentsRunning', 'running'
end

---Human readable state, for lists and the picker.
---@param s agents.Session
function M.label(s)
  local _, _, label = M.badge(s)
  if s.status == 'exited' then
    label = ('exited (%s)'):format(tostring(s.exit_code))
  end
  return label
end

-- Project directory of the default agent, for the statusline. Resolving it
-- walks the filesystem (and may run lsof), too slow for every redraw, so it
-- is cached per buffer and cwd and dropped when either may have changed.
local cwd_cache = {} ---@type table<string, string|false>

---Forget cached project directories.
function M.invalidate()
  cwd_cache = {}
end

---@return string?
local function project_dir()
  local key = vim.api.nvim_get_current_buf() .. '\0' .. vim.fn.getcwd()
  local dir = cwd_cache[key]
  if dir == nil then
    local config = require('agents.config')
    local ok, c = pcall(config.resolve_cwd, config.options.default)
    dir = ok and c or false
    cwd_cache[key] = dir
  end
  return dir or nil
end

---Statusline string with a badge per session.
---@param opts? { hl?: boolean, all?: boolean, sep?: string }
---  hl: include %#Group# highlights (default true)
---  all: include sessions of other projects (default false)
---@return string
function M.statusline(opts)
  opts = opts or {}
  local hl = opts.hl ~= false
  local cwd = not opts.all and project_dir() or nil
  local parts = {}
  for _, s in ipairs(session.all()) do
    if not cwd or s.cwd == cwd or session.is_current(s) then
      local text, group = M.badge(s)
      local item = s.label .. ' ' .. text
      if hl then
        item = ('%%#%s#%s%%*'):format(group, item)
      end
      parts[#parts + 1] = item
    end
  end
  return table.concat(parts, opts.sep or ' ')
end

---Label of a tab: agent name for agent tabs, else the buffer name tail.
---@param tabnr integer
function M.tab_label(tabnr)
  local tab = vim.api.nvim_list_tabpages()[tabnr]
  local name = tab and vim.t[tab].agent_name
  local win = vim.api.nvim_tabpage_get_win(tab)
  local buf = vim.api.nvim_win_get_buf(win)
  if name then
    local s = session.from_buf(buf)
    if s then
      local text = M.badge(s)
      return name .. ' ' .. text
    end
    return name
  end
  local bufname = vim.api.nvim_buf_get_name(buf)
  local label = bufname == '' and '[No Name]' or vim.fn.fnamemodify(bufname, ':t')
  if vim.bo[buf].modified then
    label = label .. ' +'
  end
  return label
end

---A complete tabline that names agent tabs. Use with
---  vim.o.tabline = "%!v:lua.require'agents'.tabline()"
function M.tabline()
  local out = {}
  local cur = vim.fn.tabpagenr()
  for i = 1, vim.fn.tabpagenr('$') do
    out[#out + 1] = (i == cur and '%#TabLineSel#' or '%#TabLine#')
      .. '%'
      .. i
      .. 'T '
      .. M.tab_label(i):gsub('%%', '%%%%')
      .. ' '
  end
  out[#out + 1] = '%#TabLineFill#%T'
  return table.concat(out)
end

function M.redraw()
  M.invalidate()
  pcall(vim.cmd.redrawstatus, { bang = true })
  pcall(vim.cmd.redrawtabline)
end

return M
