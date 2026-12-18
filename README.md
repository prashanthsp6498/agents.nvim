# agents.nvim

> [!NOTE]
> Works, but young.

Run CLI coding agents (Claude Code, Codex, Devin, any command) inside Neovim, one key away, and
know when they finish. The agent's own TUI runs untouched in a terminal buffer; the plugin only
starts it, toggles it, and listens for "done" and "needs input".

- One key: start the agent, jump to it, or jump back. It keeps running while hidden.
- Tab, vertical split or float, per agent.
- One session per agent per project. The project follows the buffer you're in, including a
  `:terminal` you `cd`'d somewhere.
- Notifications through `vim.notify` when an agent is done, needs input, or exits.
- Pure Lua, no dependencies.

## Usage

> [!TIP]
> [Demo: Workflow](https://github.com/prashanthsp6498/agents.nvim/issues/1)

Hit `<C-\><C-a>` (normal or terminal mode) to toggle the default agent. Hit it again to go back.

    :Agents

Everything is a subcommand, with completion:

```vim
:Agents toggle codex          " toggle a named agent
:Agents new claude            " another instance: claude#2, claude#3, ...
:Agents pick                  " list agents and their state
:'<,'>Agents send             " send path:lines + the selected code
:Agents kill claude#2
:Agents install-hooks claude  " exact done / needs-input (also: codex, devin)
```

Default keys (set any to `false` in `setup()`):

- `<C-\><C-a>` toggle · `<leader>al` pick · `<leader>ak` kill
- `<leader>as` send `@file`; in visual mode, send `path:lines` and the code
- `keys = '<leader>ax'` on an agent gives it its own toggle

Knowing when it's done,

- With hooks installed, the agent calls back over `$NVIM`. `install-hooks` shows the change
  first and keeps a `.bak`.
- Without hooks: OSC 9 / 777 terminal notifications, then quiet output after you hit Enter
  (shown as `idle?`).

Statusline and tab names (`claude ●` working, `✓` done, `!` needs input):

```lua
vim.o.statusline = "%<%f %h%m%r%=%{%v:lua.require'agents'.statusline()%}  %-14.(%l,%c%V%) %P"
vim.o.tabline = "%!v:lua.require'agents'.tabline()"
```

Claude is kept off the alternate screen so normal-mode scrolling reaches all of its output; set
`alt_screen = true` for its own full-screen view.

See [help file](./doc/agents.txt) for options, the Lua API and `User` events.

## Install

```lua
vim.pack.add{ 'https://github.com/prashanthsp6498/agents.nvim' }
require('agents').setup({
  default = 'claude',
  agents = {
    claude = { cmd = { 'claude' } },
    codex  = { cmd = { 'codex' }, keys = '<leader>ax' },
  },
})
```

`setup({})` alone runs Claude Code.

Requirements:

- Nvim 0.13+
- An agent CLI on `$PATH`: [Claude Code](https://docs.claude.com/en/docs/claude-code),
  [Codex](https://github.com/openai/codex), [Devin](https://docs.devin.ai/cli), or anything else

Check the setup with `:checkhealth agents`.
