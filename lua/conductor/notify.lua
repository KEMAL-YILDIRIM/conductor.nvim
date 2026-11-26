---Attention alerts and the "unread" marker.
---
---The supervisor reports four kinds of transition for managed instances:
---  done     a turn finished and no dialog is pending
---  blocked  the agent waits for an answer (dialog / terminal prompt)
---  error    the turn ended with an error
---  exited   the process stopped on its own (not removed by the user)
---
---Each one marks the instance unread (except `exited`) and raises a
---`vim.notify` alert, unless the session's chat is on screen in the current
---tab while Neovim has focus. Showing the chat (or focusing Neovim / its tab
---while the chat is visible) marks it read again.
---
---External (terminal) sessions are observed through the presence-file poll:
---`streaming` → `needs_input` counts as `done` (the presence file cannot
---tell a finished turn from a dialog).
local M = {}

local messages = {
  done = 'finished',
  blocked = 'needs your answer',
  error = 'stopped with an error',
  exited = 'process exited',
  external = 'is waiting for you',
}

local levels = {
  done = vim.log.levels.INFO,
  blocked = vim.log.levels.WARN,
  error = vim.log.levels.ERROR,
  exited = vim.log.levels.WARN,
  external = vim.log.levels.INFO,
}

local state = {
  ---Whether Neovim has focus (FocusGained / FocusLost).
  focused = true,
  ---Last seen presence status by pid.
  external_status = {}, ---@type table<integer, string>
  ---Unread external sessions by pid.
  external_unread = {}, ---@type table<integer, boolean>
}

---@return table
local function options()
  return require('conductor.config').options.notifications or {}
end

---Whether the chat for `instance` is on screen in the current tab and
---Neovim has focus.
---@param instance ConductorInstance
---@return boolean
function M.is_visible(instance)
  if not state.focused then
    return false
  end
  local current = require('conductor.chatlog').current_instance()
  if not current or current.id ~= instance.id then
    return false
  end
  local bufnr = instance.chat_bufnr
  return bufnr ~= nil and vim.api.nvim_buf_is_valid(bufnr) and vim.fn.bufwinid(bufnr) ~= -1
end

---Whether the visible chat shows the session file `session_path`.
---@param session_path string|nil
---@return boolean
local function session_visible(session_path)
  local supervisor = require 'conductor.supervisor'
  local key = supervisor.session_key(session_path)
  local current = require('conductor.chatlog').current_instance()
  if not (key and current) then
    return false
  end
  return supervisor.session_key(current.session_path) == key and M.is_visible(current)
end

---Raise the alert for `kind` if enabled.
---@param kind string done|blocked|error|exited|external
---@param name string session name
---@param instance ConductorInstance|nil
---@param external ConductorExternalSession|nil
local function emit(kind, name, instance, external)
  local opts = options()
  if opts.enabled == false then
    return
  end
  local toggle = kind == 'external' and 'done' or kind
  if not (opts.on and opts.on[toggle]) then
    return
  end
  local message = ('[%s] %s'):format(name, messages[kind])
  vim.notify(message, levels[kind], { title = 'conductor' })
  if type(opts.system) == 'function' then
    local ok, hook_error = pcall(opts.system, {
      title = 'conductor',
      message = message,
      kind = toggle,
      instance = instance,
      external = external,
    })
    if not ok then
      vim.notify_once('conductor: notifications.system failed: ' .. tostring(hook_error), vim.log.levels.WARN)
    end
  end
end

---Record a transition of a managed instance: mark it unread and alert.
---Does not broadcast; returns whether `instance.unread` changed so the
---caller can.
---@param instance ConductorInstance
---@param kind 'done'|'blocked'|'error'|'exited'
---@return boolean unread_changed
function M.on_transition(instance, kind)
  local visible = M.is_visible(instance)
  local before = instance.unread == true
  if kind ~= 'exited' and not visible then
    instance.unread = true
  end
  if not (visible and options().suppress_when_visible ~= false) then
    emit(kind, instance.name, instance, nil)
  end
  return before ~= (instance.unread == true)
end

---Clear the unread flag without broadcasting (the caller broadcasts).
---@param instance ConductorInstance
function M.clear(instance)
  instance.unread = nil
end

---Mark `instance` read (its chat is being shown). Broadcasts when the flag
---was set, so the sidebar repaints.
---@param instance ConductorInstance
function M.mark_read(instance)
  local changed = instance.unread == true
  instance.unread = nil
  -- A managed instance may sit in front of an External row for the same file.
  local supervisor = require 'conductor.supervisor'
  local key = supervisor.session_key(instance.session_path)
  if key then
    for _, external in ipairs(require('conductor.external').list_cached()) do
      if state.external_unread[external.pid] and supervisor.session_key(external.session_file) == key then
        state.external_unread[external.pid] = nil
        changed = true
      end
    end
  end
  if changed then
    supervisor.broadcast()
  end
end

---Whether the instance is waiting on a dialog answer (not just a finished turn).
---@param instance ConductorInstance
---@return boolean
function M.is_blocked(instance)
  return instance.status == 'needs_input' and (instance.pending_ui ~= nil or instance.prompt_note ~= nil)
end

---@param pid integer
---@return boolean
function M.external_unread(pid)
  return state.external_unread[pid] == true
end

---@param pid integer
function M.clear_external(pid)
  state.external_unread[pid] = nil
end

---Compare freshly polled presence entries against the last seen statuses.
---Sessions run by this Neovim (managed instances, conductor's RPC children)
---are skipped: the supervisor already reports them.
---@param sessions ConductorExternalSession[]
function M.observe_externals(sessions)
  local supervisor = require 'conductor.supervisor'
  local managed = {}
  for _, instance in pairs(supervisor.instances) do
    local key = supervisor.session_key(instance.session_path)
    if key and instance.handle then
      managed[key] = true
    end
  end
  local seen = {}
  for _, external in ipairs(sessions) do
    seen[external.pid] = true
    local previous = state.external_status[external.pid]
    state.external_status[external.pid] = external.status
    local key = supervisor.session_key(external.session_file)
    local ours = external.mode == 'rpc' or (key ~= nil and managed[key])
    if external.status == 'streaming' then
      state.external_unread[external.pid] = nil
    elseif not ours and previous == 'streaming' and external.status == 'needs_input' then
      local visible = session_visible(external.session_file)
      if not visible then
        state.external_unread[external.pid] = true
      end
      if not (visible and options().suppress_when_visible ~= false) then
        emit('external', external.name, nil, external)
      end
    end
  end
  for pid in pairs(state.external_status) do
    if not seen[pid] then
      state.external_status[pid] = nil
      state.external_unread[pid] = nil
    end
  end
end

---Mark the visible chat read (after focus or tab changes).
local function mark_visible_read()
  local current = require('conductor.chatlog').current_instance()
  if current and M.is_visible(current) then
    M.mark_read(current)
  end
end

---Track focus and tab switches. Safe to call more than once.
function M.setup()
  local group = vim.api.nvim_create_augroup('conductor_notify', { clear = true })
  vim.api.nvim_create_autocmd('FocusLost', {
    group = group,
    callback = function()
      state.focused = false
    end,
  })
  vim.api.nvim_create_autocmd('FocusGained', {
    group = group,
    callback = function()
      state.focused = true
      mark_visible_read()
    end,
  })
  vim.api.nvim_create_autocmd('TabEnter', {
    group = group,
    callback = mark_visible_read,
  })
end

---Test hook: reset module state.
---@param focused boolean|nil
function M._reset(focused)
  state.focused = focused ~= false
  state.external_status = {}
  state.external_unread = {}
end

return M
