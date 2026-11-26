-- Headless checks for attention alerts and the unread marker. Run from the
-- repository root:
--   nvim -u NONE -l tests/notify_spec.lua
-- Stubs vim.notify, the chat and the broadcast. Exits non-zero on failure.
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

local config = require 'conductor.config'
config.setup { sidebar = { persist = false } }

local alerts = {}
vim.notify = function(message, level)
  alerts[#alerts + 1] = { message = message, level = level }
end
local function reset_alerts()
  alerts = {}
end

local broadcasts = 0
local supervisor = require 'conductor.supervisor'
supervisor.broadcast = function()
  broadcasts = broadcasts + 1
end

-- The chat shows `shown` when set; its buffer is on screen in this tab.
local shown
local chatlog = require 'conductor.chatlog'
chatlog.current_instance = function()
  return shown
end

local notify = require 'conductor.notify'
notify._reset(true)

local function make_instance(id, name)
  return { id = id, name = name, status = 'streaming', session_path = name .. '.jsonl', log = {}, partial = '' }
end

-- 1. Hidden session: each kind alerts and marks unread.
for _, kind in ipairs { 'done', 'blocked', 'error' } do
  reset_alerts()
  local instance = make_instance(1, 'hidden-' .. kind)
  local changed = notify.on_transition(instance, kind)
  check(#alerts == 1, kind .. ': one alert (got ' .. #alerts .. ')')
  check(instance.unread == true, kind .. ': marked unread')
  check(changed, kind .. ': reports the unread change')
end

-- 2. exited is off by default and never marks unread.
reset_alerts()
local exited = make_instance(2, 'exited')
notify.on_transition(exited, 'exited')
check(#alerts == 0, 'exited: no alert by default')
check(exited.unread == nil, 'exited: not marked unread')

-- 3. Visible session: no alert, no unread.
reset_alerts()
local visible = make_instance(3, 'visible')
visible.chat_bufnr = vim.api.nvim_get_current_buf()
shown = visible
notify.on_transition(visible, 'done')
check(#alerts == 0, 'visible: no alert')
check(visible.unread == nil, 'visible: not marked unread')

-- 4. Visible but Neovim unfocused: alerts.
notify._reset(false)
notify.on_transition(visible, 'done')
check(#alerts == 1, 'unfocused: alerts even though the chat is shown')
check(visible.unread == true, 'unfocused: marked unread')
notify._reset(true)
shown = nil

-- 5. mark_read clears and broadcasts only when set.
broadcasts = 0
notify.mark_read(visible)
check(visible.unread == nil, 'mark_read clears unread')
check(broadcasts == 1, 'mark_read broadcasts once (got ' .. broadcasts .. ')')
notify.mark_read(visible)
check(broadcasts == 1, 'mark_read on a read session does not broadcast')

-- 6. Disabled kind / disabled alerts: unread still set, no alert.
config.setup { sidebar = { persist = false }, notifications = { on = { done = false } } }
reset_alerts()
local quiet = make_instance(4, 'quiet')
notify.on_transition(quiet, 'done')
check(#alerts == 0, 'disabled kind: no alert')
check(quiet.unread == true, 'disabled kind: still marked unread')
config.setup { sidebar = { persist = false }, notifications = { enabled = false } }
reset_alerts()
notify.on_transition(make_instance(5, 'off'), 'error')
check(#alerts == 0, 'notifications disabled: no alert')

-- 7. System hook receives the alert; a failing hook is contained.
local hooked
config.setup { sidebar = { persist = false }, notifications = { system = function(o) hooked = o end } }
notify.on_transition(make_instance(6, 'hooked'), 'blocked')
check(hooked and hooked.kind == 'blocked' and hooked.message:find('needs your answer', 1, true) ~= nil, 'system hook gets kind and message')
config.setup { sidebar = { persist = false }, notifications = { system = function() error 'boom' end } }
local ok = pcall(notify.on_transition, make_instance(7, 'broken'), 'done')
check(ok, 'failing system hook does not raise')
config.setup { sidebar = { persist = false } }

-- 8. is_blocked tells a dialog apart from a finished turn.
local finished = make_instance(8, 'finished')
finished.status = 'needs_input'
check(not notify.is_blocked(finished), 'finished turn is not blocked')
finished.pending_ui = { id = 'x' }
check(notify.is_blocked(finished), 'pending dialog is blocked')
check(require('conductor.statusline').status_label(finished) == 'needs answer', 'statusline says "needs answer"')
finished.pending_ui = nil
finished.unread = true
check(require('conductor.statusline').status_label(finished) == 'done · unread', 'statusline says "done · unread"')

-- 9. External sessions: alert once on streaming → needs_input.
notify._reset(true)
supervisor.instances = {}
reset_alerts()
local function external(status, mode)
  return { pid = 42, status = status, name = 'term', session_file = 'term.jsonl', mode = mode or 'tui' }
end
notify.observe_externals { external 'needs_input' }
check(#alerts == 0, 'external: first sighting never alerts')
notify.observe_externals { external 'streaming' }
notify.observe_externals { external 'needs_input' }
check(#alerts == 1, 'external: streaming → needs_input alerts')
check(notify.external_unread(42), 'external: marked unread')
notify.observe_externals { external 'needs_input' }
check(#alerts == 1, 'external: no repeat alert on later polls')
notify.observe_externals { external 'streaming' }
check(not notify.external_unread(42), 'external: unread cleared when it runs again')
notify.observe_externals {}
check(not notify.external_unread(42), 'external: forgotten when it goes away')

-- 10. Conductor's own RPC child is skipped (the supervisor reports it).
reset_alerts()
notify.observe_externals { external('streaming', 'rpc') }
notify.observe_externals { external('needs_input', 'rpc') }
check(#alerts == 0, 'external rpc child: no duplicate alert')

-- 11. Sidebar: unread row gets the done light, bold name, and `u` reaches it.
vim.o.columns = 120
package.loaded['conductor.sidebar'] = nil
local read_one = { id = 20, name = 'read', status = 'idle', session_path = 'read.jsonl', handle = {}, log = {}, partial = '', cwd = vim.fn.tempname() }
local unread_one = { id = 21, name = 'unread', status = 'needs_input', unread = true, session_path = 'unread.jsonl', handle = {}, log = {}, partial = '', cwd = vim.fn.tempname() }
supervisor.instances = { [20] = read_one, [21] = unread_one }
supervisor.list = function()
  return { read_one, unread_one }
end
require('conductor.external').list_cached = function()
  return {}
end
require('conductor.external').refresh_async = function() end
local sidebar = require 'conductor.sidebar'
local opened, open_error = pcall(sidebar.open)
check(opened, 'sidebar opens' .. (opened and '' or (': ' .. tostring(open_error))))
local buffer = vim.fn.bufnr 'conductor://sessions'
local lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
local unread_line
for index, line in ipairs(lines) do
  if line:match ' unread$' then
    unread_line = index
  end
end
check(unread_line ~= nil, 'unread row rendered')
local groups = {}
for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buffer, -1, { unread_line - 1, 0 }, { unread_line - 1, -1 }, { details = true })) do
  if mark[4].hl_group then
    groups[mark[4].hl_group] = true
  end
end
check(groups.ConductorLedDone, 'unread row uses the done light')
check(groups.ConductorSidebarUnread, 'unread row name is bold')
local sidebar_win = vim.fn.bufwinid(buffer)
vim.api.nvim_set_current_win(sidebar_win)
vim.api.nvim_win_set_cursor(sidebar_win, { 1, 0 })
vim.api.nvim_feedkeys('u', 'x', false)
check(vim.api.nvim_win_get_cursor(sidebar_win)[1] == unread_line, '`u` jumps to the unread row')

if failures > 0 then
  print(('%d check(s) failed'):format(failures))
  os.exit(1)
end
print 'all checks passed'
os.exit(0)
