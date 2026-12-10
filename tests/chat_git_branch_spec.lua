-- Headless checks that the chat log window's statusline shows the git branch
-- of the session folder. Uses throwaway git repositories under tempname().
-- Run from the repository root:
--   nvim -u NONE -l tests/chat_git_branch_spec.lua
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

local function run(command, cwd)
  local result = vim.system(command, { cwd = cwd, text = true }):wait(10000)
  assert(result.code == 0, table.concat(command, ' ') .. ': ' .. (result.stderr or ''))
  return vim.trim(result.stdout or '')
end

local root = vim.fn.tempname()
local repo = root .. '/repo'
local detached = root .. '/detached'
local plain = root .. '/plain'
for _, folder in ipairs { repo, detached, plain } do
  vim.fn.mkdir(folder, 'p')
end
run({ 'git', 'init', '-q', '-b', 'feature/demo' }, repo)
run({ 'git', 'init', '-q', '-b', 'main' }, detached)
run({ 'git', '-c', 'user.name=test', '-c', 'user.email=test@example.com', 'commit', '-q', '--allow-empty', '-m', 'first' }, detached)
local hash = run({ 'git', 'rev-parse', '--short', 'HEAD' }, detached)
run({ 'git', 'checkout', '-q', '--detach' }, detached)

local review = require 'conductor.review'
review.cached_count = function()
  return nil
end

-- 1. Branch lookup.
check(review.branch(repo) == 'feature/demo', 'branch(): branch name')
check(review.branch(detached) == hash, 'branch(): short hash on a detached HEAD')
check(review.branch(plain) == nil, 'branch(): nil outside a git repository')

-- 2. Cached lookup runs in the background and reports the change.
local changed = false
check(review.cached_branch(repo, function()
  changed = true
end) == nil, 'cached_branch(): nil until looked up')
vim.wait(10000, function()
  return changed
end)
check(changed, 'cached_branch(): on_change runs once the branch is known')
check(review.cached_branch(repo) == 'feature/demo', 'cached_branch(): returns the cached branch')
check(review.cached_branch(nil) == nil, 'cached_branch(): nil without a folder')

-- 3. Chat log statusline shows the folder and its branch.
review.clear_cache()
local supervisor = require 'conductor.supervisor'
local function instance(id, cwd)
  local value = { id = id, name = 'chat-' .. id, adapter = 'pi', status = 'idle', cwd = cwd, handle = {}, log = {}, partial = '', info = {} }
  supervisor.instances[id] = value
  return value
end
require('conductor').setup { sidebar = { persist = false } }
local chatlog = require 'conductor.chatlog'
local statusline = require 'conductor.statusline'
-- Count redraw requests instead of redrawing: a redraw in `nvim -l` after
-- earlier output intermittently segfaults Neovim 0.12 (also on unchanged
-- code), so the spec checks `render()` output directly.
local refreshes = 0
statusline.refresh = function()
  refreshes = refreshes + 1
end

local in_repo = instance(1, repo)
chatlog.open(in_repo)
local log_buf = in_repo.chat_bufnr
vim.wait(10000, function()
  return vim.b[log_buf].conductor_git_branch ~= nil
end)
check(vim.b[log_buf].conductor_git_branch == 'feature/demo', 'chat: b:conductor_git_branch set')
check(refreshes > 0, 'chat: statusline refreshed once the branch is known')
local rendered = vim.api.nvim_buf_call(log_buf, statusline.render)
check(rendered:find(repo, 1, true) ~= nil, 'chat: statusline shows the folder')
check(rendered:find('branch%* feature/demo', 1, true) ~= nil, 'chat: statusline shows the branch')

-- 4. Folder outside git: folder only, no branch label.
local outside = instance(2, plain)
chatlog.open(outside)
vim.wait(500, function()
  return false
end)
check(vim.b[outside.chat_bufnr].conductor_git_branch == nil, 'no repo: no b:conductor_git_branch')
rendered = vim.api.nvim_buf_call(outside.chat_bufnr, statusline.render)
check(rendered:find(plain, 1, true) ~= nil and rendered:find('branch', 1, true) == nil, 'no repo: folder only')

-- 5. `%` in a branch name is escaped.
vim.b[log_buf].conductor_git_branch = '100%done'
rendered = vim.api.nvim_buf_call(log_buf, statusline.render)
check(rendered:find('100%%done', 1, true) ~= nil, 'branch: % escaped')

vim.fn.delete(root, 'rf')

if failures > 0 then
  print(failures .. ' failure(s)')
  os.exit(1)
end
print 'all passed'
