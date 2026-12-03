-- Headless checks for a failed turn (provider error or refusal) in a live
-- session. Run from the repository root:
--   nvim -u NONE -l tests/turn_error_spec.lua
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

require('conductor.config').setup { sidebar = { persist = false } }

-- 1. The pi translator turns an errored assistant message into `turn_error`.
local translate = require('conductor.adapters.pi_rpc').translate
local function translated(decoded)
  local events = {}
  translate(decoded, function(event)
    events[#events + 1] = event
  end, {})
  return events
end

local events = translated { type = 'message_end', message = { role = 'assistant', stopReason = 'error', errorMessage = 'The model refused' } }
check(#events == 1 and events[1].type == 'turn_error' and events[1].message == 'The model refused', 'translate: errored message_end gives turn_error')

events = translated { type = 'message_end', message = { role = 'assistant', stopReason = 'stop' } }
check(#events == 0, 'translate: a normal message_end gives nothing')

events = translated { type = 'message_end', message = { role = 'user', content = 'hi' } }
check(#events == 0, 'translate: a user message_end gives nothing')

events = translated { type = 'message_end', message = { role = 'assistant', stopReason = 'error' } }
check(#events == 1 and events[1].message == 'unknown error', 'translate: missing errorMessage falls back')

events = translated { type = 'agent_end', willRetry = true }
check(#events == 1 and events[1].will_retry == true, 'translate: agent_end carries will_retry')

events = translated { type = 'agent_end' }
check(#events == 1 and events[1].will_retry == false, 'translate: agent_end without willRetry')

-- 2. Supervisor flow, driven through a fake adapter.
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
require('conductor.adapters.interface').adapters.fake = {
  spawn = function(opts)
    emit = opts.on_event
    return { prompt = function() end, abort = function() end, kill = function() end }
  end,
}

local supervisor = require 'conductor.supervisor'
local instance = supervisor.spawn { adapter = 'fake', cwd = vim.fn.getcwd(), name = 'refused' }
check(instance ~= nil, 'spawned with the fake adapter')

local function last_entry()
  return instance.log[#instance.log]
end

-- A refused turn: partial text is kept, then the error note; status error.
emit { type = 'agent_start' }
emit { type = 'text_delta', text = 'partial answer' }
emit { type = 'turn_error', message = 'The model refused' }
check(instance.status == 'streaming', 'refused: still running until agent_end')
emit { type = 'agent_end', will_retry = false }
check(instance.status == 'error', 'refused: status is error')
check(last_entry().role == 'system' and last_entry().text == '[error] The model refused', 'refused: chat ends with the error note')
local before = instance.log[#instance.log - 1]
check(before and before.role == 'assistant' and before.text == 'partial answer', 'refused: partial text kept before the note')
check(instance.turn_error == nil, 'refused: stored error cleared')

-- An error that pi retries successfully looks like a normal finish.
emit { type = 'agent_start' }
emit { type = 'turn_error', message = '529 overloaded' }
emit { type = 'agent_end', will_retry = true }
check(instance.status == 'streaming', 'retried: still running after agent_end with will_retry')
emit { type = 'agent_start' }
emit { type = 'text_delta', text = 'done now' }
emit { type = 'agent_end', will_retry = false }
check(instance.status == 'needs_input', 'retried: normal finish')
local has_retry_note = false
for _, entry in ipairs(instance.log) do
  if entry.text == '[error] 529 overloaded' then
    has_retry_note = true
  end
end
check(not has_retry_note, 'retried: no error note in the chat')

-- A normal turn is unchanged.
emit { type = 'agent_start' }
emit { type = 'text_delta', text = 'all good' }
emit { type = 'agent_end' }
check(instance.status == 'needs_input', 'normal: waiting after agent_end')
check(last_entry().role == 'assistant' and last_entry().text == 'all good', 'normal: chat ends with the answer')

if failures > 0 then
  print(('%d failure(s)'):format(failures))
  os.exit(1)
end
print 'all passed'
