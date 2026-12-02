-- Headless checks for cancelling a running turn (`cancelling` → `cancelled`)
-- and the renamed `cancel` keymap options. Run from the repository root:
--   nvim -u NONE -l tests/cancel_indicator_spec.lua
-- Uses a fake adapter, so no agent process is started. Exits non-zero on failure.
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

local messages = {}
vim.notify = function(message, level)
  messages[#messages + 1] = { message = message, level = level }
end
local function reset_messages()
  messages = {}
end
local function messages_matching(pattern)
  local found = {}
  for _, entry in ipairs(messages) do
    if entry.message:find(pattern) then
      found[#found + 1] = entry
    end
  end
  return found
end

-- 1. Renamed keymap options: old names still work, with a warning.
local config = require 'conductor.config'

reset_messages()
config.setup { sidebar = { persist = false } }
check(config.options.keymaps.sidebar.cancel == 'gc', 'default: sidebar cancel is gc')
check(config.options.keymaps.chat.cancel == '<C-c>' and config.options.keymaps.input.cancel == '<C-c>', 'default: chat and input cancel are <C-c>')
check(config.options.keymaps.sidebar.stop == nil, 'default: no sidebar stop option')
check(#messages == 0, 'default: no warning')

reset_messages()
config.setup { keymaps = { sidebar = { stop = 's' }, chat = { abort = '<C-x>' } } }
check(config.options.keymaps.sidebar.cancel == 's', 'alias: sidebar stop is copied to cancel')
check(config.options.keymaps.chat.cancel == '<C-x>', 'alias: chat abort is copied to cancel')
check(config.options.keymaps.sidebar.stop == nil and config.options.keymaps.chat.abort == nil, 'alias: old names are removed')
check(#messages == 1 and messages[1].level == vim.log.levels.WARN, 'alias: one warning')
check(#messages_matching 'keymaps.sidebar.stop is renamed' == 1, 'alias: warning names the sidebar option')

reset_messages()
config.setup { keymaps = { input = { abort = false } } }
check(config.options.keymaps.input.cancel == false, 'alias: abort = false disables cancel')

reset_messages()
config.setup { keymaps = { sidebar = { stop = 's', cancel = 'C' } } }
check(config.options.keymaps.sidebar.cancel == 'C', 'alias: an explicit cancel wins over stop')

config.setup { sidebar = { persist = false } }

-- 2. Cancel flow, driven through a fake adapter.
require('conductor.persist').save = function() end
require('conductor.persist').claimed_by = function()
  return nil
end
require('conductor.external').find_live = function()
  return nil
end
local chatlog = require 'conductor.chatlog'
chatlog.refresh = function() end
chatlog.current_instance = function()
  return nil
end
require('conductor.notify')._reset(true)

local emit
local aborts = 0
require('conductor.adapters.interface').adapters.fake = {
  spawn = function(opts)
    emit = opts.on_event
    return {
      prompt = function() end,
      abort = function()
        aborts = aborts + 1
      end,
      kill = function() end,
    }
  end,
}

local supervisor = require 'conductor.supervisor'
local status_label = require('conductor.statusline').status_label

local instance = supervisor.spawn { adapter = 'fake', cwd = vim.fn.getcwd(), name = 'cancel-me' }
check(instance ~= nil and instance.status == 'idle', 'spawned with the fake adapter')

-- Cancel while running.
emit { type = 'agent_start' }
check(instance.status == 'streaming', 'running after agent_start')
supervisor.abort(instance)
check(aborts == 1, 'cancel sends abort to the agent')
check(instance.status == 'cancelling', 'cancelling right after the cancel key')
check(status_label(instance) == 'cancelling', 'statusline label: cancelling')
check(supervisor.is_working(instance), 'cancelling counts as working')

reset_messages()
emit { type = 'agent_end' }
check(instance.status == 'cancelled', 'cancelled after agent_end')
check(status_label(instance) == 'cancelled', 'statusline label: cancelled')
check(not instance.unread, 'cancelled: not marked unread')
check(#messages == 0, 'cancelled: no alert')
local last = instance.log[#instance.log]
check(last and last.role == 'system' and last.text == '[cancelled]' and last.local_note, 'chat log ends with a [cancelled] note')

-- A new turn clears the cancelled state.
emit { type = 'agent_start' }
check(instance.status == 'streaming', 'a new turn replaces cancelled with running')

-- A normal turn end still alerts.
reset_messages()
emit { type = 'agent_end' }
check(instance.status == 'needs_input', 'normal turn end: waiting')
check(instance.unread == true, 'normal turn end: marked unread')
check(#messages == 1, 'normal turn end: one alert (got ' .. #messages .. ')')

-- Cancel on an idle instance changes nothing.
supervisor.abort(instance)
check(instance.status == 'needs_input', 'cancel while waiting keeps the status')

-- The agent never confirms the cancel: warn after the timeout.
supervisor.cancel_timeout_ms = 50
emit { type = 'agent_start' }
reset_messages()
supervisor.abort(instance)
local warned = vim.wait(1000, function()
  return #messages_matching 'did not cancel' > 0
end, 10)
check(warned, 'unconfirmed cancel: warning after the timeout')
check(instance.status == 'cancelling', 'unconfirmed cancel: still cancelling')

-- A confirmed cancel does not warn.
emit { type = 'agent_end' }
emit { type = 'agent_start' }
reset_messages()
supervisor.abort(instance)
emit { type = 'agent_end' }
vim.wait(200, function()
  return false
end, 10)
check(#messages_matching 'did not cancel' == 0, 'confirmed cancel: no timeout warning')

if failures > 0 then
  print(('%d failure(s)'):format(failures))
  os.exit(1)
end
print 'all passed'
