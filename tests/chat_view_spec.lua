-- Headless checks for the live chat view: opens at the bottom, pins the first
-- prompt in the winbar, and leaves insert mode after sending. Run from the
-- repository root:
--   nvim -u NONE -l tests/chat_view_spec.lua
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

vim.o.columns = 120
vim.o.lines = 40

-- A conversation much taller than the window.
local function long_log(first_prompt)
  local log = { { role = 'user', text = first_prompt } }
  for index = 1, 40 do
    log[#log + 1] = { role = 'assistant', text = ('answer %d'):format(index) }
    log[#log + 1] = { role = 'user', text = ('follow-up %d'):format(index) }
  end
  return log
end

local supervisor = require 'conductor.supervisor'
local first = { id = 1, name = 'first', status = 'idle', handle = {}, log = long_log 'fix the 100% bug\nin the parser', partial = '' }
local second = { id = 2, name = 'second', status = 'idle', handle = {}, log = long_log(('long prompt '):rep(30)), partial = '' }
local empty = { id = 3, name = 'empty', status = 'idle', handle = {}, log = {}, partial = '' }
supervisor.instances[1] = first
supervisor.instances[2] = second
supervisor.instances[3] = empty
supervisor.list = function()
  return { first, second, empty }
end
local external = require 'conductor.external'
external.list_cached = function()
  return {}
end
external.refresh_async = function() end
require('conductor.review').cached_count = function()
  return nil
end

require('conductor').setup { sidebar = { persist = false } }
local chatlog = require 'conductor.chatlog'

local function log_window()
  for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if chatlog.is_shell_window(window) and vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(window)):match 'conductor://chat/' then
      return window
    end
  end
end

local function at_bottom(instance)
  local window = log_window()
  return vim.api.nvim_win_get_cursor(window)[1] == vim.api.nvim_buf_line_count(instance.chat_bufnr)
end

-- 1. Opens at the bottom.
chatlog.open(first)
check(at_bottom(first), 'first open puts the cursor on the last line')
-- Markdown renderers hide `## ` headers by concealing them: the log window
-- needs a conceal level even though the global default here is 0.
check(vim.wo[log_window()].conceallevel == 3, 'first open sets conceallevel 3 on the log window')
vim.api.nvim_win_set_cursor(log_window(), { 1, 0 })
vim.wo[log_window()].conceallevel = 0
chatlog.open(second)
check(at_bottom(second), 'swapping in another session starts at its bottom')
check(vim.wo[log_window()].conceallevel == 3, 'swapping in another session re-applies conceallevel 3')
vim.api.nvim_win_set_cursor(log_window(), { 1, 0 })
chatlog.open(first)
check(vim.api.nvim_win_get_cursor(log_window())[1] == 1, 'swapping back after scrolling up restores the cursor')

-- 2. First prompt pinned in the winbar.
local winbar = vim.wo[log_window()].winbar
check(winbar:find('You: ', 1, true) ~= nil, 'winbar has the "You:" label (got ' .. winbar .. ')')
check(winbar:find('fix the 100%% bug in the parser', 1, true) ~= nil, 'winbar shows the first prompt on one line with % escaped')
check(winbar:find('follow-up', 1, true) == nil, 'winbar shows the first prompt, not a later one')
chatlog.open(second)
winbar = vim.wo[log_window()].winbar
check(winbar:sub(-3) == '…', 'long first prompt is cut with an ellipsis')
local window_width = vim.api.nvim_win_get_width(log_window())
local rendered = winbar:gsub('%%#%w+#', '')
check(vim.fn.strdisplaywidth(rendered) <= window_width, 'cut prompt fits the window width')
-- Resizing re-cuts the winbar without a re-render. Headless Neovim does not
-- fire WinResized on its own, so fire it after the resize.
local function rendered_width()
  return vim.fn.strdisplaywidth((vim.wo[log_window()].winbar:gsub('%%#%w+#', '')))
end
local wide_width = rendered_width()
-- The log window needs a side neighbour to give its width to.
local chat_window = log_window()
vim.cmd 'topleft vnew'
local neighbour = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_width(chat_window, 50)
vim.api.nvim_exec_autocmds('WinResized', {})
check(rendered_width() <= 50 and rendered_width() < wide_width, 'narrowing the window re-cuts the winbar (got ' .. rendered_width() .. ')')
vim.api.nvim_win_close(neighbour, true)
vim.api.nvim_set_current_win(chat_window)
vim.api.nvim_exec_autocmds('WinResized', {})
check(rendered_width() > 50, 'widening the window lengthens the winbar again (got ' .. rendered_width() .. ')')

chatlog.open(empty)
check(vim.wo[log_window()].winbar == '', 'no winbar before the first user message')
local first_line = vim.api.nvim_buf_get_lines(first.chat_bufnr, 0, -1, false)
check(vim.tbl_contains(first_line, 'fix the 100% bug'), 'first prompt also stays in the scrolling log')

-- 3. Normal mode after sending.
chatlog.open(first)
local submitted
local accept = true
supervisor.submit = function(_, text)
  submitted = text
  return accept
end
-- The mode after <CR> is probed by typing `ix`: in normal mode `i` enters
-- insert and only `x` is typed; still in insert mode, `ix` is typed. (Feeding
-- with the `!` flag to stay in insert mode crashes `nvim -l`.)
local function input_text()
  return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false), '\n')
end
local sidebar = require 'conductor.sidebar'
local function focus_input()
  vim.api.nvim_set_current_win(log_window())
  vim.api.nvim_feedkeys('i', 'mx', false) -- chat `i` focuses the input bar
  vim.api.nvim_buf_set_lines(0, 0, -1, false, {})
end

-- Sessions pane closed: a real prompt stays in the input bar, in normal mode
-- (no jump to a new tab).
local tab_count = #vim.api.nvim_list_tabpages()
focus_input()
local input_buf = vim.api.nvim_get_current_buf()
vim.api.nvim_feedkeys('iearly' .. vim.keycode '<CR>' .. 'ix' .. vim.keycode '<Esc>', 'mx', false)
vim.wait(50)
check(submitted == 'early', 'prompt was sent with the pane closed (got ' .. tostring(submitted) .. ')')
check(vim.api.nvim_get_current_buf() == input_buf, 'pane closed: focus stays in the input bar')
check(#vim.api.nvim_list_tabpages() == tab_count, 'pane closed: no new tab is opened')
check(input_text() == 'x', 'pane closed: input cleared and normal mode (got [' .. input_text() .. '])')

-- Usual layout: sessions pane on the left, chat opened from it on the same tab.
-- The pane opens on its own tab first, so closing the old chat windows does
-- not close the last window.
sidebar.open()
local sidebar_window = vim.api.nvim_get_current_win()
chatlog.close(first)
vim.api.nvim_set_current_win(sidebar_window)
chatlog.open(first)

-- A real prompt: input cleared, then focus moves to the live sessions pane
-- in normal mode.
focus_input()
check(vim.api.nvim_get_current_buf() == input_buf, 'input bar focused beside the pane (precondition)')
vim.api.nvim_feedkeys('ihello' .. vim.keycode '<CR>', 'mx', false)
vim.wait(500, function()
  return sidebar.is_window(vim.api.nvim_get_current_win())
end)
check(submitted == 'hello', 'prompt was sent (got ' .. tostring(submitted) .. ')')
check(table.concat(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), '') == '', 'input is cleared after sending')
check(sidebar.is_window(vim.api.nvim_get_current_win()), 'focus moves to the live sessions pane after sending')
check(vim.api.nvim_get_mode().mode == 'n', 'normal mode in the sessions pane (got ' .. vim.api.nvim_get_mode().mode .. ')')

-- A successful `/` command stays in the input bar, in normal mode.
focus_input()
vim.api.nvim_feedkeys('i/fork' .. vim.keycode '<CR>' .. 'ix' .. vim.keycode '<Esc>', 'mx', false)
vim.wait(50)
check(submitted == '/fork', 'command was sent (got ' .. tostring(submitted) .. ')')
check(vim.api.nvim_get_current_buf() == input_buf, 'a `/` command keeps focus in the input bar')
check(input_text() == 'x', 'input cleared and normal mode after a command (got [' .. input_text() .. '])')

accept = false
focus_input()
vim.api.nvim_feedkeys('i/bogus' .. vim.keycode '<CR>' .. 'ix' .. vim.keycode '<Esc>', 'mx', false)
check(input_text() == '/bogusix', 'refused input keeps its text and stays in insert mode (got [' .. input_text() .. '])')

-- 5. The chat buffer exposes its session folder for the statusline.
-- `redrawstatus!` segfaults Neovim 0.12.6 under `nvim -l` at this point of the
-- spec (also on main, without this feature); the checks below evaluate the
-- statusline directly, so skip the real redraw.
require('conductor.statusline').refresh = function() end
local function update()
  vim.api.nvim_exec_autocmds('User', { pattern = 'ConductorUpdate', modeline = false })
end
local function chat_statusline()
  return vim.api.nvim_eval_statusline(vim.wo[log_window()].statusline, { winid = log_window() }).str
end
chatlog.open(empty)
check(vim.b[empty.chat_bufnr].conductor_cwd == nil, 'instance without a folder sets none')
check(chat_statusline():match 'conductor://chat/3' ~= nil, 'statusline falls back to the buffer name (got ' .. chat_statusline() .. ')')
local buffer_name = vim.api.nvim_buf_get_name(empty.chat_bufnr)
local buffer_count = #vim.api.nvim_list_bufs()
first.cwd = 'D:/work/100%/repo'
chatlog.open(first)
check(vim.b[first.chat_bufnr].conductor_cwd == 'D:/work/100%/repo', 'folder set as soon as the chat opens')
check(chat_statusline() == ' D:/work/100%/repo', 'statusline shows the folder with % escaped (got ' .. chat_statusline() .. ')')
chatlog.open(empty)
empty.cwd = 'D:/work/other'
update()
check(vim.b[empty.chat_bufnr].conductor_cwd == 'D:/work/other', 'folder follows the instance on update')
check(chat_statusline() == ' D:/work/other', 'statusline follows the swapped-in session (got ' .. chat_statusline() .. ')')
check(vim.b[empty.chat_bufnr].conductor_session_path == nil, 'session file path is no longer exposed')
check(vim.api.nvim_buf_get_name(empty.chat_bufnr) == buffer_name, 'buffer is not renamed')
check(#vim.api.nvim_list_bufs() == buffer_count, 'no extra buffers created')

if failures > 0 then
  print(('%d check(s) failed'):format(failures))
  vim.cmd 'cquit 1'
end
print 'all checks passed'
vim.cmd 'qall!'
