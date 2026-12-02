-- Headless checks for the live sessions sidebar's resume-in-terminal key (`r`)
-- and the one-row-per-session dedupe around it. Run from the repository root:
--   nvim -u NONE -l tests/sidebar_resume_spec.lua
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

local folder = vim.fs.normalize(vim.fn.tempname())
vim.fn.mkdir(folder, 'p')
local function session_file(name)
  local path = folder .. '/' .. name .. '.jsonl'
  vim.fn.writefile({ vim.json.encode { type = 'session', id = name, cwd = folder, timestamp = '2026-12-01T10:00:00Z' } }, path)
  return path
end

-- Fake process handles record whether they were killed.
local function fake_handle(fields)
  local handle = { killed = false }
  handle.kill = function()
    handle.killed = true
  end
  handle.abort = function() end
  -- Fill in place: the kill closure must mark this very table.
  for key, value in pairs(fields or {}) do
    handle[key] = value
  end
  return handle
end

local supervisor = require 'conductor.supervisor'
local headless_path = session_file 'headless'
local bridged_path = session_file 'bridged'
local headless = { id = 1, name = 'headless', adapter = 'pi', status = 'idle', cwd = folder, session_path = headless_path, handle = fake_handle(), log = {}, partial = '', info = {} }
local bridged = { id = 2, name = 'bridged', adapter = 'pi', status = 'idle', cwd = folder, session_path = bridged_path, handle = fake_handle { bridge = 'pipe' }, log = {}, partial = '', info = {} }
local unsaved = { id = 3, name = 'unsaved', adapter = 'pi', status = 'idle', cwd = folder, handle = fake_handle(), log = {}, partial = '', info = {} }
local busy = { id = 4, name = 'busy', adapter = 'pi', status = 'streaming', cwd = folder, session_path = session_file 'busy', handle = fake_handle(), log = {}, partial = 'half a reply', info = {} }
for _, instance in ipairs { headless, bridged, unsaved, busy } do
  supervisor.instances[instance.id] = instance
end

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

require('conductor').setup { sidebar = { persist = false } }
local resumed = {}
require('conductor').resume = function(session)
  resumed[#resumed + 1] = session
end

local select_answer
vim.ui.select = function(_, _, on_choice)
  on_choice(select_answer)
end

local sidebar = require 'conductor.sidebar'
sidebar.open()
local sidebar_win = vim.api.nvim_get_current_win()
local buffer = vim.api.nvim_win_get_buf(sidebar_win)

local function rerender()
  vim.api.nvim_exec_autocmds('User', { pattern = 'ConductorUpdate', modeline = false })
end

---Lines of the sidebar that contain `text`.
local function lines_with(text)
  local found = {}
  for index, line in ipairs(vim.api.nvim_buf_get_lines(buffer, 0, -1, false)) do
    if line:find(text, 1, true) then
      found[#found + 1] = index
    end
  end
  return found
end

---Press the sidebar's resume key on the row showing `text`.
local function press_resume_on(text)
  local line = lines_with(text)[1]
  assert(line, 'no sidebar row for ' .. text)
  vim.api.nvim_set_current_win(sidebar_win)
  vim.api.nvim_win_set_cursor(sidebar_win, { line, 0 })
  local mapping = vim.fn.maparg('gr', 'n', false, true)
  assert(mapping.callback, 'gr is not mapped in the sidebar')
  mapping.callback()
end

-- Headless instance: stopped (kept as a row) and resumed in a terminal.
local headless_handle = headless.handle
press_resume_on 'headless'
check(headless_handle.killed, 'headless: the agent process is killed')
check(headless.handle == nil and headless.status == 'idle', 'headless: kept as a stopped instance (idle, no handle)')
check(supervisor.instances[1] == headless, 'headless: the instance is not removed')
check(#resumed == 1 and resumed[1].path == headless_path and resumed[1].cwd == folder and resumed[1].adapter == 'pi', 'headless: resumed in a terminal on its session file')

-- One row per session in every state of the hand-over.
rerender()
check(#lines_with 'headless' == 1, 'one row while the terminal pi has not reported yet (the stopped row)')
externals = { { pid = 4242, name = 'headless-terminal', cwd = folder, session_file = headless_path } }
rerender()
check(#lines_with 'headless' == 1 and #lines_with 'headless-terminal' == 1, 'one row while the terminal pi runs (the External row replaces the stopped one)')
externals = {}
rerender()
check(#lines_with 'headless' == 1 and #lines_with 'headless-terminal' == 0, 'one row again after the terminal pi closes (the stopped row)')

-- Instances already owned by a terminal pi, or without a file: nothing happens.
resumed = {}
press_resume_on 'bridged'
check(#resumed == 0 and not bridged.handle.killed, 'bridged: not resumed and the bridge stays attached')
press_resume_on 'unsaved'
check(#resumed == 0 and not unsaved.handle.killed, 'no session file: not resumed and the agent keeps running')

-- External row: nothing happens.
externals = { { pid = 777, name = 'outside', cwd = folder, session_file = session_file 'outside' } }
rerender()
press_resume_on 'outside'
check(#resumed == 0, 'External row: not resumed again')
externals = {}
rerender()

-- Live terminal pi found on disk for a headless-looking instance: left alone.
external.find_live = function(path)
  return path == busy.session_path and { pid = 99 } or nil
end
press_resume_on 'busy'
check(#resumed == 0 and not busy.handle.killed, 'terminal pi already owns the file: not resumed')
external.find_live = function()
  return nil
end

-- Another Neovim owns the session: refused before anything is stopped.
require('conductor.persist').claimed_by = function()
  return { pid = 1234 }
end
press_resume_on 'busy'
check(#resumed == 0 and not busy.handle.killed, 'claimed by another Neovim: refused before stopping')
require('conductor.persist').claimed_by = function()
  return nil
end

-- A working agent asks first.
select_answer = 'No'
press_resume_on 'busy'
check(#resumed == 0 and not busy.handle.killed, 'working agent, answered No: nothing happens')
local busy_handle = busy.handle
select_answer = 'Yes'
press_resume_on 'busy'
check(busy_handle.killed and busy.handle == nil and #resumed == 1, 'working agent, answered Yes: stopped and resumed')
check(busy.partial == '', 'stopping clears the half-streamed reply')

if failures > 0 then
  print(('%d failure(s)'):format(failures))
  os.exit(1)
end
print 'all passed'
os.exit(0)
