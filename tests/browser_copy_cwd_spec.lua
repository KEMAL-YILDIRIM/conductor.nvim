-- Headless checks for `gy` in the session browser: copy the folder of the
-- session (or project header) under the cursor in the list, and of the shown
-- session in the content pane. Run from the repository root:
--   nvim -u NONE -l tests/browser_copy_cwd_spec.lua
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

-- In-memory clipboard: headless Neovim has no clipboard provider.
local clipboard = { lines = { '' }, regtype = 'v' }
vim.g.clipboard = {
  name = 'test',
  copy = {
    ['+'] = function(lines, regtype)
      clipboard = { lines = lines, regtype = regtype }
    end,
    ['*'] = function(lines, regtype)
      clipboard = { lines = lines, regtype = regtype }
    end,
  },
  paste = {
    ['+'] = function()
      return { clipboard.lines, clipboard.regtype }
    end,
    ['*'] = function()
      return { clipboard.lines, clipboard.regtype }
    end,
  },
}

local notes = {}
vim.notify = function(message, level)
  notes[#notes + 1] = { message = message, level = level }
end

local function reset()
  vim.fn.setreg('+', 'before')
  vim.fn.setreg('"', 'before')
  notes = {}
end

local function copied(path)
  return vim.fn.getreg '+' == path and vim.fn.getreg '"' == path
end

local alpha = 'D:/Projects/alpha'
local beta = 'D:/Projects/beta'
local sessions = {
  { path = 'D:/nowhere/one.jsonl', name = 'alpha-session', cwd = alpha, mtime = 2 },
  { path = 'D:/nowhere/two.jsonl', name = 'beta-session', cwd = beta, mtime = 1 },
}
local adapter = {
  name = 'fake',
  parse_log = function(path)
    for _, session in ipairs(sessions) do
      if session.path == path then
        return { cwd = session.cwd, message_count = 0 }, {}
      end
    end
    return { message_count = 0 }, {}
  end,
}
local picker = require 'conductor.picker'
picker.list_async = function(_, callback)
  callback(sessions, adapter)
end

require('conductor').setup { sidebar = { persist = false } }
local browser = require 'conductor.browser'
browser.open { cwd = false }

local list_win = vim.api.nvim_get_current_win()
local list_buf = vim.api.nvim_win_get_buf(list_win)

---Call the buffer-local normal-mode `gy` mapping of `bufnr`.
---@return boolean mapped
local function press_gy(bufnr)
  return vim.api.nvim_buf_call(bufnr, function()
    local mapping = vim.fn.maparg('gy', 'n', false, true)
    if not mapping.callback or mapping.buffer ~= 1 then
      return false
    end
    mapping.callback()
    return true
  end)
end

---Row of the first list line containing `text`.
local function row_of(text)
  for index, line in ipairs(vim.api.nvim_buf_get_lines(list_buf, 0, -1, false)) do
    if line:find(text, 1, true) then
      return index
    end
  end
end

-- 1. Session row: copies that session's folder.
local beta_row = row_of 'beta-session'
check(beta_row ~= nil, 'list: row for beta-session')
if beta_row then
  vim.api.nvim_win_set_cursor(list_win, { beta_row, 0 })
  reset()
  check(press_gy(list_buf), 'list: gy is mapped')
  check(copied(beta), 'list: session folder copied to + and "')
  check(#notes == 1 and notes[1].level == vim.log.levels.INFO, 'list: reports what was copied')
end

-- 2. Project header row: copies the header's folder.
local header_row
for index, line in ipairs(vim.api.nvim_buf_get_lines(list_buf, 0, -1, false)) do
  if line:match '^%S' and line:find('alpha', 1, true) then
    header_row = index
  end
end
check(header_row ~= nil, 'list: header row for alpha')
if header_row then
  vim.api.nvim_win_set_cursor(list_win, { header_row, 0 })
  reset()
  press_gy(list_buf)
  check(copied(alpha), 'list: header folder copied')
end

-- 3. Blank row: warns, registers untouched.
local blank_row
for index, line in ipairs(vim.api.nvim_buf_get_lines(list_buf, 0, -1, false)) do
  if line:match '^%s*$' then
    blank_row = index
    break
  end
end
if blank_row then
  vim.api.nvim_win_set_cursor(list_win, { blank_row, 0 })
  reset()
  press_gy(list_buf)
  check(vim.fn.getreg '+' == 'before' and #notes == 1 and notes[1].level == vim.log.levels.WARN, 'list: blank row warns and copies nothing')
end

-- 4. Content pane: copies the folder of the shown session.
local alpha_row = row_of 'alpha-session'
check(alpha_row ~= nil, 'list: row for alpha-session')
if alpha_row then
  vim.api.nvim_win_set_cursor(list_win, { alpha_row, 0 })
  vim.api.nvim_buf_call(list_buf, function()
    vim.fn.maparg('<CR>', 'n', false, true).callback()
  end)
  local content_buf = vim.fn.bufnr 'conductor://browser'
  check(content_buf > 0, 'content: buffer exists')
  reset()
  check(content_buf > 0 and press_gy(content_buf), 'content: gy is mapped')
  check(copied(alpha), 'content: shown session folder copied')
end

if failures > 0 then
  print(failures .. ' failure(s)')
  os.exit(1)
end
print 'all passed'
