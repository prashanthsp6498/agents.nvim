# agents.nvim

Toggle CLI coding agents (Claude Code, Codex, any command) in a tab, split or float with one key, and get notified inside Neovim when they finish a turn or need input. Neovim 0.13+, no dependencies.

## Setup
```lua
vim.pack.add({ 'https://github.com/prashanthsp6498/agents.nvim' })
require('agents').setup({
  default = 'claude',
  agents = { claude = { cmd = { 'claude' } }, codex = { cmd = { 'codex' }, keys = '<leader>ax' } },
})
```
`setup({})` alone runs Claude Code. Run `:Agents install-hooks claude` (or `codex`, `devin`) once for exact "done" / "needs input" notifications.

## Usage
- `<C-\><C-a>` toggles the agent (normal and terminal mode) · `<leader>al` pick · `<leader>ak` kill.
- `<leader>as` sends `@file`; in visual mode it sends `path:lines` plus the selected code.
- The agent follows the project of the buffer or terminal you're in; `:Agents new claude` opens another instance (claude#2).
- Statusline: `require('agents').statusline()` shows each agent's state (working, done, needs input).
- Everything else: `:help agents`. Tests: `make test`.
