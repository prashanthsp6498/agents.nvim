# agents.nvim

> [!NOTE]
> Works, but young.

Run CLI coding agents (Claude Code, Codex, Devin, any command) inside Neovim, one key away, and
know when they finish. The agent's own TUI runs untouched in a terminal buffer.

![demo](./assets/demo.gif)

- One key: start the agent, jump to it, or jump back. It keeps running while hidden.
- Tab, vertical split or float, per agent.
- One session per agent per project. The project follows the buffer you're in.
- Notifications through `vim.notify` when an agent is done, needs input, or exits.
- Pure Lua, no dependencies.

## Install

Requires Nvim 0.13+ and an agent CLI on `$PATH`.

```lua
-- vim.pack
vim.pack.add({ 'https://github.com/prashanthsp6498/agents.nvim' })
require('agents').setup({})

-- lazy.nvim
{ 'prashanthsp6498/agents.nvim', opts = {} }
```

`setup({})` runs Claude Code. More agents:

```lua
require('agents').setup({
  default = 'claude',
  agents = {
    claude = { cmd = { 'claude' } },
    codex  = { cmd = { 'codex' }, keys = '<leader>ax' }, -- its own toggle key
  },
})
```

Check the setup with `:checkhealth agents`.

## Usage

Hit `<C-\><C-a>` (normal or terminal mode) to toggle the default agent. Hit it again to go back.

```vim
:Agents toggle codex          " toggle a named agent
:Agents new claude            " another instance: claude#2, claude#3, ...
:Agents pick                  " list agents and their state
:'<,'>Agents send             " send path:lines + the selected code
:Agents kill claude#2
```

Default keys (set any to `false` in `setup()`):

| Key          | Mode   | Action                                    |
| ------------ | ------ | ----------------------------------------- |
| `<C-\><C-a>` | n, t   | Toggle the default agent                  |
| `<leader>al` | n      | Pick an agent                             |
| `<leader>as` | n      | Send the current file as `@file`          |
| `<leader>as` | v      | Send the selection as `path:lines` + code |
| `<leader>ak` | n      | Kill the current agent                    |

## Done / needs-input detection

Works out of the box by watching the agent's output. For exact results, install the agent's hooks:

```vim
:Agents install-hooks claude   " also: codex, devin
```

> [!IMPORTANT]
> This edits your global agent config (`~/.claude/settings.json`, `~/.codex/config.toml` or
> `~/.config/devin/config.json`). You review the diff before anything is written, and a `.bak`
> copy is kept.

## Statusline

Badges: `claude ●` working, `✓` done, `!` needs input.

```lua
vim.o.statusline = "%f %m%=%{%v:lua.require'agents'.statusline()%}"
vim.o.tabline = "%!v:lua.require'agents'.tabline()" -- optional: names agent tabs
```

See [`:help agents`](./doc/agents.txt) for all options, the Lua API and `User` events.
