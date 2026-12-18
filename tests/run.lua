-- Minimal test runner: nvim --clean --headless -l tests/run.lua [filter]
-- Each tests/*_spec.lua returns a list of { name, fn }.
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(vim.fn.fnamemodify(arg[0], ':p'))))
vim.opt.rtp:prepend(root)
package.path = root .. '/tests/?.lua;' .. package.path
vim.env.AGENTS_TEST_ROOT = root

local filter = arg[1]
local files = vim.fn.glob(root .. '/tests/*_spec.lua', false, true)
table.sort(files)

local h = require('helpers')
local passed, failed = 0, {}
for _, file in ipairs(files) do
  local tests = dofile(file)
  local fname = vim.fn.fnamemodify(file, ':t:r')
  for _, t in ipairs(tests) do
    local name = fname .. ': ' .. t[1]
    if not filter or name:find(filter, 1, true) then
      h.reset()
      local ok, err = xpcall(t[2], debug.traceback)
      if ok then
        passed = passed + 1
        io.write('ok   ' .. name .. '\n')
      else
        failed[#failed + 1] = name
        io.write('FAIL ' .. name .. '\n' .. tostring(err) .. '\n')
      end
    end
  end
end
h.reset()
io.write(('\n%d passed, %d failed\n'):format(passed, #failed))
os.exit(#failed == 0 and 0 or 1)
