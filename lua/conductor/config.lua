local M = {}

---@class ConductorConfig
local defaults = {
  ---Default adapter used by pickers and commands.
  default_adapter = 'pi',
  adapters = {
    pi = {
      ---Executable used to resume sessions.
      cmd = 'pi',
      ---Session storage root. Defaults to ~/.pi/agent/sessions.
      sessions_dir = nil,
    },
  },
  picker = {
    ---Picker backend: 'telescope' or 'fzf-lua'.
    backend = 'telescope',
    ---Maximum number of log entries rendered in the previewer.
    preview_max_entries = 200,
    ---Truncate each preview message body to this many lines (0 = no limit).
    preview_max_lines_per_entry = 20,
  },
  sidebar = {
    ---Sidebar width: a fraction of the editor width (0 < width < 1, e.g. 0.2
    ---= 20%, at least 25 columns, kept on resize) or a column count (>= 1).
    width = 0.2,
    ---Remember the live sessions list across Neovim restarts. Restored
    ---sessions start stopped (idle); the first prompt restarts the agent. A
    ---session can only be open in one running Neovim at a time.
    persist = true,
  },
  browser = {
    ---Session-list panel width: a fraction of the editor width (0 < width < 1,
    ---e.g. 0.2 = 20%, at least 25 columns, kept on resize) or a column count.
    width = 0.2,
  },
  notifications = {
    ---Alert (via `vim.notify`) when a session needs attention and mark it
    ---unread in the sidebar until its chat is shown.
    enabled = true,
    ---Which transitions alert: a finished turn, a dialog waiting for an
    ---answer, an error, an agent process that stopped on its own. `done` also
    ---covers terminal (external) sessions going from running to waiting.
    on = { done = true, blocked = true, error = true, exited = false },
    ---No alert (and no unread marker) for the session whose chat is on screen
    ---in the current tab while Neovim has focus.
    suppress_when_visible = true,
    ---Optional hook for operating-system notifications, called after each
    ---alert. Example (Linux): function(o) vim.system { 'notify-send', o.title, o.message } end
    ---@type nil|fun(opts: { title: string, message: string, kind: string, instance: ConductorInstance|nil, external: ConductorExternalSession|nil })
    system = nil,
  },
  chat = {
    ---Open `/` command completion automatically in the input bar. Uses
    ---blink.cmp when installed (source registered at runtime for the
    ---`conductor_input` filetype), otherwise Neovim's built-in popup.
    ---`<C-x><C-o>` always works.
    slash_completion = true,
    ---Complete file references after `@` (start of input or after a
    ---space), inserting `@relative/path` as pi's terminal does. Files come
    ---from the session folder via `rg --files` (else `git ls-files`), so
    ---`.gitignore` is honoured. `<C-x><C-o>` works when the popup is closed.
    file_completion = true,
  },
  terminal = {
    ---How to open the resumed session:
    ---  'snacks'   - snacks.nvim terminal in a new nvim tab
    ---  'split'    - native nvim terminal in a new nvim tab
    ---  'external' - hand off to `terminal.open` (e.g. a new WezTerm tab)
    backend = 'snacks',
    ---Options passed to Snacks.terminal win config.
    snacks_win = { position = 'right', width = 0.5 },
    ---Handler for the 'external' backend. Receives the resume command so you
    ---can launch it in whatever terminal you like. Return truthy to signal
    ---success; return falsy/nil (or error) to fall back to a native nvim tab.
    ---Example (new WezTerm tab):
    ---  open = function(o)
    ---    return vim.system(vim.list_extend(
    ---      { 'wezterm', 'cli', 'spawn', '--cwd', o.cwd, '--' }, o.argv)):wait().code == 0
    ---  end
    ---
    ---NOTE (Windows): `argv[1]` is often a `.cmd`/`.bat` shim (npm installs `pi`
    ---as `pi.cmd`). Spawning it directly makes the batch shim re-expand `%*` and
    ---re-split arguments on spaces, corrupting any path that contains a space
    ---(e.g. a session under `C:\Users\First Last\...`). The agent then receives
    ---a mangled `--session` value and exits non-zero. Launch through a shell that
    ---parses argv exactly once instead. Example (Windows, PowerShell):
    ---  open = function(o)
    ---    local q = {}
    ---    for _, a in ipairs(o.argv) do
    ---      q[#q + 1] = "'" .. tostring(a):gsub("'", "''") .. "'"
    ---    end
    ---    return vim.system({
    ---      'wezterm', 'cli', 'spawn', '--cwd', o.cwd, '--',
    ---      'pwsh', '-NoLogo', '-NoExit', '-Command', '& ' .. table.concat(q, ' '),
    ---    }):wait().code == 0
    ---  end
    ---@type nil|fun(opts: { argv: string[], cwd: string|nil, session: ConductorSession }): boolean|nil
    open = nil,
  },
  ---Buffer-local keybindings, grouped by conductor context. Override any key by
  ---passing the same path in `setup()`; set a key to `false` to disable it.
  keymaps = {
    ---Session browser list panel (`:Conductor browse`).
    browser_list = {
      open = '<CR>', ---Open the session content in the main window.
      toggle_branches = '<Tab>', ---Expand/collapse a forked session's branch tips in the list.
      resume = 'gr', ---Resume the session in a terminal.
      attach = 'ga', ---Attach as a managed (headless RPC) instance.
      open_raw = 'go', ---Open the raw log file.
      toggle_cwd = 'gf', ---Toggle the folder filter: current folder only / all projects.
      refresh = 'gR', ---Refresh the session list.
      new = 'gn', ---Create a new session.
      search = 'g/', ---Grep search across all sessions' conversation text.
      copy_cwd = 'gy', ---Copy the folder of the session (or project header) under the cursor to the clipboard (`+`) and the unnamed register.
      close = 'q', ---Close the browser.
    },
    ---Session browser content window (parsed log view).
    browser_content = {
      toggle_tool = '<CR>', ---Toggle tool-call output under the cursor.
      next_tool = ']t', ---Jump to the next tool call.
      prev_tool = '[t', ---Jump to the previous tool call.
      switch_branch = 'gb', ---Switch which branch (conversation tip) is shown.
      copy_cwd = 'gy', ---Copy the shown session's folder path to the clipboard (`+`) and the unnamed register.
      close = 'q', ---Close the browser.
    },
    ---Live sessions sidebar (`:Conductor panel`).
    sidebar = {
      open_chat = '<CR>', ---Open the chat buffer for the instance under the cursor.
      enter = false, ---Enter the session under the cursor (same as open_chat). Unmapped by default so `l` keeps its cursor motion.
      prompt = 'gp', ---Open the chat with the cursor in the prompt (insert mode); attaches an external session first.
      new = 'gn', ---Create a new session.
      cancel = 'gc', ---Cancel the agent's running turn (the light turns orange while cancelling, dimmed once cancelled).
      kill = 'gx', ---Kill / remove the instance.
      resume = 'gr', ---Resume the session in a terminal (stops the headless agent; the row stays as a stopped instance).
      review = 'gd', ---Review the session's changes in diffview (needs diffview.nvim).
      edit_changes = 'ge', ---Open the session's folder in a new tab, changed files in the quickfix list.
      copy_cwd = 'gy', ---Copy the session's folder path to the clipboard (`+`) and the unnamed register.
      details = 'K', ---Session details float: status, process, todo, changes, file path, folder, full first prompt (press again to focus it).
      next_session = 'j', ---Jump to the next session row.
      prev_session = 'k', ---Jump to the previous session row.
      next_unread = 'u', ---Jump to the next unread session (finished or waiting while you were elsewhere).
      close = 'q', ---Close the sidebar.
    },
    ---Chat log window.
    chat = {
      focus_input = 'i', ---Focus the input bar in insert mode.
      toggle_tool = '<CR>', ---Toggle tool-call output under the cursor.
      next_tool = ']t', ---Jump to the next tool call.
      prev_tool = '[t', ---Jump to the previous tool call.
      cancel = '<C-c>', ---Cancel the agent's running turn.
      copy_cwd = 'gy', ---Copy the session's folder path to the clipboard (`+`) and the unnamed register.
      close = 'q', ---Close the chat view.
      focus_sidebar = false, ---Jump back to the live sessions pane, reopening it if closed. Unmapped by default so `h` keeps its cursor motion; use your window navigation keys.
    },
    ---Chat input bar (normal + insert mode).
    input = {
      send = '<CR>', ---Send the prompt.
      newline = '<S-CR>', ---Insert a literal newline (insert mode).
      focus_log = '<C-k>', ---Focus the log window.
      cancel = '<C-c>', ---Cancel the agent's running turn (normal mode).
      copy_cwd = 'gy', ---Copy the session's folder path to the clipboard (`+`) and the unnamed register (normal mode).
      close = 'q', ---Close the chat view (normal mode).
    },
    ---Keybinding cheatsheet, attached to every conductor buffer.
    help = {
      toggle = 'g?', ---Toggle the keybinding help float.
    },
  },
}

M.options = vim.deepcopy(defaults)

---Renamed keymap options: `{ context, old name, new name }`. A user value
---under the old name is copied to the new one (unless the new one is set
---too) and reported once, so existing configs keep working.
local renamed_keymaps = {
  { 'sidebar', 'stop', 'cancel' },
  { 'chat', 'abort', 'cancel' },
  { 'input', 'abort', 'cancel' },
}

---@param opts table|nil
function M.setup(opts)
  opts = opts or {}
  M.options = vim.tbl_deep_extend('force', vim.deepcopy(defaults), opts)
  local user_keymaps = type(opts.keymaps) == 'table' and opts.keymaps or {}
  local deprecated = {}
  for _, rename in ipairs(renamed_keymaps) do
    local context, old_name, new_name = rename[1], rename[2], rename[3]
    local user_group = user_keymaps[context]
    if type(user_group) == 'table' and user_group[old_name] ~= nil then
      if user_group[new_name] == nil then
        M.options.keymaps[context][new_name] = user_group[old_name]
      end
      M.options.keymaps[context][old_name] = nil
      deprecated[#deprecated + 1] = ('keymaps.%s.%s is renamed to keymaps.%s.%s'):format(context, old_name, context, new_name)
    end
  end
  if #deprecated > 0 then
    vim.notify('conductor: ' .. table.concat(deprecated, '; '), vim.log.levels.WARN)
  end
end

---Smallest width, in columns, of the browser list and the sidebar.
M.MIN_PANEL_WIDTH = 25

---Resolve a panel width option to columns. A fraction (0 < width < 1) is a
---share of the editor width, at least `MIN_PANEL_WIDTH` columns; a value >= 1
---is a column count. Anything else falls back to 20% of the editor.
---@param configured any `browser.width` or `sidebar.width`
---@return integer
function M.panel_width(configured)
  if type(configured) ~= 'number' or configured <= 0 then
    configured = 0.2
  end
  if configured < 1 then
    return math.max(M.MIN_PANEL_WIDTH, math.floor(vim.o.columns * configured))
  end
  return math.floor(configured)
end

---Set a buffer-local conductor keymap for `context.action`, honoring user
---overrides. Passing a key of `false` (or `nil`) in config disables it.
---@param context string key group under `options.keymaps` (e.g. 'sidebar')
---@param action string action name within the group (e.g. 'close')
---@param mode string|string[] keymap mode(s)
---@param rhs string|function
---@param opts table keymap options (must include `buffer`); `desc` is required
function M.map(context, action, mode, rhs, opts)
  local group = M.options.keymaps[context]
  local lhs = group and group[action]
  if not lhs then
    return
  end
  vim.keymap.set(mode, lhs, rhs, opts)
end

---Ask for the folder a new session should start in. The prompt is pre-filled
---with `default` (editable, with directory completion) so the location is
---confirmed or corrected before anything is spawned. The answer is trimmed,
---expanded (`~`, environment variables) and normalized. Cancelling does
---nothing; an empty answer is reported as an error.
---@param default string folder shown pre-filled in the prompt
---@param on_done fun(cwd: string) called with the chosen folder
function M.prompt_location(default, on_done)
  vim.ui.input({ prompt = 'Location: ', default = default, completion = 'dir' }, function(location)
    if location == nil then
      return -- cancelled
    end
    local cwd = vim.fs.normalize(vim.fn.expand(vim.trim(location)))
    if cwd == '' then
      vim.notify('conductor: location must not be empty', vim.log.levels.ERROR)
      return
    end
    on_done(cwd)
  end)
end

return M
