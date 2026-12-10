# conductor.nvim

Manage AI agent conversations from Neovim. Discover sessions, preview conversation logs in a telescope picker, and resume them in a terminal.

Currently supports the [pi coding agent](https://github.com/earendil-works/pi-mono); the adapter interface is designed so other harnesses (Claude Code, OpenCode, ...) can be added.

## Status / Roadmap

- **Phase 1 (done)**: session discovery, telescope picker with parsed conversation-log preview, resume in terminal
- **Phase 2 (done)**: RPC supervisor — spawn/manage `pi --mode rpc` processes, live sidebar with per-session status (streaming / needs input / idle / error), streaming chat buffer, agent dialog forwarding
- **Phase 3 (done)**: richer chat view — collapsible tool calls with captured output, tool navigation, persistent multi-line input bar
- **Slash commands (done)**: pi built-in commands (`/model`, `/compact`, `/fork`, …) and `!cmd` shell shortcuts in managed sessions, with `/` completion
- **Phase 4 (done)**: backend-neutral picker core + fzf-lua backend, external-session visibility via the bundled `conductor-presence` pi extension
- **Later**: image support, richer external-session interaction (steering via socket)

## Requirements

- Neovim 0.10+
- [telescope.nvim](https://github.com/nvim-telescope/telescope.nvim)
- [snacks.nvim](https://github.com/folke/snacks.nvim) (optional, preferred terminal backend)
- `pi` on `PATH`

## Installation (lazy.nvim)

```lua
{
  'conductor.nvim',
  dir = 'D:/projects/conductor.nvim', -- local development
  dependencies = { 'nvim-telescope/telescope.nvim' },
  cmd = 'Conductor',
  keys = {
    { '<leader>aa', '<cmd>Conductor browse<cr>', desc = 'Agent session browser (cwd)' },
    { '<leader>aA', '<cmd>Conductor browse_all<cr>', desc = 'Agent session browser (all)' },
    { '<leader>af', '<cmd>Conductor sessions<cr>', desc = 'Agent sessions picker (all)' },
    { '<leader>ah', '<cmd>Conductor here<cr>', desc = 'Agent sessions picker (cwd)' },
    { '<leader>ap', '<cmd>Conductor panel<cr>', desc = 'Agent panel (live sessions)' },
    { '<leader>an', '<cmd>Conductor new<cr>', desc = 'Agent new session' },
  },
  opts = {},
}
```

## Usage

| Command | Description |
|---|---|
| `:Conductor browse` | Toggle the session browser (left list panel, cwd sessions) |
| `:Conductor browse_all` | Toggle the session browser across all projects |
| `:Conductor sessions` | Pick from all sessions across projects (fuzzy picker) |
| `:Conductor here` | Pick from sessions for the current working directory |
| `:Conductor panel` | Toggle the live sessions sidebar |
| `:Conductor new [name]` | Spawn a new managed agent instance |
| `:Conductor search` | Grep across every session's conversation text |

### Session browser (`:Conductor browse`)

A persistent left panel lists sessions grouped by project directory (current
working directory by default). Moving the cursor over a session renders its
full conversation — including collapsible tool calls — in the main window on
the right.

| Key | Action |
|---|---|
| `j` / `k` | Navigate sessions; the content panel follows |
| `<CR>` | Focus the content panel |
| `gr` | Resume the session in a terminal |
| `ga` | Attach as a managed instance (headless RPC + chat) |
| `go` | Open the raw session `.jsonl` |
| `gf` | Toggle the folder filter: current folder only / all projects |
| `gn` | Create a new session (prompts for name + editable location) |
| `g/` | Live grep across all sessions — type to filter, `<CR>` jumps to the match |
| `gy` | Copy the folder of the session (or project header) under the cursor; in the content panel, of the shown session |
| `gR` | Refresh the session list |
| `g?` | Toggle the keybinding cheatsheet |
| `q` | Close the browser |

#### Editing the list (oil.nvim-style)

The list buffer is modifiable; edit it like any text and `:w` applies the
changes to the session files on disk (after a confirmation prompt):

- **Rename** — change a session's name in place (appends a `session_info`
  entry, pi's own rename mechanism)
- **Delete** — delete the session's line (`dd`)
- **Move** — move a session's line under another project header (the header
  cwd in the `.jsonl` is rewritten so pi resumes it in the new project)
- **Copy** — paste a yanked session line under another project header
  (the copy gets a fresh session id); optionally edit the name on the copy
- **Create** — add a new indented line with a session name under a project
  header (creates an empty session you can attach to or resume)

Project headers are the unindented lines; you can also type a new header
(e.g. `~/code/other-project`) and place sessions under it. Session lines
carry a concealed `/id` token — leave it intact when editing names.

In the content panel: `<CR>` expands/collapses the tool call under the cursor,
`]t` / `[t` jump between tool calls, `q` closes the browser.

In the picker:

- `<CR>` — resume the session in a terminal (`pi --session <path>`)
- `<C-a>` — attach the session as a *managed* instance (headless RPC + chat buffer)
- `<C-o>` — open the raw session `.jsonl` file

In the sidebar (`:Conductor panel`):

| Key | Action |
|---|---|
| `<CR>` | Open the chat buffer for the instance under the cursor |
| `gp` | Open the chat with the cursor in the prompt (attaches an external session first) |
| `gn` | Spawn a new instance |
| `gc` | Cancel the agent's running turn (orange light while cancelling, gray once cancelled) |
| `gx` | Kill instance and remove it |
| `gr` | Resume the session in a terminal (stops the headless agent) |
| `gd` | Review the session's changes in diffview (needs diffview.nvim) |
| `ge` | Open the session's folder in a new tab, changed files in the quickfix list |
| `gy` | Copy the session's folder path (clipboard and unnamed register) |
| `K` | Session details float (press again to focus it) |
| `j` / `k` | Jump to the next / previous session |
| `u` | Jump to the next unread session |
| `g?` | Toggle the keybinding cheatsheet |
| `q` | Close sidebar |

Status icons: running · needs input (agent finished or asked a question) · idle · error · exited. When an agent extension asks a question (select/confirm/input), conductor surfaces it via `vim.ui.select`/`vim.ui.input` and marks the instance *needs input*.

**Notifications and unread sessions.** When a session finishes a turn, waits for a dialog answer, or stops with an error while its chat is not on screen (or Neovim is unfocused), conductor raises a `vim.notify` alert (works with nvim-notify, snacks, noice) and marks the session *unread*: its name turns bold and its light turns bright yellow (`ConductorLedDone`; a pending dialog uses `ConductorLedBlocked` and the label *needs answer*). Status lights: green running, orange cancelling, red error, blue starting, gray exited or cancelled; bright yellow means an unread session waits for you (finished, or a dialog); brown (`ConductorLedWaiting` / `ConductorLedIdle`) means it is idle or waiting and already seen. Showing its chat marks it read; `u` jumps to the next unread session. Terminal sessions alert when they go from running to waiting (seen by the 2-second presence poll). Configure under `notifications`; `notifications.system` is a hook for operating-system notifications.

### External sessions (pi running in a terminal)

Install the bundled presence extension so pi processes running outside Neovim appear in the sidebar with live status:

```bash
cp pi-extension/conductor-presence.ts ~/.pi/agent/extensions/
```

External sessions are shown in an `External (terminal)` section (status polled every 2s while the sidebar is open; dead processes are pruned automatically). `<CR>` opens their session log read-only — prompting into an external TUI is out of scope for now.

### fzf-lua backend

Set `picker.backend = 'fzf-lua'` to use fzf-lua instead of telescope. Same actions: `<CR>` resume, `<C-a>` attach managed, `<C-o>` open raw log. Falls back to telescope if fzf-lua is not installed.

### Chat view

The chat view is a markdown log window with a persistent input bar below it.

Log window:

| Key | Action |
|---|---|
| `i` | Focus the input bar (insert mode) |
| `<CR>` | Expand/collapse the tool call under (or above) the cursor |
| `]t` / `[t` | Jump to next / previous tool call |
| `<C-c>` | Abort the running agent |
| `gy` | Copy the session's folder path (clipboard and unnamed register) |
| `g?` | Toggle the keybinding cheatsheet |
| `q` | Close the chat view |

Tool calls render as `▶ bash \`echo hi\`` while collapsed; expanding shows the captured output in a fenced code block. Running tools show `…`, failed tools `✗`.

Input bar:

| Key | Action |
|---|---|
| `<CR>` | Send prompt / run command (normal or insert mode); accepts the item when a completion menu is open |
| `<S-CR>` | Insert newline |
| `<C-c>` | Cancel the agent's running turn (normal mode; in insert mode it just leaves insert mode) |
| `<C-k>` | Focus the log window |
| `<C-x><C-o>` | Complete `/` commands or `@` files manually |
| `gy` | Copy the session's folder path (normal mode) |
| `g?` | Toggle the keybinding cheatsheet |
| `q` | Close the chat view (normal mode) |

The input bar's statusline shows the session's model, thinking level, context usage and status; the log window's statusline shows the folder the agent works in and its git branch (the short commit hash on a detached HEAD). The log buffer exposes them as `b:conductor_cwd` and `b:conductor_git_branch` for your own statusline components. [lualine](https://github.com/nvim-lualine/lualine.nvim) rewrites every window's statusline, so lualine users should enable the bundled extension:

```lua
require('lualine').setup { extensions = { 'conductor_input' } }
```

#### Slash commands and shell shortcuts

pi only runs its built-in commands in its terminal interface, so conductor checks the input bar text before sending it:

| Input | What happens |
|---|---|
| `/model [provider/model]` | Switch model (no argument: pick from a list) |
| `/thinking [level]` | Set the thinking level (no argument: pick from a list) |
| `/compact [instructions]` | Compact the context; reports tokens before → after |
| `/new` | Start a new session (clears the chat log) |
| `/name [name]` | Rename the session, or show the current name |
| `/session` | Messages, tokens, cost and context usage |
| `/fork` | Pick an earlier message; forks the session and puts that message back in the input bar |
| `/clone` | Duplicate the session at its current position |
| `/export [path]` | Export the session as HTML |
| `/copy` | Copy the last assistant reply to the `+` register |
| `/help` | List every command available in this session |
| `!cmd` | Run a shell command; output shown as a tool entry and sent to the model |
| `!!cmd` | Same, but the output is kept from the model |
| `/skill:name`, `/template`, extension commands | Sent to pi unchanged; pi expands / runs them |
| `//text` | Sends a literal `/text` to the model |

- Unknown `/words` are refused with a warning and the text stays in the input bar.
- Terminal-only commands (`/settings`, `/login`, `/tree`, `/resume`, `/reload`, `/quit`, …) are refused instead of being sent to the model.
- `/model`, `/compact`, `/new`, `/fork` and `/clone` are refused while the agent is replying — cancel the turn first with `<C-c>`.

**Completion.** Typing `/` at the start of the input bar opens a command menu (built-ins plus pi's skills, templates and extension commands). The input bar has its own filetype, `conductor_input` (markdown highlighting is kept). If [blink.cmp](https://github.com/saghen/blink.cmp) is installed, conductor registers a `conductor` source at runtime and limits that filetype to it, so no blink config change is needed and path/buffer suggestions don't appear on `/`. Without blink, Neovim's built-in popup is used. Set `chat.slash_completion = false` to disable the automatic menu. Accepting a command never appends `()` (blink's auto-brackets are turned off for `conductor_input`).

**File references.** Typing `@` at the start of the input or after a space opens a file menu, like pi's terminal. Accepting inserts `@relative/path ` (folders insert `@folder/` and keep completing inside it); the path is sent as text and the agent reads the file itself. Files come from the session's folder via `rg --files` (falling back to `git ls-files`), so `.gitignore` is honoured; the list is cached per folder and refreshed after 30 seconds. Set `chat.file_completion = false` to disable it.

The previewer shows the **parsed conversation log** — user prompts and assistant replies only — not the raw JSONL, so you can quickly assess which session you're looking at.

## Configuration (defaults)

```lua
require('conductor').setup {
  default_adapter = 'pi',
  adapters = {
    pi = {
      cmd = 'pi',
      sessions_dir = nil, -- defaults to ~/.pi/agent/sessions
    },
  },
  picker = {
    backend = 'telescope', -- or 'fzf-lua'
    preview_max_entries = 200,
    preview_max_lines_per_entry = 20,
  },
  sidebar = {
    width = 0.2, -- fraction of the editor width (min 25 columns), or a column count
  },
  browser = {
    width = 0.2, -- session-list panel: same rule as the sidebar
  },
  notifications = {
    enabled = true,
    on = { done = true, blocked = true, error = true, exited = false },
    suppress_when_visible = true, -- no alert for the chat on screen while Neovim has focus
    -- Optional operating-system notification hook, called after each alert:
    -- system = function(o) vim.system { 'notify-send', o.title, o.message } end,
    system = nil,
  },
  chat = {
    slash_completion = true, -- open `/` command completion automatically in the input bar
    file_completion = true, -- open `@` file completion in the input bar
  },
  terminal = {
    backend = 'snacks', -- 'snacks', 'split', or 'external'
    snacks_win = { position = 'right', width = 0.5 },
    -- Used when backend = 'external'. Launch the resume command wherever you
    -- like (e.g. a new WezTerm tab). Return truthy on success; falsy/error
    -- falls back to a native nvim tab.
    -- open = function(o)
    --   return vim.system(vim.list_extend(
    --     { 'wezterm', 'cli', 'spawn', '--cwd', o.cwd, '--' }, o.argv)):wait().code == 0
    -- end,
    --
    -- Windows note: `argv[1]` is usually a .cmd/.bat shim (npm installs `pi` as
    -- `pi.cmd`). Spawning it directly makes the batch shim re-split arguments on
    -- spaces, corrupting session paths under e.g. `C:\Users\First Last\...` (the
    -- agent then exits non-zero). Launch through a shell that parses argv once:
    -- open = function(o)
    --   local q = {}
    --   for _, a in ipairs(o.argv) do
    --     q[#q + 1] = "'" .. tostring(a):gsub("'", "''") .. "'"
    --   end
    --   return vim.system({
    --     'wezterm', 'cli', 'spawn', '--cwd', o.cwd, '--',
    --     'pwsh', '-NoLogo', '-NoExit', '-Command', '& ' .. table.concat(q, ' '),
    --   }):wait().code == 0
    -- end,
  },
  -- Buffer-local keybindings, grouped by context. Override any key, or set it
  -- to `false` to disable it. Only the keys you change need to be listed.
  keymaps = {
    browser_list = {
      open = '<CR>',   -- open session content in the main window
      resume = 'gr',   -- resume in a terminal
      attach = 'ga',   -- attach as a managed (headless RPC) instance
      open_raw = 'go', -- open the raw log file
      toggle_cwd = 'gf', -- toggle the folder filter: current folder / all projects
      copy_cwd = 'gy', -- copy the folder of the session or header under the cursor
      refresh = 'gR',
      new = 'gn',
      close = 'q',
    },
    browser_content = {
      toggle_tool = '<CR>', next_tool = ']t', prev_tool = '[t', copy_cwd = 'gy', close = 'q',
    },
    sidebar = {
      open_chat = '<CR>', prompt = 'gp', new = 'gn', cancel = 'gc', kill = 'gx', close = 'q',
      resume = 'gr', -- resume in a terminal (stops the headless agent)
      review = 'gd', edit_changes = 'ge', details = 'K', -- K: status, todo, changes, paths, full first prompt
      copy_cwd = 'gy', -- copy the session's folder path
      next_unread = 'u', -- jump to the next unread session
    },
    chat = {
      focus_input = 'i', toggle_tool = '<CR>', next_tool = ']t', prev_tool = '[t',
      cancel = '<C-c>', copy_cwd = 'gy', close = 'q',
    },
    input = {
      send = '<CR>', newline = '<S-CR>', focus_log = '<C-k>', cancel = '<C-c>', copy_cwd = 'gy', close = 'q',
    },
    help = {
      toggle = 'g?', -- toggle the keybinding cheatsheet (attached to every buffer)
    },
  },
}
```
