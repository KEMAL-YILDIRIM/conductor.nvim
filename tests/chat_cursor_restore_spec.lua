-- Headless checks for the live chat's per-session cursor memory and the
-- sidebar's `gp` key. Run from the repository root:
--   nvim -u NONE -l tests/chat_cursor_restore_spec.lua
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

vim.o.columns = 200
vim.o.lines = 50

-- A conversation much taller than the window.
local function long_log()
  local log = { { role = 'user', text = 'first prompt' } }
  for index = 1, 40 do
    log[#log + 1] = { role = 'assistant', text = ('answer %d'):format(index) }
    log[#log + 1] = { role = 'user', text = ('follow-up %d'):format(index) }
  end
  return log
end

local folder = vim.fs.normalize(vim.fn.tempname())
vim.fn.mkdir(folder, 'p')

local supervisor = require 'conductor.supervisor'
local first = { id = 1, name = 'first', adapter = 'pi', status = 'idle', cwd = folder, handle = {}, log = long_log(), partial = '', info = {} }
local second = { id = 2, name = 'second', adapter = 'pi', status = 'idle', cwd = folder, handle = {}, log = long_log(), partial = '', info = {} }
supervisor.instances[1] = first
supervisor.instances[2] = second

local externals = {}
local external = require 'conductor.external'
external.list_cached = function()
  return externals
end
external.refresh_async = function() end
external.find_live = function()
  return nil
end
require('conductor.review').cached_count = function()
  return nil
end
require('conductor.persist').save = function() end
require('conductor.persist').claimed_by = function()
  return nil
end

-- `redrawstatus!` segfaults Neovim under `nvim -l` (see chat_view_spec);
-- these checks never look at the statusline, so skip the real redraw.
require('conductor.statusline').refresh = function() end

require('conductor').setup { sidebar = { persist = false } }
local chatlog = require 'conductor.chatlog'
local sidebar = require 'conductor.sidebar'

local function log_window()
  for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if chatlog.is_shell_window(window) and vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(window)):match 'conductor://chat/' then
      return window
    end
  end
end

local function cursor_row()
  return vim.api.nvim_win_get_cursor(log_window())[1]
end

local function at_bottom(instance)
  return cursor_row() == vim.api.nvim_buf_line_count(instance.chat_bufnr)
end

-- 1. Cursor kept per session.
chatlog.open(first)
check(at_bottom(first), 'never shown before: opens at the bottom')
vim.api.nvim_win_set_cursor(log_window(), { 10, 0 })
chatlog.open(second)
check(at_bottom(second), 'the other session opens at its own bottom')
chatlog.open(first)
check(cursor_row() == 10, 'swapping back restores the scrolled-up cursor (got ' .. cursor_row() .. ')')

-- Reopening the session already shown keeps the cursor too.
chatlog.open(first)
check(cursor_row() == 10, 'reopening the shown session keeps the cursor (got ' .. cursor_row() .. ')')

-- At the bottom when left: back at the (new) bottom, even after it grew.
chatlog.open(second)
first.log[#first.log + 1] = { role = 'assistant', text = 'more\nlines\nwhile\naway' }
vim.api.nvim_win_set_cursor(log_window(), { vim.api.nvim_buf_line_count(second.chat_bufnr), 0 })
chatlog.open(first)
check(cursor_row() == 10, 'first still restored after its log grew')
vim.api.nvim_win_set_cursor(log_window(), { vim.api.nvim_buf_line_count(first.chat_bufnr), 0 })
chatlog.open(second)
check(at_bottom(second), 'left at the bottom: reopens at the bottom')
first.log[#first.log + 1] = { role = 'assistant', text = 'even\nmore\noutput' }
chatlog.open(first)
check(at_bottom(first), 'left at the bottom: reopens at the new bottom after growing')

-- Closing the chat remembers the position as well.
vim.api.nvim_win_set_cursor(log_window(), { 5, 0 })
sidebar.open()
local sidebar_win = vim.api.nvim_get_current_win()
chatlog.close(first)
vim.api.nvim_set_current_win(sidebar_win)
chatlog.open(first)
check(cursor_row() == 5, 'closing and reopening the chat restores the cursor (got ' .. cursor_row() .. ')')

-- 2. `gp` opens the chat with the cursor in the prompt.
local buffer = vim.api.nvim_win_get_buf(sidebar_win)
local function rerender()
  vim.api.nvim_exec_autocmds('User', { pattern = 'ConductorUpdate', modeline = false })
end
local function press_on(key, text)
  local line
  for index, content in ipairs(vim.api.nvim_buf_get_lines(buffer, 0, -1, false)) do
    if content:find(text, 1, true) then
      line = index
      break
    end
  end
  assert(line, 'no sidebar row for ' .. text)
  vim.api.nvim_set_current_win(sidebar_win)
  vim.api.nvim_win_set_cursor(sidebar_win, { line, 0 })
  local mapping = vim.fn.maparg(key, 'n', false, true)
  assert(mapping.callback, key .. ' is not mapped in the sidebar')
  mapping.callback()
end
local function in_input_of(instance)
  return vim.api.nvim_buf_get_name(vim.api.nvim_get_current_buf()):match('conductor://input/' .. instance.id .. '$') ~= nil
end

vim.cmd 'stopinsert'
press_on('gp', 'second')
check(in_input_of(second), 'gp on a managed row focuses its input bar')
vim.cmd 'stopinsert'

-- `gp` shows the end of the log even when the session was left scrolled up,
-- so the user continues against the last message.
chatlog.open(first)
vim.api.nvim_win_set_cursor(log_window(), { 10, 0 })
chatlog.open(second)
press_on('gp', 'first')
check(in_input_of(first), 'gp on a scrolled-up session focuses its input bar')
local log_row = vim.api.nvim_win_get_cursor(log_window())[1]
check(
  log_row == vim.api.nvim_buf_line_count(first.chat_bufnr),
  'gp on a scrolled-up session moves the log to the last line (got ' .. log_row .. ')'
)
vim.cmd 'stopinsert'

-- External row: attached first, then its input bar is focused.
local outside_path = folder .. '/outside.jsonl'
vim.fn.writefile({ vim.json.encode { type = 'session', id = 'outside', cwd = folder, timestamp = '2026-12-01T10:00:00Z' } }, outside_path)
externals = { { pid = 777, name = 'outside', cwd = folder, session_file = outside_path } }
rerender()
local spawned
supervisor.spawn = function(options)
  spawned = options
  local instance = { id = 9, name = options.name, adapter = 'pi', status = 'idle', cwd = options.cwd, session_path = options.session_path, handle = {}, log = {}, partial = '', info = {} }
  supervisor.instances[9] = instance
  return instance
end
press_on('gp', 'outside')
check(spawned ~= nil and spawned.session_path == outside_path, 'gp on an external row attaches it')
check(in_input_of(supervisor.instances[9]), 'gp on an external row focuses the attached input bar')
vim.cmd 'stopinsert'

-- Enter still only opens the chat (focus on the log, not the prompt).
press_on('<CR>', 'second')
check(vim.api.nvim_get_current_win() == log_window() and vim.api.nvim_win_get_buf(log_window()) == second.chat_bufnr, 'Enter opens the chat with focus on the log')

if failures > 0 then
  print(('%d failure(s)'):format(failures))
  os.exit(1)
end
print 'all passed'
os.exit(0)
