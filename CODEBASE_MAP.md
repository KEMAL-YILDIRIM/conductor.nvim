# Codebase Map
_Last updated: 2026-12-09_

## Architecture Overview

`conductor.nvim` is a Neovim plugin (pure Lua) for managing AI agent
conversations (sessions) from inside the editor. It discovers session logs,
previews parsed conversation transcripts, resumes/spawns agents, and renders
live streaming chat. It targets the **pi coding agent** today, but is built on
an **adapter interface** so other harnesses (Claude Code, OpenCode) can be
added.

Entry point: `M.setup(opts)` in `lua/conductor/init.lua`, which registers the
`:Conductor` user command with subcommands (`browse`, `browse_all`, `sessions`,
`here`, `panel`, `search`, `new`).

## Core Components

### Adapters (`lua/conductor/adapters/`)
- `interface.lua` — the adapter contract. Defines normalized event types
  (`agent_start`, `text_delta`, `tool_start`, `ui_request`, …), core
  `@class`es (`ConductorSession`, `ConductorInstanceHandle`), and the
  registry. Phases: (1) discovery/parse/resume, (2) `spawn()` managed headless
  instances emitting normalized events.
- `pi.lua`, `pi_fs.lua`, `pi_rpc.lua` — the pi implementation: filesystem
  discovery and the `pi --mode rpc` supervisor transport. `pi_rpc` exposes a
  generic `handle.request(command, callback)` (id-tagged, reply delivered on
  the main thread) and reports automatic compaction as notifications.
- `pi_commands.lua` — pi built-in slash commands for managed sessions
  (`/model`, `/thinking`, `/compact`, `/new`, `/name`, `/session`, `/fork`,
  `/clone`, `/export`, `/copy`, `/help`) mapped to RPC requests, plus
  `!cmd`/`!!cmd` shell shortcuts. `dispatch(instance, text)` returns
  `'handled' | 'rejected' | 'passthrough'`; `list_commands` caches pi's
  `get_commands` per instance (fetched at spawn). Wired as the optional adapter
  fields `dispatch_input` / `list_commands`.

### Session Discovery & Parsing
- `log_parser.lua` — parses pi session JSONL files into clean conversation logs
  + metadata (format per pi-coding-agent session-format docs). Metadata carries
  two in-file timestamps (`created` = session header, `last_activity` = newest
  entry) that survive a copy/move, unlike the file mtime.
- `threadwork.lua` — runs pure-Lua scans/parses on libuv's threadpool
  (`vim.uv.new_work`) so multi-MB JSONL reads don't block the UI. Worker runs in
  a fresh Lua state per call (no upvalues/globals).

### UI: Browser (`browser.lua`)
Persistent left panel listing sessions (cwd-scoped by default); selecting a
session renders its conversation in the main window. The list is editable,
oil.nvim-style: each line carries a hidden `/NNN ` id token (concealed) used to
map edits back to sessions. Zebra-striped rows + an extmark-painted selected-row
wash (not built-in `cursorline`). Project groups are folds.

### UI: Pickers
- `picker.lua` — **backend-neutral picker core**: listing, display formatting,
  async preview rendering, shared actions, and `highlight_markdown_preview`.
- `picker_fzf.lua` — fzf-lua frontend.
- `lua/telescope/_extensions/conductor.lua` — telescope frontend.

### UI: Highlights (`highlights.lua`)
- Shared `## You` header colour for rendered conversations (chat log, browser
  content pane, picker previews). `ConductorUserHeader` defaults to bold
  `#12c000` (`default = true`, so a user definition wins; re-defined on
  `ColorScheme`). `highlight_user_headers(bufnr)` puts a **line highlight**
  (`line_hl_group`, priority 4500) on every exact `## You` line, so it beats
  markdown renderers' heading line highlights (default priority 4096).

### UI: Search (`search.lua`)
Cross-session grep: indexes every session's *parsed* conversation text once
(off-thread via threadwork), live-filters as you type, then opens the match in
the browser and jumps/scrolls to the line.

### UI: Chat & Sidebar
- `chatlog.lua` — per-instance markdown-rendered chat view with collapsible
  tool-call entries and a persistent multi-line input bar (filetype
  `conductor_input`, `syntax=markdown`). Refused input stays in the bar;
  `set_input()` refills it (used by `/fork`). The input window's
  `statusline` comes from `statusline.lua`, refreshed on `ConductorUpdate`.
  `current_instance()` returns the instance shown in the (single, shared)
  chat shell; `open` calls `sidebar.reveal()` and `close` re-renders the
  sidebar so its active-row highlight follows the chat. When the chat is
  split off a sidebar left alone on its tab, `open` calls
  `sidebar.apply_width()` (the split would otherwise halve the sidebar).
- `statusline.lua` — session details (model, thinking level, context usage,
  status) for the input window, read from `b:conductor_instance_id` →
  `instance.info`. `render()` backs a plain `%{%...%}` statusline;
  `lua/lualine/extensions/conductor_input.lua` exposes the same text to
  lualine (which otherwise overwrites window-local statuslines). A restored
  (stopped) instance has no process to ask, so `supervisor.load_history`
  seeds still-empty fields from `log_parser.parse` meta (`model`, `thinking`,
  `context_tokens`; the file has no window size, so context shows tokens only
  until pi reports it). Live `refresh_info` replies overwrite them.
- `completion.lua` — `/` command and `@` file completion for the input bar:
  registers the `conductor.blink` source with blink.cmp at runtime (and
  restricts the `conductor_input` filetype to it unless the user configured
  that filetype, and adds it to blink's auto-brackets blocked filetypes),
  scans and caches each session folder's files (`rg --files`, else
  `git ls-files`) and ranks them per `@query` (`filter_files`),
  else falls back to `omnifunc` + a `TextChangedI` auto-trigger. Also
  `accept_if_open`/`close_if_open` so `<CR>`/`<C-c>`/`<C-k>` act on an open
  menu first.
- `blink.lua` — the blink.cmp source (enabled only in `conductor_input`).
- `sidebar.lua` — live sessions sidebar. Rows show only the color-coded
  status light (`ConductorLed*` groups) and the name (full width, `…` only
  when too long). Width: `sidebar.width` is a fraction of the editor width
  (default `0.2`, min 25 columns) or a column count, via `config.panel_width()` /
  `M.apply_width()`, re-applied on `VimResized`. `K` opens a details float
  beside the row (status, pid for terminal sessions, todo progress, changed
  files, full session file path, folder, full first prompt from
  `log_parser.scan_meta(...).first_user_text`); `K` again focuses it, moving
  off the row closes it. The session shown in the chat gets a
  background-only `ConductorSidebarActive` line highlight plus
  `ConductorSidebarActiveName` on the name; status-light extmarks use
  priority 4200 so their colour always wins. `M.reveal()` moves the sidebar
  cursor to that row without focusing it. Actions are `g`-prefixed like the
  browser's (`gp` prompt, `gn` new, `gc` cancel, `gx` kill, `gr` resume);
  `gd`/`ge` review/edit the session's changes (`review.lua`), `<CR>` enters the chat, `j`/`k` jump between
  session rows; the cursor is pinned to its session across re-renders.
  Push-updated via the `User ConductorUpdate` autocmd; external sessions are
  polled every 2 s while open.
- `review.lua` — `diff(cwd)` reviews a session folder's changes in
  diffview (a linked worktree compares against its merge-base with the main
  branch; the main checkout against `HEAD`); `edit(cwd, name)` opens the
  folder in a new tab with changed files in the quickfix list.
  `cached_count(cwd, on_change)` returns a cached changed-file count (nil
  while unknown) and refreshes it in the background.
- `supervisor.lua` — owns managed instances, tracks status, broadcasts changes
  via `User ConductorUpdate`. `refresh_info()` fills `instance.info` through
  the adapter's optional `fetch_info` (after spawn/restart, every finished
  turn, and model/thinking/compact/session-switch commands). `submit()` routes
  input through the adapter's
  `dispatch_input` before `prompt()`; `append`/`note`/`reset_log` helpers let
  commands write into the chat log.
- `persist.lua` — remembers the live sessions list across Neovim restarts in
  `stdpath('data')/conductor/live_sessions.json`. Saved on every
  `supervisor` broadcast (written only when the list changes), merged with
  entries owned by other running Neovims (owner = pid + `v:servername`,
  liveness probed by connecting to the server pipe). `restore()` (scheduled
  from `setup`) recreates sessions as `idle` instances with no process; the
  first prompt restarts the agent. `claimed_by()` refuses opening a session
  another running Neovim holds (spawn, restart, terminal resume).
- `notify.lua` — attention alerts and the unread marker. The supervisor's
  `transition(instance, status, kind)` calls `on_transition` for `done`
  (turn finished, no dialog), `blocked` (dialog / terminal prompt), `error`
  and `exited` (unexpected only; `remove()` clears the handle first). Sets
  `instance.unread` (not for `exited`) and raises `vim.notify` plus the
  optional `notifications.system` hook, unless the chat is on screen in the
  current tab with Neovim focused (`FocusGained`/`FocusLost`). `chatlog.open`,
  focus regain and `TabEnter` call `mark_read`; `agent_start`, a dialog answer
  and `terminal_prompt_end` clear it. `observe_externals` (called from
  `external.refresh_async`) alerts once per terminal session going
  `streaming` → `needs_input`, skipping conductor's own RPC children.
  `is_blocked` separates "needs answer" from a finished turn (sidebar light,
  statusline label).
- `ui_dialog.lua` — presents blocking agent `ui_request` dialogs via
  `vim.ui.select`/`vim.ui.input` and sends the response back.
- `help.lua` — floating keybinding cheatsheet (`g?`), rendered from buffer-local
  keymap `desc`s.

### External Sessions
- `external.lua` — discovers externally-running agents via presence files
  (`~/.pi/agent/conductor/presence/<pid>.json`) written by the bundled
  `pi-extension/conductor-presence.ts` extension.

### Config
- `config.lua` — defaults + `setup()`. Notable: `browser.width` and
  `sidebar.width` (both `0.2` = 20% of the editor, min 25 columns, or a
  column count; resolved by the shared `panel_width()`),
  terminal backend options, `chat.slash_completion`, `chat.file_completion`.

## Data Flow

1. `:Conductor <sub>` → `init.lua` dispatch.
2. Discovery: adapter (`pi_fs`) globs session files → `threadwork` parses
   off-thread → `ConductorSession[]`.
3. Preview/search: `log_parser` produces transcript text; pickers/search render
   markdown previews via `picker.highlight_markdown_preview`.
4. Managed run: `supervisor` spawns via adapter RPC → normalized events →
   `chatlog`/`sidebar`; `User ConductorUpdate` drives UI refresh.
5. Chat input: `chatlog` `<CR>` → `supervisor.submit` → adapter
   `dispatch_input` (built-in command → RPC request → system note; `!cmd` →
   `bash` request → tool entry) or passthrough → `handle.prompt`.

## Key Patterns

- **Adapter abstraction**: all harness-specific behavior lives behind
  `adapters/interface.lua`; normalized event vocabulary decouples UI from pi.
- **Off-main-thread work**: heavy globbing/parsing goes through
  `threadwork.lua` (libuv threadpool, isolated Lua state — no upvalues).
- **Event-driven UI**: `User ConductorUpdate` autocmd instead of polling.
- **Extmark-driven highlighting**: browser selection & zebra stripes use
  namespaced extmarks with explicit priorities rather than `cursorline`
  (which loses the priority tie against `line_hl_group` stripes).
- **`syntax` over `filetype` for previews**: set `vim.bo[buf].syntax =
  'markdown'` (not `filetype`) so Treesitter's FileType attach never fires —
  avoids "Keyboard interrupt" during buffer teardown on picker cancel.
- **Editable-list mapping via concealed id token**: list lines carry a hidden
  `/NNN ` token so oil.nvim-style edits map back to sessions.
- **Background-only line highlights**: a `line_hl_group` with a text colour
  paints over inline spans (e.g. the sidebar's `●` status colour). Keep line
  highlights background-only, put text colour on a separate span, and give
  must-keep spans a higher extmark priority. Exception: when *another*
  plugin's line highlight carries the text colour (markview headings), the
  only way to win is a line highlight with a higher priority. Between line
  highlights the higher priority replaces the other outright (no blending),
  so the `## You` header loses the renderer's heading background.
- **Copy/move-proof timestamps from session data**: recency display and sort
  read `created`/`last_activity` from *inside* the session log (ISO-8601 UTC
  strings, comparable lexicographically), falling back to the file mtime only
  when a session has no parseable timestamp — so copying/moving a session file
  (which resets mtime) no longer scrambles the displayed time or list order.

## Recent Changes
- 2026-12-09 **`## You` stays green under markview** (`bac9490`): markview's
  heading `line_hl_group` (priority 4096) overrode the inline
  `ConductorUserHeader` highlight once markview started rendering chat logs.
  `highlights.lua` now uses a line highlight at priority 4500;
  `user_header_highlight_spec` checks the priority and the on-screen
  attribute (`vim.fn.screenattr`) under a renderer-style line highlight.
  (Earlier December commits, from `41ca82b` back to the 2026-11-26 entry,
  are not summarised here yet.)
- 2026-11-26 **Notifications and unread sessions** (`notify.lua`): alerts on
  done / needs answer / error (exited off by default), unread marker with
  bold name and new `ConductorLedDone` / `ConductorLedBlocked` lights,
  `u` jumps to the next unread row, `notifications` config block.
  Headless spec `tests/notify_spec.lua`.
- 2026-11-18 **Sidebar redesign**: width defaults to 20% of the editor
  (fixes the sidebar growing to half the window after the chat was closed
  and reopened — the reopen split a full-width sidebar). Rows show only the
  status light and name; everything else (status, pid, todo, changes, paths,
  full first prompt) moved into the `K` details float. The session shown in
  the chat is highlighted (background + lighter name; the status light keeps
  its colour). Removed the now-unused `ConductorSidebarStatus` group.
  Headless specs in `tests/`.
- 2026-11-18 **Review and todo progress**: `d`/`e` on a sidebar row review
  or edit the session folder's changes (`review.lua`); todo progress comes
  from the presence file's `todo` field (shown in the `K` float).
- 2026-10-27 **Slash commands in managed sessions**: pi's built-in commands
  only work in its TUI, so `pi_commands.lua` intercepts them (and `!cmd`)
  and issues the matching RPC requests. pi's discovered commands are checked
  *before* the terminal-only refusal list (an extension registers `/llama`).
  Locally-run shell entries carry `local_command = true` so the agent's own
  `bash` `tool_end` events don't match them. `/` completion via a runtime
  blink.cmp source or native `omnifunc`; input bar filetype is now
  `conductor_input`.
- 2026-09-17 **Copy/move-proof session times**: the browser now reads
  `created` (session header timestamp) and `last_activity` (newest entry
  timestamp) from inside the session log instead of the file mtime, which a
  copy/move resets. `log_parser.scan_meta` (cheap listing path) tracks the max
  `"timestamp"` via a string match; `log_parser.parse` (content path) tracks it
  over decoded entries — both agree. `pi.list_sessions` propagates both onto
  `ConductorSession` and sorts by a `sort_time` = `iso_to_epoch(last_activity)`
  (stdlib `os.time`/`os.date`, threadpool-safe) with mtime fallback. Browser
  content header shows `created X · updated Y · N msg`; both labels fall back to
  `relative_time(mtime)` for files lacking the fields.
- 2026-02-13 Fixed browser fold leak: `M.foldexpr`/`M.foldtext` are window-local
  and inherited by splits spawned off the browser, so collapsed folds in other
  buffers (e.g. a C# file) rendered conductor's "(N sessions)" foldtext. Both
  now guard on `vim.bo.filetype == 'conductor'` and defer to Neovim defaults
  otherwise; the guard lives in the named functions so already-leaked windows
  self-heal on plugin reload.
- 2026-02-13 Browser **branch view** (list-based): forked sessions get a
  `▸⑂`/`▾⑂` disclosure badge in front of the name in the **list** (inline virt
  text, so the editable row text stays clean) driven by a cheap
  `scan_meta.forked` flag. `<Tab>` (`browser_list.toggle_branches`) expands a
  forked session's tips as nested, selectable child rows *in the list* — rows
  carry a concealed `~NNN` token (`parse_line` → 'branch', ignored by the `:w`
  diff), mapped via `state.branch_index`; moving the cursor onto one previews
  that tip in the content pane and scrolls to where it split from main (its
  diverging prompt, via `scroll_content_to`, focus-preserving), and `<CR>`
  opens+focuses it (`branch_target_at_cursor` returns session/leaf/jump-text and
  drives both). `<CR>` on a session row just opens
  its content (expanding is `<Tab>` only). Tips are **grouped by fork point**:
  the newest/main tip renders as the trunk (`(main)` tag), the rest sit under a
  `⑂ split after: <excerpt>` label (inert `~NNN` token) built from each leaf's
  `fork_id`/`fork_text` (nearest main-branch message the tip diverged from,
  computed in `log_parser.resolve_active_path`). Tip rows show only a `●`/`○`
  marker (no `⑂`; the badge is the parent's). Tips are parsed on demand
  (`branch_leaves_for`, mtime-cached). `gb`
  (`browser_content.switch_branch`) remains a `vim.ui.select` fallback in the
  content pane. `log_parser.parse(path, { target_leaf })` renders a chosen tip;
  the browser pins it via `state.branch_choice` (main-thread parse for
  non-newest tips; the async path still serves the newest). Content cache is
  branch-keyed (`cache.leaf`). (The content pane no longer lists branches
  inline — superseded by the list view.)
- 2026-02-13 `log_parser.parse` now walks the pi `parentId` DAG and renders only
  the **active branch** (newest-timestamp message leaf → root). Fixes forked
  sessions (rewind/edit appends sibling entries) that previously interleaved
  abandoned retry branches into the transcript and inflated `message_count`.
  Exposes `meta.branch_count` + `meta.leaves` (branch tips, newest first).
  Validated across 545 real sessions (28 forked, 0 errors). `scan_meta` (cheap
  listing path) now sets `meta.forked` via a string-matched shared-parentId
  test for the list badge — validated on 558 sessions: 0 false positives, 1
  false negative vs the DAG parser.
- 2026-02-12 Browser zebra stripes + extmark-painted selected-row wash; full
  id-prefix conceal (names at col 0); panel widened to 60 cols; search preview
  scroll-to/highlight; `highlight_markdown_preview` fixes Treesitter teardown
  interrupt on picker cancel.
