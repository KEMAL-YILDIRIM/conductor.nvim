# CLAUDE.md

## Project Overview

`conductor.nvim` — a pure-Lua Neovim plugin to manage AI agent conversations
(sessions) from the editor: discover session logs, preview parsed transcripts,
resume/spawn agents, and render live streaming chat. Currently targets the
**pi coding agent** behind an adapter interface (Claude Code / OpenCode
planned). See `CODEBASE_MAP.md` for the component map.

## Common Commands

- **Format**: `stylua lua/` (config in `.stylua.toml`)
- **Try it in Neovim**: `:Conductor browse` (cwd sessions), `browse_all`,
  `sessions`, `here`, `panel`, `search`, `new`
- No build step (Lua plugin).
- **Tests** (headless, run from the repository root):
  `nvim -u NONE -l tests/<name>_spec.lua` — `sidebar_width_details_spec`,
  `todo_progress_spec`, `review_spec`, `notify_spec`, `chat_view_spec`,
  `sidebar_resume_spec`, `cancel_indicator_spec`,
  `user_header_highlight_spec`, `chat_cursor_restore_spec`,
  `turn_error_spec`, `input_completion_spec`, `sidebar_watch_spec`,
  `statusline_cwd_spec`, `copy_cwd_spec`, `browser_copy_cwd_spec`, `chat_git_branch_spec`. Each exits
  non-zero on failure.

## Architecture Notes

- Entry: `lua/conductor/init.lua` → `M.setup(opts)` registers `:Conductor`.
- Harness-specific code lives behind `lua/conductor/adapters/interface.lua`
  (normalized event vocabulary; pi impl in `pi*.lua`).
- Heavy scans/parses run off-thread via `threadwork.lua` (libuv threadpool,
  isolated Lua state — no upvalues/globals in worker fns).
- UI refresh is event-driven via the `User ConductorUpdate` autocmd.
- Backend-neutral picker core in `picker.lua`; telescope/fzf-lua are thin
  frontends.

## Behavioral Patterns

See [~/.claude/patterns/_global.md](~/.claude/patterns/_global.md) for global
patterns that apply to all projects.

## Session Learnings
<!-- Learnings captured by /learn command -->

### 2026-12-10
- **A redraw in `nvim -u NONE -l` can segfault Neovim 0.12.6.** After earlier
  `print` output, `redraw` / `redrawstatus!` with a chat open crashed
  intermittently, before any statusline Lua ran, and on unchanged `main` code
  too. Specs stub `statusline.refresh` (count calls) and check
  `statusline.render()` output instead of redrawing. When tracing a crash,
  write to a file and `flush()`: piped stderr can lose the last lines.

### 2026-11-18
- **`winfixwidth` does not stop a window from being split.** Closing the
  chat left the sidebar alone on its tab (full width); reopening the chat ran
  `rightbelow vsplit` on it and halved it. Re-apply the width after the split
  (`sidebar.apply_width()`); `wincmd =` / `VimResized` were not the cause.
- **A `line_hl_group` text colour overrides inline highlights.** The active
  row's `fg` repainted the `●` status light. Keep line highlights
  background-only, colour the name with a separate span, and give the status
  light a higher extmark priority (4200 > default 4096).
- **Headless tests run at 80 columns.** Fractional widths then hit the
  24-column minimum, which once truncated session names to nothing — set
  `vim.o.columns` explicitly. Fake instances passed to `chatlog.open` need
  `log = {}` and `partial = ''`.
- **`nvim_win_set_cursor` on a non-current window does not fire
  `CursorMoved`,** so `sidebar.reveal()` does not trip the sidebar's cursor
  handler (which closes the details float).
- **`grep -c` exits 1 when it counts zero matches** — not a failure when
  checking that a test prints no `FAIL` lines.

### 2026-09-17
- **Displayed "session time" was the file mtime, which a copy/move resets.**
  Copying session files between project dirs (a *copy*, not a move — originals
  stayed) stamped every copy at copy-time, scrambling the browser's order even
  though the header `cwd` was correctly rewritten. The durable fix is to read
  timestamps from *inside* the log: `type:"session"` header `timestamp` =
  created; the newest entry `timestamp` = last-activity. Both are ISO-8601 UTC,
  so a lexicographic string max = chronological max (no parsing needed to track
  the latest). `scan_meta` matches `"timestamp":"..."` per line (cheap, no
  decode); `parse` tracks it over decoded entries — keep the two in sync so the
  listing and content pane agree.
- **`iso_to_epoch` for sorting must use only stdlib.** `pi.list_sessions` runs
  in a threadpool worker (no `vim.fn`), so ISO→epoch conversion uses
  `os.time{...}` + a local-offset correction
  (`os.difftime(os.time(os.date'!*t'), os.time(os.date'*t'))`). Sort by a
  precomputed `sort_time` (= `iso_to_epoch(last_activity)` with mtime fallback),
  not by mixing ISO strings and epoch integers.
- **`stylua lua/` reformats the whole tree because the repo predates its own
  `.stylua.toml`.** The config is `column_width = 160`, but committed code was
  formatted narrower, so a blanket run collapses many unrelated multi-line calls
  and re-indents the over-indented `do` block in `log_parser.parse` pass 2 —
  huge diff churn unrelated to the change. For a focused change: hand-format
  additions to match (2-space, ≤160 col) and do **not** run `stylua lua/`.
  Reformatting the whole tree is a separate housekeeping task.
- **Headless verification must bypass the user's loaded plugin.** `nvim
  --headless -c luafile` still sources the user config, which `require`s the
  *installed* conductor into `package.loaded` at startup; a later `require`
  returns that cached copy and ignores a `package.path` prepend, so edits under
  test look like they had no effect. Use `nvim --headless -u NONE`, prepend
  `./lua/?.lua;./lua/?/init.lua`, and clear `package.loaded['conductor.*']`
  before requiring. Also: `nvim.exe` is a Windows binary — pass it Windows-style
  paths for `luafile` (a Git-Bash `/tmp/...` path won't resolve; write the
  scratch script inside the worktree instead).

### 2026-02-13
- **pi sessions are a `parentId` DAG, not a linear log.** Rewind/edit/retry
  appends a *sibling* entry at a shared `parentId`, so a file can hold several
  conversation tips ("branches"). Real data: 28 of 545 local sessions fork
  (up to 9 tips). Abandoned branches stay in the file. The live conversation is
  the message **leaf with the newest timestamp**; walk its `parentId` chain to
  the root to get the render path. `log_parser.parse` does this in two passes
  (decode all → resolve active path → render on-path only).
- **Collapse metadata hops when detecting leaves.** pi threads `session_info`
  (rename), `model_change`, etc. into the `parentId` chain *between* two
  messages. Naive "message with no message child = leaf" then counts an interior
  message as a false branch tip (inflated 63 vs true 28 forks). Resolve each
  message's *nearest message ancestor* by walking up through non-message
  entries. Only real string `parentId`s link the DAG (JSON null / missing =
  root / metadata).
- **Browser branch switch renders a chosen tip on the main thread.** The
  content cache (`state.entry_cache`) is keyed by path **and** `leaf`
  (`cache.leaf == state.branch_choice[path]`), so switching branches misses the
  cache and re-parses. The newest tip stays on the async (threadwork) path;
  only a *pinned* non-newest tip does a synchronous `parse_log(path,
  { target_leaf })` — fine because it's a deliberate, rare `gb` action. Choosing
  the newest tip clears the override (`branch_choice[path] = nil`) so the async
  path resumes serving it.
- **`switch_branch` is forward-declared.** It's referenced by
  `ensure_content_buf`'s keymap (defined early) but calls `show_session`
  (defined late), so declare `local switch_branch` before `ensure_content_buf`
  and later assign `function switch_branch() ... end` (no `local`) to fill the
  upvalue — avoids the def-order cycle.
- **Window-local `foldexpr`/`foldtext` leak via split inheritance.** The browser
  sets them on its list window; new windows split off it (content pane, or any
  later `:split`) *copy* these window-local options. A C# file opened in such a
  window then shows conductor's `(N sessions)` foldtext (its ft config overrides
  `foldmethod`/`foldexpr` but not `foldtext`). Fix: guard both functions on
  `vim.bo.filetype == 'conductor'` and defer to Neovim defaults otherwise
  (`foldexpr` → `'0'`, `foldtext` → `vim.fn.foldtext()`). Because leaked windows
  reference the functions **by name** (`v:lua.require'...'.foldtext()`), guarding
  the function itself self-heals every already-leaked window on plugin reload —
  no need to track them down.
- **Investigate against real data before designing.** pi's session schema stores
  a per-message `parentId` (a DAG), but only ~5% of local sessions actually
  fork; a 3-file sample looked purely linear. Scanning the *full* store
  (`~/.config/ai/pi/agent/sessions`, 545 files) surfaced the 28 real forks and
  the exact fan-out semantics — don't conclude "feature has no data" from a tiny
  sample.

### 2026-02-12
- **Preview buffers: use `syntax`, not `filetype`.** Set
  `vim.bo[buf].syntax = 'markdown'` for picker/search previews. Using
  `filetype = 'markdown'` triggers the FileType autocmd → Treesitter attaches;
  on picker cancel (`<C-c>` sets `got_int`), telescope's `nvim_buf_delete` runs
  the highlighter `destroy()` via `nvim_buf_call`, which raises "Keyboard
  interrupt". `syntax=` fires the Syntax autocmd instead, so no TS highlighter
  exists to tear down. Shared helper: `picker.highlight_markdown_preview`.
- **Browser selection is an extmark, not `cursorline`.** `line_hl_group` zebra
  stripes win the priority tie against built-in CursorLine and hide it on
  striped rows. The selected row is painted by a high-priority
  (`priority = 200`) extmark in a dedicated `conductor_browser_cursor`
  namespace, redrawn on every `CursorMoved` (no debounce, so selection never
  lags). `cursorline` is left `false`.
- **Highlights track the theme.** `ensure_highlights()` derives stripe +
  selected-row colors from `Normal` bg (luminance-based nudge / cyan blend),
  uses `default = true` so user groups win, and re-runs on `ColorScheme`.
- **Editable list rows keep 2 structural leading spaces** required by the
  `^%s` header/session test in `parse_line`/foldexpr; the whole `  /NNN `
  prefix is concealed so names render at column 0 and row fills span
  edge-to-edge.

### 2026-12-09
- **Between two `line_hl_group`s the higher priority wins outright**: the
  winner's attributes replace the loser's (no background blending), and the
  creation order does not matter. A `line_hl_group`'s text colour beats an
  inline `hl_group` at any priority. markview.nvim's heading styles use a
  line highlight at the default priority 4096, so `## You` is a line
  highlight at 4500.
- **`vim.fn.screenattr(row, col)` checks what the screen actually shows** in
  headless specs: compare the attribute with and without a competing
  extmark (`redraw!` first) — see `user_header_highlight_spec`.
- **`stylua` is not on PATH**; use Mason's
  `~/AppData/Local/nvim-data/mason/packages/stylua/stylua.exe`.
  `stylua --check lua tests` already fails on `main` in files unrelated to a
  change, so check only the touched files.
