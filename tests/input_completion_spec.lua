-- Headless checks for the input bar's `@` file completion and the blink
-- auto-brackets opt-out. Run from the repository root:
--   nvim -u NONE -l tests/input_completion_spec.lua
-- Stubs blink.cmp. Exits non-zero on failure.
package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
for name in pairs(package.loaded) do
  if name:match '^conductor' or name:match '^blink' then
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

local function paths_of(entries)
  local paths = {}
  for i, entry in ipairs(entries) do
    paths[i] = entry.path
  end
  return paths
end

-- Fake blink.cmp: registration only needs these fields.
local blink_config = {
  sources = { providers = {}, per_filetype = {} },
  completion = { accept = { auto_brackets = { blocked_filetypes = { 'markdown' } } } },
}
package.loaded['blink.cmp'] = {
  add_source_provider = function(name, provider)
    blink_config.sources.providers[name] = provider
  end,
  is_menu_visible = function()
    return false
  end,
}
package.loaded['blink.cmp.config'] = blink_config

local config = require 'conductor.config'
config.setup { sidebar = { persist = false } }
local completion = require 'conductor.completion'

-- file_query: where an `@` reference starts ---------------------------------
do
  local query, start = completion.file_query('@lua/con', 8)
  check(query == 'lua/con' and start == 0, '`@` at the start of the line is a file query')
  query, start = completion.file_query('read @src', 9)
  check(query == 'src' and start == 5, '`@` after a space is a file query starting at the `@`')
  query, start = completion.file_query('look @', 6)
  check(query == '' and start == 5, 'a bare `@` is an empty file query')
  check(completion.file_query('mail me@example.com', 19) == nil, 'an `@` inside a word (e-mail) is not a file query')
  check(completion.file_query('@lua/con and more', 17) == nil, 'text after the reference ends the query')
  query = completion.file_query('@lua/con and more', 4)
  check(query == 'lua', 'the query stops at the cursor')
end

-- entries_from_paths: normalising scanner output -----------------------------
do
  local entries = completion.entries_from_paths { 'lua\\conductor\\init.lua\r', './README.md', 'lua/conductor/blink.lua', '' }
  local paths = paths_of(entries)
  check(
    vim.deep_equal(paths, { 'README.md', 'lua/', 'lua/conductor/', 'lua/conductor/blink.lua', 'lua/conductor/init.lua' }),
    'backslashes, `./` and carriage returns are normalised and parent folders added once: ' .. table.concat(paths, ', ')
  )
  check(entries[2].directory == true and entries[1].directory == false, 'folders are flagged as directories')
end

-- filter_files: ranking -----------------------------------------------------
do
  local entries = completion.entries_from_paths {
    'README.md',
    'lua/conductor/chatlog.lua',
    'lua/conductor/completion.lua',
    'tests/chat_view_spec.lua',
    'doc/conductor.txt',
  }
  local top = paths_of(completion.filter_files(entries, ''))
  check(vim.deep_equal(top, { 'doc/', 'lua/', 'tests/', 'README.md' }), 'an empty query lists only the top level: ' .. table.concat(top, ', '))

  local prefix = paths_of(completion.filter_files(entries, 'lua/conductor/c'))
  check(
    vim.deep_equal(prefix, { 'lua/conductor/chatlog.lua', 'lua/conductor/completion.lua' }),
    'a typed path prefix matches files under it: ' .. table.concat(prefix, ', ')
  )

  local folder = paths_of(completion.filter_files(entries, 'lua/'))
  check(folder[1] == 'lua/conductor/' and not vim.tbl_contains(folder, 'lua/'), 'a folder query lists its contents, not the folder itself')

  local by_name = paths_of(completion.filter_files(entries, 'chat'))
  check(
    by_name[1] == 'tests/chat_view_spec.lua' and by_name[2] == 'lua/conductor/chatlog.lua',
    'a file-name match ranks shorter paths first: ' .. table.concat(by_name, ', ')
  )

  local fuzzy = paths_of(completion.filter_files(entries, 'CMPL'))
  check(vim.deep_equal(fuzzy, { 'lua/conductor/completion.lua' }), 'characters in order match case-insensitively')

  check(#completion.filter_files(entries, 'zzz') == 0, 'no match gives no items')
  check(#completion.filter_files(entries, 'lua', 1) == 1, 'the limit caps the result')
end

-- file_insert_text ----------------------------------------------------------
do
  check(completion.file_insert_text { path = 'lua/init.lua', directory = false } == '@lua/init.lua ', 'a file inserts `@path ` with a space')
  check(completion.file_insert_text { path = 'lua/', directory = true } == '@lua/', 'a folder inserts `@folder/` with no space')
  check(completion.file_insert_text { path = 'my docs/a.md', directory = false } == '@"my docs/a.md" ', 'a path with a space is quoted')
end

-- files: real scan of a folder ----------------------------------------------
local folder = vim.fn.tempname()
vim.fn.mkdir(folder .. '/sub', 'p')
vim.fn.writefile({ 'x' }, folder .. '/alpha.txt')
vim.fn.writefile({ 'x' }, folder .. '/sub/beta.lua')
do
  local scanned
  local synchronous = true
  completion.files(folder, function(entries)
    scanned = entries
  end)
  synchronous = scanned ~= nil
  vim.wait(5000, function()
    return scanned ~= nil
  end)
  check(not synchronous, 'the first scan of a folder is asynchronous')
  local paths = scanned and paths_of(scanned) or {}
  check(vim.deep_equal(paths, { 'alpha.txt', 'sub/', 'sub/beta.lua' }), 'the scan lists files and folders: ' .. table.concat(paths, ', '))

  local cached
  completion.files(folder, function(entries)
    cached = entries
  end)
  check(cached == scanned, 'a second request is served synchronously from the cache')
end

-- Wire a buffer to a fake instance whose session folder is the temp folder.
local supervisor = require 'conductor.supervisor'
supervisor.instances['spec'] = { id = 'spec', adapter = 'pi', cwd = folder, log = {}, partial = '' }
local bufnr = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_var(bufnr, 'conductor_instance_id', 'spec')
vim.api.nvim_set_current_buf(bufnr)

-- attach: blink registration turns off auto-brackets ------------------------
do
  completion.attach(bufnr)
  local blocked = blink_config.completion.accept.auto_brackets.blocked_filetypes
  check(vim.tbl_contains(blocked, completion.FILETYPE), 'the input filetype is added to blink auto-brackets blocked filetypes')
  check(vim.tbl_contains(blocked, 'markdown'), 'existing blocked filetypes are kept')
  check(blink_config.sources.providers.conductor ~= nil, 'the conductor source is registered with blink')
  completion.attach(bufnr)
  local count = 0
  for _, filetype in ipairs(blocked) do
    if filetype == completion.FILETYPE then
      count = count + 1
    end
  end
  check(count == 1, 'attaching twice does not duplicate the blocked filetype')
end

-- blink source --------------------------------------------------------------
do
  local source = require('conductor.blink').new()
  check(vim.tbl_contains(source:get_trigger_characters(), '@'), '`@` is a blink trigger character')

  local response
  source:get_completions({ line = 'see @sub', cursor = { 1, 8 }, bufnr = bufnr }, function(result)
    response = result
  end)
  local items = response and response.items or {}
  check(#items == 2 and items[1].label == 'sub/' and items[2].label == 'sub/beta.lua', 'blink offers the matching folder and file')
  local edit = items[2] and items[2].textEdit
  check(
    edit and edit.newText == '@sub/beta.lua ' and edit.range.start.character == 4 and edit.range['end'].character == 8,
    'the blink item replaces from the `@` to the cursor'
  )
  check(items[1] and items[1].kind == 19 and items[2].kind == 17, 'folders and files use blink Folder/File kinds (no auto-brackets)')
  check(response and response.is_incomplete_forward == true, 'file results are re-requested as the query grows')

  response = nil
  source:get_completions({ line = 'mail me@sub', cursor = { 1, 11 }, bufnr = bufnr }, function(result)
    response = result
  end)
  check(response and #response.items == 0, 'blink offers nothing for an `@` inside a word')

  config.options.chat.file_completion = false
  response = nil
  source:get_completions({ line = '@sub', cursor = { 1, 4 }, bufnr = bufnr }, function(result)
    response = result
  end)
  check(response and #response.items == 0, '`chat.file_completion = false` disables file items')
  config.options.chat.file_completion = true
end

-- native omnifunc -----------------------------------------------------------
do
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'look @sub' })
  vim.api.nvim_win_set_cursor(0, { 1, 9 })
  check(completion.omnifunc(1, '') == 5, 'omnifunc starts the completion at the `@`')
  local words = {}
  for _, match in ipairs(completion.omnifunc(0, '@sub')) do
    words[#words + 1] = match.word
  end
  check(vim.deep_equal(words, { '@sub/', '@sub/beta.lua ' }), 'omnifunc offers `@` paths: ' .. table.concat(words, ', '))

  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'me@sub' })
  vim.api.nvim_win_set_cursor(0, { 1, 6 })
  check(completion.omnifunc(1, '') == -3, 'omnifunc cancels for an `@` inside a word')
end

vim.fn.delete(folder, 'rf')
print(failures == 0 and 'all passed' or (failures .. ' failed'))
os.exit(failures == 0 and 0 or 1)
