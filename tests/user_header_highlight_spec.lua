-- Headless checks for the green `## You` header highlight. Run from the
-- repository root:
--   nvim -u NONE -l tests/user_header_highlight_spec.lua
-- Exits non-zero on failure.
package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
for name in pairs(package.loaded) do
  if name:match '^conductor' then
    package.loaded[name] = nil
  end
end

local failures = 0
local function check(condition, message)
  if condition then
    print('ok    ' .. message)
  else
    failures = failures + 1
    print('FAIL  ' .. message)
  end
end

local highlights = require 'conductor.highlights'
local namespace = highlights.namespace()

---Rows (0-based) carrying a ConductorUserHeader extmark.
local function highlighted_rows(bufnr)
  local rows = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, namespace, 0, -1, { details = true })) do
    if mark[4].hl_group == 'ConductorUserHeader' then
      rows[#rows + 1] = mark[2]
    end
  end
  return rows
end

local bufnr = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
  '# session',
  '',
  '## You',
  'hello ## You',
  '',
  '## Agent',
  'hi',
  '',
  '## You',
  'again',
})

highlights.highlight_user_headers(bufnr)
local rows = highlighted_rows(bufnr)
check(#rows == 2, 'exactly the two `## You` lines are highlighted')
check(rows[1] == 2 and rows[2] == 8, 'highlights sit on rows 3 and 9')

local group = vim.api.nvim_get_hl(0, { name = 'ConductorUserHeader' })
check(type(group.fg) == 'number' and group.bold == true, 'ConductorUserHeader is defined with a colour and bold')

-- Re-render with fewer headers: stale marks must be cleared.
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '## Agent', 'only agent' })
highlights.highlight_user_headers(bufnr)
check(#highlighted_rows(bufnr) == 0, 'a re-render clears stale highlights and skips `## Agent`')

-- The picker preview path applies it too.
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '## You', 'question' })
require('conductor.picker').highlight_markdown_preview(bufnr)
check(#highlighted_rows(bufnr) == 1, 'picker previews highlight `## You`')

-- A user-defined group is not overwritten.
vim.api.nvim_set_hl(0, 'ConductorUserHeader', { fg = 0x123456 })
vim.api.nvim_exec_autocmds('ColorScheme', {})
check(vim.api.nvim_get_hl(0, { name = 'ConductorUserHeader' }).fg == 0x123456, 'a user override survives ColorScheme')

-- Invalid buffers are ignored.
vim.api.nvim_buf_delete(bufnr, { force = true })
check(pcall(highlights.highlight_user_headers, bufnr), 'an invalid buffer is a no-op')

if failures > 0 then
  print(('%d failure(s)'):format(failures))
  os.exit(1)
end
print 'all passed'
os.exit(0)
