-- Headless checks for `gy`: copy the session folder from the chat log, the
-- input bar and the sidebar. Run from the repository root:
--   nvim -u NONE -l tests/copy_cwd_spec.lua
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

-- In-memory clipboard: headless Neovim has no clipboard provider.
local clipboard = { lines = { '' }, regtype = 'v' }
vim.g.clipboard = {
  name = 'test',
  copy = {
    ['+'] = function(lines, regtype)
      clipboard = { lines = lines, regtype = regtype }
    end,
    ['*'] = function(lines, regtype)
      clipboard = { lines = lines, regtype = regtype }
    end,
  },
  paste = {
    ['+'] = function()
      return { clipboard.lines, clipboard.regtype }
    end,
    ['*'] = function()
      return { clipboard.lines, clipboard.regtype }
    end,
  },
}

local notes = {}
vim.notify = function(message, level)
  notes[#notes + 1] = { message = message, level = level }
end

local function reset()
  vim.fn.setreg('+', 'before')
  vim.fn.setreg('"', 'before')
  notes = {}
end

local function copied(path)
  return vim.fn.getreg '+' == path and vim.fn.getreg '"' == path
end

local supervisor = require 'conductor.supervisor'
local folder = 'D:/Projects/demo'
local with_folder = { id = 1, name = 'with-folder', adapter = 'pi', status = 'idle', cwd = folder, handle = {}, log = {}, partial = '', info = {} }
local without_folder = { id = 2, name = 'no-folder', adapter = 'pi', status = 'idle', handle = {}, log = {}, partial = '', info = {} }
supervisor.instances[1] = with_folder
supervisor.instances[2] = without_folder
supervisor.list = function()
  return { with_folder, without_folder }
end
local external = require 'conductor.external'
external.list_cached = function()
  return {}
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

require('conductor').setup { sidebar = { persist = false } }
local chatlog = require 'conductor.chatlog'

---Call the buffer-local normal-mode `gy` mapping of `bufnr`.
---@return boolean mapped
local function press_gy(bufnr)
  vim.api.nvim_set_current_buf(bufnr)
  local mapping = vim.fn.maparg('gy', 'n', false, true)
  if not mapping.callback or mapping.buffer ~= 1 then
    return false
  end
  mapping.callback()
  return true
end

-- 1. Chat log and input bar copy the session folder.
chatlog.open(with_folder)
local log_buf = with_folder.chat_bufnr

reset()
check(press_gy(log_buf), 'chat log: gy is mapped')
check(copied(folder), 'chat log: folder copied to + and "')
check(#notes == 1 and notes[1].message:find(folder, 1, true) and notes[1].level == vim.log.levels.INFO, 'chat log: reports what was copied')

local input_buffers = vim.tbl_filter(function(bufnr)
  return vim.b[bufnr].conductor_instance_id == with_folder.id
end, vim.api.nvim_list_bufs())
local input_buf = input_buffers[1]
check(input_buf ~= nil, 'input bar buffer exists')
reset()
check(input_buf and press_gy(input_buf), 'input bar: gy is mapped in normal mode')
check(copied(folder), 'input bar: folder copied to + and "')
check(input_buf and vim.api.nvim_buf_call(input_buf, function()
  return vim.fn.maparg('gy', 'i') == ''
end), 'input bar: gy is not mapped in insert mode')

-- 2. No folder: warns, registers untouched.
chatlog.open(without_folder)
reset()
check(press_gy(without_folder.chat_bufnr), 'no folder: gy is mapped')
check(vim.fn.getreg '+' == 'before' and vim.fn.getreg '"' == 'before', 'no folder: registers untouched')
check(#notes == 1 and notes[1].level == vim.log.levels.WARN, 'no folder: warns')

-- 3. Sidebar copies the folder of the row under the cursor.
local sidebar = require 'conductor.sidebar'
sidebar.open()
local sidebar_win = vim.api.nvim_get_current_win()
local sidebar_buf = vim.api.nvim_win_get_buf(sidebar_win)
local row
for index, line in ipairs(vim.api.nvim_buf_get_lines(sidebar_buf, 0, -1, false)) do
  if line:find('with-folder', 1, true) then
    row = index
  end
end
check(row ~= nil, 'sidebar: row for the session')
if row then
  vim.api.nvim_win_set_cursor(sidebar_win, { row, 0 })
  reset()
  check(press_gy(sidebar_buf), 'sidebar: gy is mapped')
  check(copied(folder), 'sidebar: folder of the row under the cursor copied')
end

-- 4. `copy_cwd = false` leaves gy unmapped in new buffers.
require('conductor.config').setup { sidebar = { persist = false }, keymaps = { chat = { copy_cwd = false }, input = { copy_cwd = false } } }
local unmapped = { id = 3, name = 'unmapped', adapter = 'pi', status = 'idle', cwd = folder, handle = {}, log = {}, partial = '', info = {} }
supervisor.instances[3] = unmapped
chatlog.open(unmapped)
check(not press_gy(unmapped.chat_bufnr), 'disabled: gy unmapped in the chat log')
local unmapped_inputs = vim.tbl_filter(function(bufnr)
  return vim.b[bufnr].conductor_instance_id == unmapped.id
end, vim.api.nvim_list_bufs())
check(unmapped_inputs[1] ~= nil and not press_gy(unmapped_inputs[1]), 'disabled: gy unmapped in the input bar')

if failures > 0 then
  print(failures .. ' failure(s)')
  os.exit(1)
end
print 'all passed'
