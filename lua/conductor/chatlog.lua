---Per-instance chat view: markdown-rendered conversation with collapsible
---tool-call entries and a persistent multi-line input bar below the log.
---
---@class ConductorChatEntry
---@field role 'user'|'assistant'|'system'|'tool'
---@field text string message text, or tool name for role='tool'
---@field summary string|nil tool args one-liner (role='tool')
---@field output string|nil tool output (role='tool', set on tool_end)
---@field running boolean|nil tool still executing
---@field is_error boolean|nil tool failed
---@field expanded boolean|nil tool output unfolded in the view
local M = {}

---Per-instance buffer/state, keyed by instance id. The chat log and input
---*windows* are shared across all instances (see `shell` below): only one chat
---window pair is ever visible; opening another instance swaps its buffers in.
---@type table<integer, { input_buf: integer|nil, tool_lines: table<integer, integer>, refresh_timer: uv.uv_timer_t|nil, refresh_pending: boolean|nil, last_render: integer|nil }>
local views = {}

---Shared chat "shell": a single log window + input window reused by every
---instance. `instance` is whichever instance is currently displayed.
---@type { log_win: integer|nil, input_win: integer|nil, instance: ConductorInstance|nil }
local shell = { log_win = nil, input_win = nil, instance = nil }

---Expose the folder the instance's agent works in on its chat buffer as
---`b:conductor_cwd`, for statusline `filename` components (the buffer itself
---is named `conductor://chat/<id>`), and that folder's git branch as
---`b:conductor_git_branch` (looked up in the background, see
---`conductor.review.cached_branch`).
---@param instance ConductorInstance
local function sync_cwd(instance)
  local bufnr = instance.chat_bufnr
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local cwd = type(instance.cwd) == 'string' and instance.cwd ~= '' and instance.cwd or nil
  if vim.b[bufnr].conductor_cwd ~= cwd then
    vim.b[bufnr].conductor_cwd = cwd
  end
  local branch = require('conductor.review').cached_branch(cwd, function()
    sync_cwd(instance)
    require('conductor.statusline').refresh()
  end)
  if vim.b[bufnr].conductor_git_branch ~= branch then
    vim.b[bufnr].conductor_git_branch = branch
  end
end

-- Keep the chat statuslines current when model/context/status or the
-- session folder change.
vim.api.nvim_create_autocmd('User', {
  group = vim.api.nvim_create_augroup('conductor_chat_statusline', { clear = true }),
  pattern = 'ConductorUpdate',
  callback = function()
    for _, instance in pairs(require('conductor.supervisor').instances) do
      sync_cwd(instance)
    end
    if shell.input_win and vim.api.nvim_win_is_valid(shell.input_win) then
      require('conductor.statusline').refresh()
    end
  end,
})

---Copy a session folder to the clipboard (`+`) and the unnamed register, so
---it can be pasted into a terminal or with `p`. Warns when there is none.
---@param cwd string|nil
function M.copy_cwd(cwd)
  if type(cwd) ~= 'string' or cwd == '' then
    vim.notify('conductor: this session has no known folder', vim.log.levels.WARN)
    return
  end
  vim.fn.setreg('+', cwd)
  vim.fn.setreg('"', cwd)
  vim.notify('conductor: copied ' .. cwd, vim.log.levels.INFO)
end

local function view_for(instance)
  views[instance.id] = views[instance.id] or { tool_lines = {} }
  return views[instance.id]
end

local function window_valid(window)
  return window ~= nil and vim.api.nvim_win_is_valid(window)
end

local function buffer_valid(buffer)
  return buffer ~= nil and vim.api.nvim_buf_is_valid(buffer)
end

---@param instance ConductorInstance
---@return string[] lines, table<integer, integer> tool_lines map of line-number -> log index
local function render_lines(instance)
  local lines = {}
  local tool_lines = {}
  local function add(text)
    for _, line in ipairs(vim.split(text, '\n', { plain = true })) do
      lines[#lines + 1] = line
    end
  end

  add(('# %s  `%s`'):format(instance.name, instance.status))
  if instance.watch_only then
    add '> read-only: this session is driven by another pi process (e.g. a subagent).'
    add '> Steer it from its parent agent; it updates here as it runs.'
  elseif instance.readonly then
    add '> read-only: this session runs in a terminal pi without the conductor bridge.'
    add '> Update conductor-presence and restart that pi to chat from here.'
  end
  add ''
  for index, entry in ipairs(instance.log) do
    if entry.role == 'user' then
      add '## You'
      add(entry.text)
      add ''
    elseif entry.role == 'assistant' then
      add '## Agent'
      add(entry.text)
      add ''
    elseif entry.role == 'tool' then
      local marker
      if entry.running then
        marker = '…'
      elseif entry.is_error then
        marker = '✗'
      else
        marker = entry.expanded and '▼' or '▶'
      end
      local label = entry.summary ~= '' and ('%s `%s`'):format(entry.text, entry.summary) or entry.text
      add(('> %s %s'):format(marker, label))
      tool_lines[#lines] = index
      if entry.expanded and entry.output and entry.output ~= '' then
        add '```'
        add(entry.output)
        add '```'
      end
      add ''
    else
      add('> ' .. entry.text:gsub('\n', '\n> '))
      add ''
    end
  end
  if instance.partial ~= '' then
    add '## Agent'
    add(instance.partial)
  end
  return lines, tool_lines
end

---Winbar text pinning the conversation's first prompt above the log: one
---line, whitespace flattened, cut to fit the window width. Empty until the
---conversation has a user message.
---@param instance ConductorInstance
---@param window integer
---@return string
local function first_prompt_winbar(instance, window)
  local first_prompt
  for _, entry in ipairs(instance.log) do
    if entry.role == 'user' then
      first_prompt = entry.text
      break
    end
  end
  if not first_prompt then
    return ''
  end
  local prefix = ' You: '
  local text = vim.trim(first_prompt:gsub('%s+', ' '))
  local available = vim.api.nvim_win_get_width(window) - vim.fn.strdisplaywidth(prefix) - 1
  if vim.fn.strdisplaywidth(text) > available then
    local kept = math.max(available - 1, 0)
    -- Drop characters until the text fits (handles wide characters).
    local character_count = vim.fn.strchars(text)
    text = vim.fn.strcharpart(text, 0, math.min(kept, character_count))
    while vim.fn.strdisplaywidth(text) > kept and text ~= '' do
      text = vim.fn.strcharpart(text, 0, vim.fn.strchars(text) - 1)
    end
    text = text .. '…'
  end
  -- `%` is statusline syntax: escape it so the prompt renders literally.
  return '%#Title#' .. prefix .. '%#Normal#' .. text:gsub('%%', '%%%%')
end

---Minimum interval between chat re-renders while streaming. Streaming emits one
---`text_delta` per token, and each render rebuilds the whole buffer (O(log)), so
---rendering per-token makes long conversations lag. We coalesce bursts into at
---most one render per interval, with a guaranteed trailing render for final state.
local REFRESH_INTERVAL_MS = 60

---Immediately rebuild the chat buffer; follows tail unless user scrolled up.
---@param instance ConductorInstance
local function do_render(instance)
  if not buffer_valid(instance.chat_bufnr) then
    return
  end
  local view = view_for(instance)
  local bufnr = instance.chat_bufnr
  local lines, tool_lines = render_lines(instance)
  view.tool_lines = tool_lines

  -- Detect whether each window showing the log is at the tail before redraw.
  local tail_windows = {}
  local old_line_count = vim.api.nvim_buf_line_count(bufnr)
  for _, window in ipairs(vim.fn.win_findbuf(bufnr)) do
    local cursor_row = vim.api.nvim_win_get_cursor(window)[1]
    tail_windows[window] = cursor_row >= old_line_count - 1
  end

  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
  require('conductor.highlights').highlight_user_headers(bufnr)
  require('conductor.highlights').content_changed(bufnr)

  for window, was_at_tail in pairs(tail_windows) do
    if vim.api.nvim_win_is_valid(window) then
      if was_at_tail then
        vim.api.nvim_win_set_cursor(window, { #lines, 0 })
      end
      vim.wo[window].winbar = first_prompt_winbar(instance, window)
    end
  end
end

---Render now (skipping the throttle) and move the log window to the last
---line, so an opened chat starts at the bottom of the conversation. From
---there `do_render`'s tail-following keeps it at the bottom while streaming.
---@param instance ConductorInstance
local function render_at_bottom(instance)
  local view = view_for(instance)
  if view.refresh_timer then
    view.refresh_timer:stop()
    view.refresh_pending = false
  end
  view.last_render = vim.uv.now()
  do_render(instance)
  if window_valid(shell.log_win) and vim.api.nvim_win_get_buf(shell.log_win) == instance.chat_bufnr then
    vim.api.nvim_win_set_cursor(shell.log_win, { vim.api.nvim_buf_line_count(instance.chat_bufnr), 0 })
  end
end

---Remember where the log window sits in the session it shows, so reopening
---that session later puts the cursor back. Call before its buffer leaves
---the log window (swap or close).
local function save_log_view()
  local instance = shell.instance
  if not instance or not window_valid(shell.log_win) or vim.api.nvim_win_get_buf(shell.log_win) ~= instance.chat_bufnr then
    return
  end
  local view = view_for(instance)
  view.saved_view = vim.api.nvim_win_call(shell.log_win, vim.fn.winsaveview)
  -- Same tail test as `do_render`: on the last line (or one above) counts as
  -- following the conversation.
  view.saved_at_bottom = view.saved_view.lnum >= vim.api.nvim_buf_line_count(instance.chat_bufnr) - 1
end

---Render a session that was just put in the log window: back where the
---cursor was when it was last shown, or at the bottom when it was following
---the tail (or has never been shown).
---@param instance ConductorInstance
local function render_restoring_view(instance)
  local view = view_for(instance)
  local saved = view.saved_view
  if not saved or view.saved_at_bottom then
    render_at_bottom(instance)
    return
  end
  render_at_bottom(instance)
  if window_valid(shell.log_win) and vim.api.nvim_win_get_buf(shell.log_win) == instance.chat_bufnr then
    local restored = vim.deepcopy(saved)
    restored.lnum = math.min(restored.lnum, vim.api.nvim_buf_line_count(instance.chat_bufnr))
    vim.api.nvim_win_call(shell.log_win, function()
      vim.fn.winrestview(restored)
    end)
  end
end

-- Re-cut the pinned first prompt when the log window changes width, so an
-- idle session (no re-render) still fits its winbar to the new size.
vim.api.nvim_create_autocmd({ 'WinResized', 'VimResized' }, {
  group = vim.api.nvim_create_augroup('conductor_chat_winbar', { clear = true }),
  callback = function()
    local instance = shell.instance
    if instance and window_valid(shell.log_win) and vim.api.nvim_win_get_buf(shell.log_win) == instance.chat_bufnr then
      vim.wo[shell.log_win].winbar = first_prompt_winbar(instance, shell.log_win)
    end
  end,
})

---Throttled re-render: renders immediately if enough time has elapsed since the
---last render, otherwise schedules a single trailing render. This keeps streaming
---smooth without dropping the final state.
---@param instance ConductorInstance
function M.refresh(instance)
  if not buffer_valid(instance.chat_bufnr) then
    return
  end
  local view = view_for(instance)
  local now = vim.uv.now()
  local elapsed = now - (view.last_render or 0)

  if elapsed >= REFRESH_INTERVAL_MS then
    if view.refresh_timer then
      view.refresh_timer:stop()
      view.refresh_pending = false
    end
    view.last_render = now
    do_render(instance)
    return
  end

  -- A render happened recently; coalesce this call into a single trailing render.
  if view.refresh_pending then
    return
  end
  view.refresh_pending = true
  view.refresh_timer = view.refresh_timer or vim.uv.new_timer()
  view.refresh_timer:start(
    REFRESH_INTERVAL_MS - elapsed,
    0,
    vim.schedule_wrap(function()
      view.refresh_pending = false
      view.last_render = vim.uv.now()
      do_render(instance)
    end)
  )
end

---Toggle the tool entry under the cursor.
---@param instance ConductorInstance
local function toggle_tool_at_cursor(instance)
  local view = view_for(instance)
  local cursor_row = vim.api.nvim_win_get_cursor(0)[1]
  -- Search current line, then scan upward to the nearest tool line.
  local log_index = view.tool_lines[cursor_row]
  if not log_index then
    for row = cursor_row - 1, 1, -1 do
      if view.tool_lines[row] then
        log_index = view.tool_lines[row]
        break
      end
    end
  end
  if not log_index then
    return
  end
  local entry = instance.log[log_index]
  if entry and entry.role == 'tool' and not entry.running then
    entry.expanded = not entry.expanded
    M.refresh(instance)
  end
end

---Jump to the next/previous tool line.
---@param instance ConductorInstance
---@param direction 1|-1
local function jump_tool(instance, direction)
  local view = view_for(instance)
  local cursor_row = vim.api.nvim_win_get_cursor(0)[1]
  local best
  for row in pairs(view.tool_lines) do
    if direction == 1 and row > cursor_row and (not best or row < best) then
      best = row
    elseif direction == -1 and row < cursor_row and (not best or row > best) then
      best = row
    end
  end
  if best then
    vim.api.nvim_win_set_cursor(0, { best, 0 })
  end
end

local ensure_input_buf -- defined below; `set_input` needs it first

---Send the input buffer contents as a prompt.
---@param instance ConductorInstance
local function submit_input(instance)
  local view = view_for(instance)
  if not buffer_valid(view.input_buf) then
    return
  end
  local input_lines = vim.api.nvim_buf_get_lines(view.input_buf, 0, -1, false)
  local text = vim.trim(table.concat(input_lines, '\n'))
  if text == '' then
    return
  end
  -- Built-in commands may refuse the input (unknown command, agent busy):
  -- keep the text so it can be fixed instead of retyped.
  if require('conductor.supervisor').submit(instance, text) then
    vim.api.nvim_buf_set_lines(view.input_buf, 0, -1, false, {})
    -- Sent: leave insert mode (takes effect once the mapping returns).
    require('conductor.completion').close_if_open()
    vim.cmd 'stopinsert'
    -- A real prompt hands focus to the live sessions pane when it is open on
    -- this tab (`sidebar.open()` would build it on a new tab, away from the
    -- chat). Built-in `/` commands stay in the input bar, e.g. `/fork`
    -- restores a message there to edit. Scheduled so insert mode has fully
    -- ended before focus moves.
    if text:sub(1, 1) ~= '/' then
      vim.schedule(function()
        local sidebar = require 'conductor.sidebar'
        for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if sidebar.is_window(window) then
            vim.api.nvim_set_current_win(window)
            return
          end
        end
      end)
    end
  end
end

---Replace the input bar's text (e.g. the message restored by `/fork`) and
---focus it when this instance is the one on screen.
---@param instance ConductorInstance
---@param text string
function M.set_input(instance, text)
  local view = view_for(instance)
  local bufnr = ensure_input_buf(instance)
  local lines = vim.split(text, '\n', { plain = true })
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  if shell.instance == instance and window_valid(shell.input_win) and vim.api.nvim_win_get_buf(shell.input_win) == view.input_buf then
    vim.api.nvim_set_current_win(shell.input_win)
    vim.api.nvim_win_set_cursor(shell.input_win, { #lines, #lines[#lines] })
  end
end

---Ensure the per-instance input buffer (with its keymaps) exists.
---@param instance ConductorInstance
---@return integer input_buf
function ensure_input_buf(instance)
  local view = view_for(instance)
  if buffer_valid(view.input_buf) then
    return view.input_buf
  end

  view.input_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(view.input_buf, ('conductor://input/%d'):format(instance.id))
  vim.bo[view.input_buf].buftype = 'nofile'
  vim.bo[view.input_buf].bufhidden = 'hide'
  vim.bo[view.input_buf].swapfile = false
  -- Own filetype so completion plugins see a dedicated buffer (no markdown
  -- path/buffer sources on `/`); markdown highlighting via `syntax` only.
  local completion = require 'conductor.completion'
  vim.bo[view.input_buf].filetype = completion.FILETYPE
  vim.bo[view.input_buf].syntax = 'markdown'
  vim.b[view.input_buf].conductor_instance_id = instance.id
  completion.attach(view.input_buf)

  local config = require 'conductor.config'
  local options = { buffer = view.input_buf, nowait = true }
  config.map('input', 'send', { 'n', 'i' }, function()
    -- With a completion menu open, <CR> accepts the item instead of sending.
    if vim.api.nvim_get_mode().mode:sub(1, 1) == 'i' and completion.accept_if_open() then
      return
    end
    submit_input(instance)
  end, vim.tbl_extend('force', options, { desc = 'Conductor: send prompt / run command' }))
  config.map('input', 'newline', 'i', '<CR>', vim.tbl_extend('force', options, { desc = 'Conductor: newline' }))
  config.map('input', 'focus_log', { 'n', 'i' }, function()
    completion.close_if_open()
    vim.cmd 'stopinsert'
    if window_valid(shell.log_win) then
      vim.api.nvim_set_current_win(shell.log_win)
    end
  end, vim.tbl_extend('force', options, { desc = 'Conductor: focus log' }))
  -- Normal mode only: in insert mode <C-c> keeps its native Vim meaning
  -- (leave insert mode) instead of cancelling the turn by accident.
  config.map('input', 'cancel', 'n', function()
    require('conductor.supervisor').abort(instance)
  end, vim.tbl_extend('force', options, { desc = 'Conductor: cancel turn' }))
  -- Normal mode only, so typing `gy` in a prompt is unaffected.
  config.map('input', 'copy_cwd', 'n', function()
    M.copy_cwd(instance.cwd)
  end, vim.tbl_extend('force', options, { desc = 'Conductor: copy session folder' }))
  config.map('input', 'close', 'n', function()
    M.close(instance)
  end, vim.tbl_extend('force', options, { desc = 'Conductor: close chat' }))

  require('conductor.help').attach(view.input_buf)
  return view.input_buf
end

---Close the shared chat + input windows (buffers survive for reopening).
---@param instance ConductorInstance
function M.close(instance)
  local view = view_for(instance)
  if view.refresh_timer then
    view.refresh_timer:stop()
    view.refresh_timer:close()
    view.refresh_timer = nil
    view.refresh_pending = false
  end
  save_log_view()
  if window_valid(shell.input_win) then
    vim.api.nvim_win_close(shell.input_win, true)
  end
  if window_valid(shell.log_win) then
    vim.api.nvim_win_close(shell.log_win, true)
  end
  shell.input_win = nil
  shell.log_win = nil
  shell.instance = nil
  -- Drop the sidebar's highlight on the session that was shown.
  require('conductor.sidebar').render()
end

---The instance shown in the chat window, or nil when the chat is closed.
---@return ConductorInstance|nil
function M.current_instance()
  if window_valid(shell.log_win) then
    return shell.instance
  end
  return nil
end

---Focus the input bar in insert mode.
---@param instance ConductorInstance
---@param opts { at_bottom?: boolean }|nil passed to `M.open`
function M.input_prompt(instance, opts)
  M.open(instance, opts)
  if window_valid(shell.input_win) then
    vim.api.nvim_set_current_win(shell.input_win)
    vim.cmd 'startinsert'
  end
end

---Swap the given instance's chat + input buffers into the shared shell windows.
---@param instance ConductorInstance
local function display_in_shell(instance)
  save_log_view()
  vim.api.nvim_win_set_buf(shell.log_win, instance.chat_bufnr)
  vim.api.nvim_win_set_buf(shell.input_win, ensure_input_buf(instance))
  -- Window options are remembered per buffer, so a swap can bring back a
  -- stale statusline (or conceal level): re-apply ours.
  local expression = require('conductor.statusline').expression()
  vim.wo[shell.log_win].statusline = expression
  vim.wo[shell.log_win].conceallevel = 3
  vim.wo[shell.input_win].statusline = expression
  shell.instance = instance
end

---Open (or focus) the chat view for an instance. There is only ever one chat
---window pair; opening a different instance reuses it, swapping buffers in.
---@param instance ConductorInstance
---@param opts { reuse_win?: integer, at_bottom?: boolean }|nil when `reuse_win`
---is a valid window, adopt it as the log pane (splitting the prompt below it)
---instead of opening a fresh vsplit — lets the browser replace its log-preview
---pane in place. `at_bottom` shows the end of the log instead of restoring the
---session's saved position (for continuing the conversation).
function M.open(instance, opts)
  opts = opts or {}
  local render = opts.at_bottom and render_at_bottom or render_restoring_view
  if not buffer_valid(instance.chat_bufnr) then
    local bufnr = vim.api.nvim_create_buf(false, true)
    instance.chat_bufnr = bufnr
    vim.api.nvim_buf_set_name(bufnr, ('conductor://chat/%d'):format(instance.id))
    vim.bo[bufnr].buftype = 'nofile'
    vim.bo[bufnr].bufhidden = 'hide'
    vim.bo[bufnr].swapfile = false
    vim.bo[bufnr].filetype = 'markdown'
    vim.bo[bufnr].modifiable = false

    local config = require 'conductor.config'
    local options = { buffer = bufnr, nowait = true }
    config.map('chat', 'focus_input', 'n', function()
      M.input_prompt(instance)
    end, vim.tbl_extend('force', options, { desc = 'Conductor: focus input' }))
    config.map('chat', 'toggle_tool', 'n', function()
      toggle_tool_at_cursor(instance)
    end, vim.tbl_extend('force', options, { desc = 'Conductor: toggle tool output' }))
    config.map('chat', 'next_tool', 'n', function()
      jump_tool(instance, 1)
    end, vim.tbl_extend('force', options, { desc = 'Conductor: next tool call' }))
    config.map('chat', 'prev_tool', 'n', function()
      jump_tool(instance, -1)
    end, vim.tbl_extend('force', options, { desc = 'Conductor: previous tool call' }))
    config.map('chat', 'cancel', 'n', function()
      require('conductor.supervisor').abort(instance)
    end, vim.tbl_extend('force', options, { desc = 'Conductor: cancel turn' }))
    config.map('chat', 'copy_cwd', 'n', function()
      M.copy_cwd(instance.cwd)
    end, vim.tbl_extend('force', options, { desc = 'Conductor: copy session folder' }))
    config.map('chat', 'close', 'n', function()
      M.close(instance)
    end, vim.tbl_extend('force', options, { desc = 'Conductor: close chat' }))
    config.map('chat', 'focus_sidebar', 'n', function()
      -- Focuses the live sessions pane, reopening it if it was closed.
      require('conductor.sidebar').open()
    end, vim.tbl_extend('force', options, { desc = 'Conductor: focus sessions pane' }))

    require('conductor.help').attach(bufnr)

    -- Pick up a branch switched outside the agent when the chat is entered.
    vim.api.nvim_create_autocmd('BufEnter', {
      buffer = bufnr,
      callback = function()
        sync_cwd(instance)
      end,
    })
  end
  sync_cwd(instance)

  -- Shell already open: just swap this instance's buffers into the shared
  -- windows and focus the log. No new split.
  if window_valid(shell.log_win) and window_valid(shell.input_win) then
    display_in_shell(instance)
    vim.api.nvim_set_current_win(shell.log_win)
    render(instance)
    require('conductor.notify').mark_read(instance)
    require('conductor.sidebar').reveal()
    return
  end

  -- First open: build the shared shell (log window + input bar below it).
  -- When handed an existing window (e.g. the browser's log-preview pane),
  -- adopt it in place so the chat *replaces* that pane instead of adding a
  -- fresh vsplit alongside it. Otherwise adopt the *current* window so the
  -- chat opens in place — except when the current window is the sidebar,
  -- which must stay put: reuse the window to its right, splitting one off
  -- only if there is nothing there yet.
  if window_valid(opts.reuse_win) then
    vim.api.nvim_set_current_win(opts.reuse_win)
    shell.log_win = opts.reuse_win
  elseif require('conductor.sidebar').is_window(vim.api.nvim_get_current_win()) then
    local sidebar_win = vim.api.nvim_get_current_win()
    vim.cmd 'wincmd l'
    if vim.api.nvim_get_current_win() == sidebar_win then
      -- No neighbour to the right: carve one out.
      vim.cmd 'rightbelow vsplit'
      -- The sidebar was alone on its tab (full width), so the split halved
      -- it; shrink it back to its configured width.
      require('conductor.sidebar').apply_width()
    end
    shell.log_win = vim.api.nvim_get_current_win()
  else
    shell.log_win = vim.api.nvim_get_current_win()
  end
  vim.api.nvim_win_set_buf(shell.log_win, instance.chat_bufnr)
  vim.wo[shell.log_win].wrap = true
  vim.wo[shell.log_win].linebreak = true
  vim.wo[shell.log_win].number = false
  vim.wo[shell.log_win].relativenumber = false
  vim.wo[shell.log_win].signcolumn = 'no'
  -- Markdown renderers (e.g. markview.nvim) hide markup such as `## ` by
  -- concealing it. They set this on attach, but the filetype is set before
  -- the buffer is in any window, so set it here. 3 (not 2) so concealed runs
  -- take no column and rendered tables stay aligned.
  vim.wo[shell.log_win].conceallevel = 3
  -- Session folder in the statusline (see `conductor.statusline`).
  vim.wo[shell.log_win].statusline = require('conductor.statusline').expression()

  vim.cmd 'belowright 5split'
  shell.input_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(shell.input_win, ensure_input_buf(instance))
  vim.wo[shell.input_win].number = false
  vim.wo[shell.input_win].relativenumber = false
  vim.wo[shell.input_win].signcolumn = 'no'
  vim.wo[shell.input_win].winfixheight = true
  -- Session details (model, thinking, context, status) in the statusline; a
  -- statusline plugin may replace this (see lua/lualine/extensions/).
  vim.wo[shell.input_win].statusline = require('conductor.statusline').expression()

  shell.instance = instance
  vim.api.nvim_set_current_win(shell.log_win)
  render(instance)
  require('conductor.notify').mark_read(instance)
  -- Highlight this session on the sidebar and move its cursor there.
  require('conductor.sidebar').reveal()
end

---Whether the given window is one of the shared chat shell windows (log or
---input). Lets other panels (e.g. the browser) avoid clobbering a live chat
---that is sharing their layout.
---@param window integer|nil
---@return boolean
function M.is_shell_window(window)
  return window ~= nil and (window == shell.log_win or window == shell.input_win)
end

return M
