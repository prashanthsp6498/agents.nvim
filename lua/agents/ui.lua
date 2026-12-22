---@mod agents.ui Toggle logic, layouts, picker
local config = require('agents.config')
local session = require('agents.session')
local detect = require('agents.detect')
local notify = require('agents.notify')
local status = require('agents.status')

local api = vim.api
local M = {}

---@param v number  fraction (<= 1) or absolute size
---@param total integer
local function size(v, total)
  if v <= 1 then
    v = math.floor(total * v)
  end
  return math.max(1, math.min(total, math.floor(v)))
end

---@param tab integer?
local function tab_valid(tab)
  return tab and api.nvim_tabpage_is_valid(tab)
end

---@param win integer?
local function win_valid(win)
  return win and api.nvim_win_is_valid(win)
end

---@param win integer
local function is_float(win)
  return api.nvim_win_get_config(win).relative ~= ''
end

---Window in `tab` that shows `buf`.
---@param tab integer
---@param buf integer
---@return integer?
local function win_in_tab(tab, buf)
  for _, w in ipairs(api.nvim_tabpage_list_wins(tab)) do
    if api.nvim_win_get_buf(w) == buf then
      return w
    end
  end
end

---Open a window for `buf` in the given layout and make it current.
---@param layout string
---@param buf integer
---@param name string
---@return integer win
function M.open_window(layout, buf, name)
  if layout == 'float' then
    local o = config.options.float
    local width = size(o.width or 0.85, vim.o.columns)
    local height = size(o.height or 0.85, vim.o.lines - vim.o.cmdheight - 2)
    return api.nvim_open_win(buf, true, {
      relative = 'editor',
      width = width,
      height = height,
      row = math.floor((vim.o.lines - vim.o.cmdheight - height) / 2) - 1,
      col = math.floor((vim.o.columns - width) / 2),
      border = o.border or 'rounded',
      title = ' ' .. name .. ' ',
      title_pos = 'center',
      zindex = 45,
    })
  elseif layout == 'vsplit' then
    local o = config.options.vsplit
    local win = api.nvim_open_win(buf, true, {
      split = o.side == 'left' and 'left' or 'right',
      win = -1,
      width = size(o.width or 0.4, vim.o.columns),
    })
    vim.wo[win].winfixwidth = true
    return win
  end
  -- tab
  local sb = vim.o.switchbuf
  vim.o.switchbuf = ''
  local ok, err = pcall(vim.cmd, ('tab sbuffer %d'):format(buf))
  vim.o.switchbuf = sb
  if not ok then
    error(err, 0)
  end
  vim.t.agent_name = name
  return api.nvim_get_current_win()
end

---Record where the user was, so toggling back can return there.
---@param s agents.Session
local function remember(s)
  if session.is_current(s) then
    return
  end
  s.prev_tab = api.nvim_get_current_tabpage()
  s.prev_win = api.nvim_get_current_win()
end

---Put a reopened window back where the user was reading.
---@param s agents.Session
---@param view table  from hide()
local function restore_view(s, view)
  if view.at_end then
    -- stay on the last line, so the window keeps following new output
    api.nvim_win_set_cursor(0, { api.nvim_buf_line_count(s.bufnr), 0 })
  else
    vim.fn.winrestview(view)
  end
end

---@param s agents.Session
---@param keep_normal? boolean  stay in Normal mode: entering terminal mode jumps to the input
local function after_focus(s, keep_normal)
  s.seen = true
  session.touch(s)
  status.redraw()
  if config.options.start_insert and not keep_normal and s.status ~= 'exited' then
    vim.cmd.startinsert()
  end
end

---@param name string
local function hook_notice(name)
  if not config.options.hook_notice or not config.detectors(name).hook then
    return
  end
  local kind = config.hook_kind(name, config.options.agents[name])
  if kind then
    vim.schedule(function()
      require('agents.hooks').maybe_notice(kind)
    end)
  end
end

---Start a new session for `name` in `cwd`.
---@param name string
---@param cwd string
---@param instance? integer  default 1
---@return agents.Session?
function M.start(name, cwd, instance)
  instance = instance or 1
  local err = session.check(name, cwd)
  if err then
    notify.error(err)
    return nil
  end
  local label = session.label(name, instance)
  local prev_tab, prev_win = api.nvim_get_current_tabpage(), api.nvim_get_current_win()
  local layout = config.layout(name)
  local buf = api.nvim_create_buf(true, false)
  local ok, win = pcall(M.open_window, layout, buf, label)
  if not ok then
    pcall(api.nvim_buf_delete, buf, { force = true })
    notify.error(('%s: cannot open window: %s'):format(label, win))
    return nil
  end
  local s
  s, err = session.start(name, cwd, { on_exit = detect.on_exit }, instance)
  if not s then
    if layout == 'tab' then
      pcall(vim.cmd.tabclose)
    else
      pcall(api.nvim_win_close, win, true)
    end
    pcall(api.nvim_buf_delete, buf, { force = true })
    notify.error(err or (label .. ': failed to start'))
    return nil
  end
  s.prev_tab, s.prev_win = prev_tab, prev_win
  s.win = win
  s.tabpage = layout == 'tab' and api.nvim_get_current_tabpage() or nil
  detect.attach(s)
  hook_notice(name)
  after_focus(s)
  return s
end

---Restart an exited session in the current window.
---@param s agents.Session
---@return agents.Session?
function M.restart(s)
  local old = s.bufnr
  local win = api.nvim_get_current_win()
  local buf = api.nvim_create_buf(true, false)
  api.nvim_win_set_buf(win, buf)
  local ns, err = session.start(s.agent, s.cwd, { on_exit = detect.on_exit }, s.instance)
  if not ns then
    api.nvim_win_set_buf(win, old)
    pcall(api.nvim_buf_delete, buf, { force = true })
    notify.error(err or (s.label .. ': failed to restart'))
    return nil
  end
  -- the old buffer no longer belongs to a session: wiping it is a no-op for us
  if api.nvim_buf_is_valid(old) then
    pcall(api.nvim_buf_delete, old, { force = true })
  end
  ns.win = win
  if ns.layout == 'tab' and not is_float(win) then
    ns.tabpage = api.nvim_get_current_tabpage()
    vim.t.agent_name = ns.label
  end
  detect.attach(ns)
  after_focus(ns)
  return ns
end

---Show a session: jump to its tab or (re)open its split / float.
---@param s agents.Session
function M.show(s)
  if not api.nvim_buf_is_valid(s.bufnr) then
    session.remove(s)
    return M.start(s.agent, s.cwd, s.instance)
  end
  if session.is_current(s) then
    return after_focus(s)
  end
  remember(s)
  local view, reopened = s.view, false
  s.view = nil
  if s.layout == 'tab' then
    local win = tab_valid(s.tabpage) and win_in_tab(s.tabpage, s.bufnr)
    if win then
      api.nvim_set_current_tabpage(s.tabpage)
      api.nvim_set_current_win(win)
    else
      if tab_valid(s.tabpage) and vim.t[s.tabpage].agent_name == s.label then
        vim.t[s.tabpage].agent_name = nil
      end
      s.win = M.open_window('tab', s.bufnr, s.label)
      s.tabpage = api.nvim_get_current_tabpage()
      reopened = true
    end
  else
    local cur_tab = api.nvim_get_current_tabpage()
    if
      win_valid(s.win)
      and api.nvim_win_get_buf(s.win) == s.bufnr
      and api.nvim_win_get_tabpage(s.win) == cur_tab
    then
      api.nvim_set_current_win(s.win)
    else
      s.win = M.open_window(s.layout, s.bufnr, s.label)
      reopened = true
    end
  end
  if view and reopened then
    restore_view(s, view)
  end
  after_focus(s, view ~= nil)
end

---Leave the agent's window: back to the previous tab, or close the split / float.
---@param s agents.Session
function M.hide(s)
  local win = api.nvim_get_current_win()
  local cur_tab = api.nvim_get_current_tabpage()
  if vim.fn.mode() == 't' then
    s.view = nil
    vim.cmd.stopinsert()
  else
    s.view = vim.fn.winsaveview()
    s.view.at_end = s.view.lnum == api.nvim_buf_line_count(s.bufnr)
  end

  if s.layout ~= 'tab' or is_float(win) then
    if #api.nvim_tabpage_list_wins(cur_tab) > 1 or #api.nvim_list_tabpages() > 1 then
      if not pcall(api.nvim_win_close, win, false) then
        M.replace_in_window(win, s)
      end
    else
      M.replace_in_window(win, s)
    end
    if win_valid(s.prev_win) and s.prev_win ~= win then
      pcall(api.nvim_set_current_tabpage, api.nvim_win_get_tabpage(s.prev_win))
      pcall(api.nvim_set_current_win, s.prev_win)
    end
    status.redraw()
    return
  end

  -- tab layout
  if tab_valid(s.prev_tab) and s.prev_tab ~= cur_tab then
    api.nvim_set_current_tabpage(s.prev_tab)
    if win_valid(s.prev_win) and api.nvim_win_get_tabpage(s.prev_win) == s.prev_tab then
      api.nvim_set_current_win(s.prev_win)
    end
  elseif #api.nvim_list_tabpages() > 1 then
    pcall(vim.cmd, 'tabnext #')
    if api.nvim_get_current_tabpage() == cur_tab then
      vim.cmd.tabprevious()
    end
  else
    M.replace_in_window(win, s)
    vim.t.agent_name = nil
  end
  status.redraw()
end

---Show some other buffer in `win` so the agent buffer is hidden (keeps running).
---@param win integer
---@param s agents.Session
function M.replace_in_window(win, s)
  local alt = vim.fn.bufnr('#')
  if alt > 0 and alt ~= s.bufnr and vim.fn.buflisted(alt) == 1 and not session.from_buf(alt) then
    api.nvim_win_set_buf(win, alt)
    return
  end
  for _, b in ipairs(api.nvim_list_bufs()) do
    if b ~= s.bufnr and vim.bo[b].buflisted and api.nvim_buf_is_loaded(b) and not session.from_buf(b) then
      api.nvim_win_set_buf(win, b)
      return
    end
  end
  api.nvim_win_call(win, function()
    vim.cmd.enew()
  end)
end

---@param s agents.Session
---@return boolean
local function should_restart(s)
  local r = config.options.restart_on_toggle
  if r == 'ask' then
    return vim.fn.confirm(('%s exited (code %s). Restart it?'):format(s.label, tostring(s.exit_code)), '&Yes\n&No', 1)
      == 1
  end
  return r == true
end

---Toggle an existing session.
---@param s agents.Session
function M.toggle_session(s)
  if s.status == 'exited' then
    if session.is_current(s) then
      if should_restart(s) then
        return M.restart(s)
      end
      return M.hide(s)
    end
    s.shown_exited = true
    return M.show(s)
  end
  if session.is_current(s) then
    return M.hide(s)
  end
  return M.show(s)
end

---Session for an agent in the current project, if any.
---@param name string     agent name
---@param instance? integer exact instance; default: the most recently used one
---@return agents.Session?, string cwd
function M.current_session(name, instance)
  local cur = session.from_buf()
  if cur and cur.agent == name and (not instance or cur.instance == instance) then
    return cur, cur.cwd
  end
  local cwd = config.resolve_cwd(name)
  return session.find(name, cwd, instance), cwd
end

---@param name string
---@return string? agent, integer? instance
local function resolve_name(name)
  local agent, instance = session.parse(name)
  if not agent then
    notify.error(('unknown agent %q'):format(name))
  end
  return agent, instance
end

---Toggle an agent. Without a name: from inside any agent window go back,
---otherwise toggle the default agent. "claude" toggles the most recently used
---claude of this project (starting one if none), "claude#2" that instance.
---@param name? string
function M.toggle(name)
  if not name then
    local cur = session.from_buf()
    if cur then
      return M.toggle_session(cur)
    end
    name = config.options.default
  end
  local agent, instance = resolve_name(name)
  if not agent then
    return
  end
  local s, cwd = M.current_session(agent, instance)
  if not s then
    return M.start(agent, cwd, instance)
  end
  return M.toggle_session(s)
end

---Show an agent, starting it if needed. Never hides.
---@param name? string
function M.open(name)
  local agent, instance = resolve_name(name or config.options.default)
  if not agent then
    return
  end
  local s, cwd = M.current_session(agent, instance)
  if not s then
    return M.start(agent, cwd, instance)
  end
  if s.status == 'exited' then
    s.shown_exited = true
  end
  return M.show(s)
end

---Start another instance of an agent in the current project (claude#2, ...).
---@param name? string  agent name; default: the agent in the current window, else the default agent
---@return agents.Session?
function M.new(name)
  if not name then
    local cur = session.from_buf()
    name = cur and cur.agent or config.options.default
  end
  local agent = resolve_name(name)
  if not agent then
    return nil
  end
  local cur = session.from_buf()
  local cwd = (cur and cur.agent == agent) and cur.cwd or config.resolve_cwd(agent)
  return M.start(agent, cwd, session.free_instance(agent, cwd))
end

---Pick an agent with vim.ui.select: every session of this project, agents
---not started here yet, then sessions of other projects.
function M.pick()
  local items = {}
  local listed = {}
  for _, name in ipairs(config.agent_names()) do
    local cwd = config.resolve_cwd(name)
    local found = session.instances(name, cwd)
    for _, s in ipairs(found) do
      listed[s] = true
      items[#items + 1] = { label = s.label, cwd = cwd, session = s }
    end
    if #found == 0 then
      items[#items + 1] = { label = name, name = name, cwd = cwd }
    end
  end
  for _, s in ipairs(session.all()) do
    if not listed[s] then
      items[#items + 1] = { label = s.label, cwd = s.cwd, session = s, other = true }
    end
  end
  local width = 0
  for _, it in ipairs(items) do
    width = math.max(width, #it.label)
  end
  vim.ui.select(items, {
    prompt = 'Agents',
    kind = 'agents',
    format_item = function(it)
      local state = it.session and status.label(it.session) or 'not started'
      local line = ('%-' .. width .. 's  %-12s'):format(it.label, state)
      if it.other then
        line = line .. '  ' .. vim.fn.fnamemodify(it.cwd, ':~')
      end
      return line
    end,
  }, function(it)
    if not it then
      return
    end
    if it.session and session.get(it.session.id) == it.session then
      if it.session.status == 'exited' then
        it.session.shown_exited = true
      end
      M.show(it.session)
    elseif it.name then
      M.start(it.name, it.cwd)
    end
  end)
end

return M
