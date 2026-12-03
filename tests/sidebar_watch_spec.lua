-- Headless checks for opening External rows driven by an RPC pi process (a
-- subagent, or another Neovim's instance) from the live sessions sidebar: they
-- open read-only, never start a second pi on the same file, and a row without
-- a session file explains itself instead of doing nothing. Run from the
-- repository root:
--   nvim -u NONE -l tests/sidebar_watch_spec.lua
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

local notifications = {}
vim.notify = function(message, level)
  notifications[#notifications + 1] = { message = message, level = level }
end

-- A subagent transcript: one prompt and one reply.
local folder = vim.fs.normalize(vim.fn.tempname())
vim.fn.mkdir(folder, 'p')
local subagent_path = folder .. '/subagent.jsonl'
vim.fn.writefile({
  vim.json.encode { type = 'session', id = 'sub', cwd = folder, timestamp = '2026-12-03T10:00:00Z' },
  vim.json.encode {
    type = 'message',
    id = 'm1',
    timestamp = '2026-12-03T10:00:01Z',
    message = { role = 'user', content = { { type = 'text', text = 'review the parser' } } },
  },
  vim.json.encode {
    type = 'message',
    id = 'm2',
    parentId = 'm1',
    timestamp = '2026-12-03T10:00:02Z',
    message = { role = 'assistant', content = { { type = 'text', text = 'the parser looks fine' } } },
  },
}, subagent_path)

local externals = {}
local external = require 'conductor.external'
external.list_cached = function()
  return externals
end
external.refresh_async = function() end
-- No terminal pi owns any of these files (RPC processes are never "live owners").
external.find_live = function()
  return nil
end
require('conductor.review').cached_count = function()
  return nil
end
require('conductor.persist').claimed_by = function()
  return nil
end

-- Headless Neovim crashes in `redrawstatus!` when a ConductorUpdate fires from
-- a scheduled callback while the sidebar and chat are open (also on main); the
-- statusline is not under test here.
require('conductor.statusline').refresh = function() end

require('conductor').setup { sidebar = { persist = false } }

-- Count real process starts; none may happen for a watched session.
local spawned = 0
local pi = require('conductor.adapters.interface').get 'pi'
-- The threadpool worker cannot resolve modules from a relative package.path in
-- a headless run; parse on the main thread instead (same result, still async).
pi.parse_log_async = function(path, callback)
  vim.schedule(function()
    local ok, meta, entries = pcall(pi.parse_log, path)
    callback(ok, ok and { meta = meta, entries = entries } or meta)
  end)
end
pi.spawn = function()
  spawned = spawned + 1
  return { prompt = function() end, abort = function() end, kill = function() end }
end

local supervisor = require 'conductor.supervisor'
local attach_requests = {}
supervisor.spawn = function(opts)
  attach_requests[#attach_requests + 1] = opts
  return nil, 'attach stubbed in test'
end

local sidebar = require 'conductor.sidebar'
sidebar.open()
local sidebar_win = vim.api.nvim_get_current_win()
local buffer = vim.api.nvim_win_get_buf(sidebar_win)

local function rerender()
  vim.api.nvim_exec_autocmds('User', { pattern = 'ConductorUpdate', modeline = false })
end

---Press Enter on the sidebar row showing `text`.
local function press_enter_on(text)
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
  local mapping = vim.fn.maparg('<CR>', 'n', false, true)
  assert(mapping.callback, '<CR> is not mapped in the sidebar')
  mapping.callback()
end

local function instance_count()
  return vim.tbl_count(supervisor.instances)
end

-- RPC row with a transcript: opens read-only, no process, history loaded.
externals = {
  { pid = 555, name = 'implementer', status = 'streaming', mode = 'rpc', cwd = folder, session_file = subagent_path },
  { pid = 556, name = 'sessionless', status = 'streaming', mode = 'rpc', cwd = folder },
  { pid = 557, name = 'tui-session', status = 'idle', mode = 'tui', cwd = folder, session_file = folder .. '/terminal.jsonl' },
}
rerender()
press_enter_on 'implementer'
local watched = supervisor.find_by_session(subagent_path)
check(watched ~= nil, 'rpc row: an instance is opened for its session file')
check(
  watched and watched.watch_only == true and watched.readonly == true and watched.handle == nil,
  'rpc row: the instance is watch-only and read-only, with no process'
)
check(spawned == 0 and #attach_requests == 0, 'rpc row: no pi process is started or attached')
local loaded = vim.wait(5000, function()
  return watched ~= nil and #watched.log >= 2
end, 20)
check(loaded, 'rpc row: the transcript is loaded into the chat')
check(watched and watched.log[2] and watched.log[2].text == 'the parser looks fine', 'rpc row: the reply text is shown')
local chat_lines = watched and watched.chat_bufnr and vim.api.nvim_buf_get_lines(watched.chat_bufnr, 0, -1, false) or {}
check(table.concat(chat_lines, '\n'):find('driven by another pi process', 1, true) ~= nil, 'rpc row: the chat says why it is read-only')

-- Pressing Enter again reuses the same view.
local count_before = instance_count()
press_enter_on 'implementer'
check(instance_count() == count_before and supervisor.find_by_session(subagent_path) == watched, 'rpc row again: the same instance is reused')
check(spawned == 0, 'rpc row again: still no process')

-- Typing in the view while the subagent runs is refused, not resumed.
notifications = {}
local consumed = watched and supervisor.submit(watched, 'hello')
check(consumed == false, 'typing while the subagent runs: input refused')
check(spawned == 0 and watched and watched.readonly == true, 'typing while the subagent runs: no second pi, still read-only')
check(#notifications == 1 and notifications[1].message:find('parent agent', 1, true) ~= nil, 'typing while the subagent runs: points to the parent agent')

-- After the subagent exits its view stays read-only: resuming would start a
-- full pi without the subagent's tools, model and system prompt.
externals = {}
rerender()
notifications = {}
consumed = watched and supervisor.submit(watched, 'hello again')
check(consumed == false and spawned == 0 and watched and watched.readonly == true, 'after the subagent exits: typing is still refused, no pi started')

-- `gr` (resume in a terminal) on the watched row does nothing either.
local resumed = {}
require('conductor').resume = function(session)
  resumed[#resumed + 1] = session
end
notifications = {}
local watched_line
for index, content in ipairs(vim.api.nvim_buf_get_lines(buffer, 0, -1, false)) do
  if watched and content:find(watched.name, 1, true) then
    watched_line = index
  end
end
check(watched_line ~= nil, 'after the subagent exits: the view is listed as a managed row')
if watched_line then
  vim.api.nvim_set_current_win(sidebar_win)
  vim.api.nvim_win_set_cursor(sidebar_win, { watched_line, 0 })
  vim.fn.maparg('gr', 'n', false, true).callback()
end
check(
  #resumed == 0 and #notifications == 1 and notifications[1].message:find('read-only view', 1, true) ~= nil,
  'gr on the watched row: not resumed, explained'
)

-- Row without a session file: a warning instead of silence.
externals = {
  { pid = 556, name = 'sessionless', status = 'streaming', mode = 'rpc', cwd = folder },
  { pid = 557, name = 'tui-session', status = 'idle', mode = 'tui', cwd = folder, session_file = folder .. '/terminal.jsonl' },
}
rerender()
notifications = {}
count_before = instance_count()
press_enter_on 'sessionless'
check(instance_count() == count_before and spawned == 0, 'no session file: nothing is opened')
check(#notifications == 1 and notifications[1].message:find('no session log', 1, true) ~= nil, 'no session file: a warning explains why')

-- Terminal row: still attaches live as before.
press_enter_on 'tui-session'
check(#attach_requests == 1 and attach_requests[1].session_path == folder .. '/terminal.jsonl', 'terminal row: attaches as before')

-- Watch-only views are not saved as this Neovim's sessions (a temporary state
-- file, never the real one).
local persist = require 'conductor.persist'
local state_file = folder .. '/live_sessions.json'
persist.file_path = function()
  return state_file
end
require('conductor.config').options.sidebar.persist = true
local normal = { id = 900, name = 'normal', adapter = 'pi', cwd = folder, session_path = folder .. '/normal.jsonl', log = {}, partial = '', info = {} }
vim.fn.writefile({ vim.json.encode { type = 'session', id = 'normal', cwd = folder } }, normal.session_path)
persist.save { watched, normal }
local saved = table.concat(vim.fn.readfile(state_file), '\n')
check(saved:find('normal.jsonl', 1, true) ~= nil, 'persist: a normal instance is saved')
check(saved:find('subagent.jsonl', 1, true) == nil, 'persist: the watch-only view is not saved')
require('conductor.config').options.sidebar.persist = false

if failures > 0 then
  print(('%d failure(s)'):format(failures))
  os.exit(1)
end
print 'all passed'
os.exit(0)
