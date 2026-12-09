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

---ConductorUserHeader extmarks as { row (0-based), priority }.
local function header_marks(bufnr)
  local marks = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, namespace, 0, -1, { details = true })) do
    if mark[4].line_hl_group == 'ConductorUserHeader' then
      marks[#marks + 1] = { row = mark[2], priority = mark[4].priority }
    end
  end
  return marks
end

---Rows (0-based) carrying a ConductorUserHeader line highlight.
local function highlighted_rows(bufnr)
  return vim.tbl_map(function(mark)
    return mark.row
  end, header_marks(bufnr))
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

-- Markdown renderers (e.g. markview.nvim) colour heading lines with a
-- `line_hl_group` at the default priority 4096; a line highlight's text colour
-- overrides inline ones, so the header must be a line highlight that outranks it.
local marks = header_marks(bufnr)
check(#marks == 2 and marks[1].priority > 4096 and marks[2].priority > 4096, 'header line highlight outranks default-priority line highlights')

local screen_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_win_set_buf(0, screen_buf)
vim.api.nvim_set_hl(0, 'ConductorTestRendererHeading', { fg = 0xff0000, bg = 0x202020 })
vim.api.nvim_buf_set_lines(screen_buf, 0, -1, false, { '## You' })
vim.cmd 'redraw!'
local plain_attr = vim.fn.screenattr(1, 4)
highlights.highlight_user_headers(screen_buf)
vim.cmd 'redraw!'
local header_attr = vim.fn.screenattr(1, 4)
vim.api.nvim_buf_set_extmark(screen_buf, vim.api.nvim_create_namespace 'conductor_test_renderer', 0, 0, { line_hl_group = 'ConductorTestRendererHeading' })
vim.cmd 'redraw!'
check(header_attr ~= plain_attr and vim.fn.screenattr(1, 4) == header_attr, 'the header stays green under a renderer heading line highlight')
vim.api.nvim_buf_delete(screen_buf, { force = true })

local group = vim.api.nvim_get_hl(0, { name = 'ConductorUserHeader' })
check(group.fg == 0x12c000 and group.bold == true, 'ConductorUserHeader defaults to bold #12c000')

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

-- Content rewrites announce themselves so renderers (e.g. markview.nvim) can
-- redraw buffers that changed while another window was current.
local announced = {}
local augroup = vim.api.nvim_create_augroup('ConductorContentChangedSpec', { clear = true })
vim.api.nvim_create_autocmd('User', {
  group = augroup,
  pattern = 'ConductorContentChanged',
  callback = function(event)
    announced[#announced + 1] = event.data and event.data.buf
  end,
})
highlights.content_changed(bufnr)
check(#announced == 1 and announced[1] == bufnr, 'content_changed fires User ConductorContentChanged with the buffer')

-- Invalid buffers are ignored.
vim.api.nvim_buf_delete(bufnr, { force = true })
check(pcall(highlights.highlight_user_headers, bufnr), 'an invalid buffer is a no-op')
announced = {}
check(pcall(highlights.content_changed, bufnr) and #announced == 0, 'content_changed on an invalid buffer is a no-op')
vim.api.nvim_del_augroup_by_id(augroup)

if failures > 0 then
  print(('%d failure(s)'):format(failures))
  os.exit(1)
end
print 'all passed'
os.exit(0)
