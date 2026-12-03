---`/` command and `@` file completion for the chat input bar.
---
---Uses blink.cmp when it is installed (one menu, no path/buffer noise: the
---input buffer has its own `conductor_input` filetype, restricted to the
---conductor source). Otherwise falls back to Neovim's built-in popup via
---`omnifunc`, opened automatically after a leading `/` or an `@`.
local M = {}

M.FILETYPE = 'conductor_input'

---Most file items offered for one `@` query.
local MAX_FILE_ITEMS = 200
---A cached file list older than this is served once more and refreshed.
local SCAN_MAX_AGE_MS = 30000

---@param bufnr integer
---@return ConductorInstance|nil
local function instance_for(bufnr)
  local ok, id = pcall(vim.api.nvim_buf_get_var, bufnr, 'conductor_instance_id')
  if not ok then
    return nil
  end
  return require('conductor.supervisor').instances[id]
end

---@return { slash_completion: boolean, file_completion: boolean }
local function chat_options()
  return require('conductor.config').options.chat
end

---The `/query` being typed: only on the first line, from column 0 to the
---cursor, with no whitespace yet (arguments are not completed).
---@param line string
---@param row integer 1-based cursor row
---@param col integer 0-based cursor byte column
---@return string|nil query text after the slash
function M.slash_query(line, row, col)
  if row ~= 1 then
    return nil
  end
  local before = line:sub(1, col)
  if before:sub(1, 2) == '//' then
    return nil
  end
  return before:match '^/(%S*)$'
end

---The `@query` being typed: an `@` at the start of the line or after
---whitespace (so `name@example.com` does not trigger), followed by the
---non-whitespace text up to the cursor. Any line of the input.
---@param line string
---@param col integer 0-based cursor byte column
---@return string|nil query text after the `@`
---@return integer|nil start 0-based byte column of the `@`
function M.file_query(line, col)
  local before = line:sub(1, col)
  local query = before:match '^@(%S*)$' or before:match '%s@(%S*)$'
  if not query then
    return nil
  end
  return query, col - #query - 1
end

---Completion items for the instance shown in `bufnr`. Calls back
---synchronously when the command list is cached.
---@param bufnr integer
---@param callback fun(items: ConductorCommandItem[])
function M.items(bufnr, callback)
  local instance = instance_for(bufnr)
  if not instance then
    callback {}
    return
  end
  local adapter = require('conductor.adapters.interface').get(instance.adapter)
  if not adapter.list_commands then
    callback {}
    return
  end
  adapter.list_commands(instance, callback)
end

---Synchronous variant: the cached list, or whatever is available right now.
---@param bufnr integer
---@return ConductorCommandItem[]
local function items_now(bufnr)
  local result = {}
  M.items(bufnr, function(items)
    result = items
  end)
  return result
end

---@class ConductorFileEntry
---@field path string relative to the session folder, forward slashes; folders end in `/`
---@field directory boolean

---Turn a scanner's file list into sorted entries, adding every parent
---folder once (so `@lua/` can be completed before a file is chosen).
---@param paths string[]
---@return ConductorFileEntry[]
function M.entries_from_paths(paths)
  local entries = {}
  local seen_directories = {}
  for _, raw in ipairs(paths) do
    local path = raw:gsub('\r', ''):gsub('\\', '/'):gsub('^%./', '')
    if path ~= '' then
      local directory = path:match '^(.*)/[^/]*$'
      while directory and directory ~= '' and not seen_directories[directory] do
        seen_directories[directory] = true
        entries[#entries + 1] = { path = directory .. '/', directory = true }
        directory = directory:match '^(.*)/[^/]*$'
      end
      entries[#entries + 1] = { path = path, directory = false }
    end
  end
  table.sort(entries, function(left, right)
    return left.path < right.path
  end)
  return entries
end

---@type table<string, { entries: ConductorFileEntry[]|nil, scanned_at: integer, scanning: boolean, waiters: fun(entries: ConductorFileEntry[])[] }>
local file_cache = {}

---Lists files honouring `.gitignore`: ripgrep, else git, else nothing.
---@return string[]|nil
local function scan_command()
  if vim.fn.executable 'rg' == 1 then
    return { 'rg', '--files', '--hidden', '--glob', '!.git' }
  end
  if vim.fn.executable 'git' == 1 then
    return { 'git', 'ls-files', '--cached', '--others', '--exclude-standard' }
  end
  return nil
end

---@param folder string
---@param entries ConductorFileEntry[]
local function finish_scan(folder, entries)
  local cached = file_cache[folder]
  cached.entries = entries
  cached.scanned_at = vim.uv.now()
  cached.scanning = false
  local waiters = cached.waiters
  cached.waiters = {}
  for _, waiter in ipairs(waiters) do
    waiter(entries)
  end
end

---@param folder string
local function start_scan(folder)
  local cached = file_cache[folder]
  local command = scan_command()
  if not command or vim.fn.isdirectory(folder) == 0 then
    finish_scan(folder, {})
    return
  end
  cached.scanning = true
  local started = pcall(vim.system, command, { cwd = folder, text = true }, function(result)
    local paths = vim.split(result.stdout or '', '\n', { trimempty = true })
    vim.schedule(function()
      finish_scan(folder, M.entries_from_paths(paths))
    end)
  end)
  if not started then
    finish_scan(folder, {})
  end
end

---Files under `folder`. Calls back synchronously when a list is cached
---(refreshing a stale one in the background), otherwise once the scan ends.
---@param folder string
---@param callback fun(entries: ConductorFileEntry[])
function M.files(folder, callback)
  local cached = file_cache[folder]
  if cached and cached.entries then
    callback(cached.entries)
    if not cached.scanning and vim.uv.now() - cached.scanned_at > SCAN_MAX_AGE_MS then
      start_scan(folder)
    end
    return
  end
  if not cached then
    cached = { scanned_at = 0, scanning = false, waiters = {} }
    file_cache[folder] = cached
  end
  cached.waiters[#cached.waiters + 1] = callback
  if not cached.scanning then
    start_scan(folder)
  end
end

---Forget cached file lists (all folders, or one).
---@param folder string|nil
function M.clear_file_cache(folder)
  if folder then
    file_cache[folder] = nil
  else
    file_cache = {}
  end
end

---The folder `@` paths are relative to: the session's working directory.
---@param bufnr integer
---@return string
function M.folder_for(bufnr)
  local instance = instance_for(bufnr)
  return instance and instance.cwd or vim.fn.getcwd()
end

---Whether every character of `wanted` appears in `text`, in order.
---@param text string
---@param wanted string
---@return boolean
local function is_subsequence(text, wanted)
  local position = 1
  for i = 1, #wanted do
    local found = text:find(wanted:sub(i, i), position, true)
    if not found then
      return false
    end
    position = found + 1
  end
  return true
end

---Entries matching `query`, best first. An empty query lists the top
---level. Otherwise, case-insensitively: path prefix, then file-name match,
---then anywhere in the path, then the characters in order; shorter paths
---first within a rank.
---@param entries ConductorFileEntry[]
---@param query string
---@param limit integer|nil
---@return ConductorFileEntry[]
function M.filter_files(entries, query, limit)
  limit = limit or MAX_FILE_ITEMS
  local wanted = query:lower()
  local ranked = {}
  for _, entry in ipairs(entries) do
    local path = entry.path:lower()
    local rank
    if wanted == '' then
      -- Top level only: no slash, or just a folder's trailing one.
      local slash = path:find('/', 1, true)
      rank = (not slash or slash == #path) and 0 or nil
    elseif path ~= wanted then
      local name = path:match '([^/]+)/?$' or path
      if vim.startswith(path, wanted) then
        rank = 0
      elseif name:find(wanted, 1, true) then
        rank = 1
      elseif path:find(wanted, 1, true) then
        rank = 2
      elseif is_subsequence(path, wanted) then
        rank = 3
      end
    end
    if rank then
      ranked[#ranked + 1] = { entry = entry, rank = rank }
    end
  end
  table.sort(ranked, function(left, right)
    if left.rank ~= right.rank then
      return left.rank < right.rank
    end
    if #left.entry.path ~= #right.entry.path then
      return #left.entry.path < #right.entry.path
    end
    return left.entry.path < right.entry.path
  end)
  local result = {}
  for i = 1, math.min(limit, #ranked) do
    result[i] = ranked[i].entry
  end
  return result
end

---Text that replaces the typed `@query`: `@path` plus a space after a file
---(a folder keeps the cursor inside it to continue). Paths with spaces are
---quoted, as pi does.
---@param entry ConductorFileEntry
---@return string
function M.file_insert_text(entry)
  local reference = entry.path:find(' ', 1, true) and ('@"' .. entry.path .. '"') or ('@' .. entry.path)
  return reference .. (entry.directory and '' or ' ')
end

---@param item ConductorCommandItem
---@return string
local function abbreviation(item)
  return '/' .. item.name .. (item.args and (' ' .. item.args) or '')
end

---`omnifunc` for the input buffer (`<C-x><C-o>`, and the native auto-trigger).
---@param findstart integer
---@param base string
---@return integer|table
function M.omnifunc(findstart, base)
  local bufnr = vim.api.nvim_get_current_buf()
  if findstart == 1 then
    local cursor = vim.api.nvim_win_get_cursor(0)
    local line = vim.api.nvim_get_current_line()
    if M.slash_query(line, cursor[1], cursor[2]) then
      return 0
    end
    if chat_options().file_completion then
      local query, start = M.file_query(line, cursor[2])
      if query then
        return start
      end
    end
    return -3 -- cancel silently
  end
  local matches = {}
  if base:sub(1, 1) == '@' then
    local entries = {}
    M.files(M.folder_for(bufnr), function(found)
      entries = found
    end)
    for _, entry in ipairs(M.filter_files(entries, base:sub(2))) do
      matches[#matches + 1] = {
        word = M.file_insert_text(entry),
        abbr = entry.path,
        menu = entry.directory and '[folder]' or '[file]',
      }
    end
    return matches
  end
  local wanted = base:sub(2)
  for _, item in ipairs(items_now(bufnr)) do
    if vim.startswith(item.name, wanted) then
      matches[#matches + 1] = {
        word = '/' .. item.name,
        abbr = abbreviation(item),
        menu = '[' .. item.source .. ']',
        info = item.description ~= '' and item.description or nil,
      }
    end
  end
  return matches
end

---Whether a conductor completion menu (blink or native) is open.
---@return boolean
local function menu_visible()
  local ok, blink = pcall(require, 'blink.cmp')
  if ok and package.loaded['blink.cmp'] and blink.is_menu_visible and blink.is_menu_visible() then
    return true
  end
  return vim.fn.pumvisible() == 1
end

---If a completion menu is open, accept the selected item and return true.
---Used by the input bar's `<CR>` so accepting never sends the prompt.
---@return boolean
function M.accept_if_open()
  local ok, blink = pcall(require, 'blink.cmp')
  if ok and package.loaded['blink.cmp'] and blink.is_menu_visible and blink.is_menu_visible() then
    blink.select_and_accept()
    return true
  end
  if vim.fn.pumvisible() == 1 then
    vim.api.nvim_feedkeys(vim.keycode '<C-y>', 'n', false)
    return true
  end
  return false
end

---If a completion menu is open, close it and return true.
---@return boolean
function M.close_if_open()
  if not menu_visible() then
    return false
  end
  local ok, blink = pcall(require, 'blink.cmp')
  if ok and package.loaded['blink.cmp'] and blink.is_menu_visible and blink.is_menu_visible() then
    blink.hide()
  end
  if vim.fn.pumvisible() == 1 then
    vim.api.nvim_feedkeys(vim.keycode '<C-e>', 'n', false)
  end
  return true
end

local blink_state = nil ---@type 'registered'|'unavailable'|nil

---blink.cmp appends `()` to Function/Method items on accept. Commands and
---paths are not calls: turn that off for the input filetype.
---@param config table blink.cmp.config
local function block_auto_brackets(config)
  pcall(function()
    local blocked = config.completion.accept.auto_brackets.blocked_filetypes
    if type(blocked) == 'table' and not vim.tbl_contains(blocked, M.FILETYPE) then
      blocked[#blocked + 1] = M.FILETYPE
    end
  end)
end

---Register the conductor source with blink.cmp once. Restricts the
---`conductor_input` filetype to that source unless the user configured it.
---@return boolean registered
local function register_blink()
  if blink_state then
    return blink_state == 'registered'
  end
  blink_state = 'unavailable'
  local ok, blink = pcall(require, 'blink.cmp')
  if not ok or type(blink.add_source_provider) ~= 'function' then
    return false
  end
  local config_ok, config = pcall(require, 'blink.cmp.config')
  if not config_ok or type(config.sources) ~= 'table' then
    return false
  end
  local registered = pcall(function()
    if config.sources.providers.conductor == nil then
      blink.add_source_provider('conductor', { name = 'Conductor', module = 'conductor.blink' })
    end
    if config.sources.per_filetype[M.FILETYPE] == nil then
      config.sources.per_filetype[M.FILETYPE] = { 'conductor' }
    end
  end)
  if registered then
    blink_state = 'registered'
    block_auto_brackets(config)
  end
  return registered
end

---Open the native popup when the cursor is still inside a `/` command or
---`@` path being typed in `bufnr`, the input is in insert mode, and no
---popup is open.
---@param bufnr integer
---@return boolean
local function can_open_native(bufnr)
  return vim.api.nvim_get_current_buf() == bufnr and vim.fn.mode() == 'i' and vim.fn.pumvisible() == 0
end

---Open the native popup after a leading `/` while there is still something
---to complete (an exact, non-prefix match does not reopen it after
---accepting), or after an `@` once the file list is available.
---@param bufnr integer
local function native_auto_trigger(bufnr)
  if not can_open_native(bufnr) then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_get_current_line()
  local options = chat_options()
  local query = options.slash_completion and M.slash_query(line, cursor[1], cursor[2])
  if query then
    for _, item in ipairs(items_now(bufnr)) do
      if vim.startswith(item.name, query) and item.name ~= query then
        vim.api.nvim_feedkeys(vim.keycode '<C-x><C-o>', 'n', false)
        return
      end
    end
    return
  end
  local file_query = options.file_completion and M.file_query(line, cursor[2])
  if not file_query then
    return
  end
  local synchronous = true
  M.files(M.folder_for(bufnr), function(entries)
    if not synchronous then
      -- The scan finished later: only open if the user is still on an `@`.
      if not can_open_native(bufnr) then
        return
      end
      local now = vim.api.nvim_win_get_cursor(0)
      file_query = M.file_query(vim.api.nvim_get_current_line(), now[2])
      if not file_query then
        return
      end
    end
    if #M.filter_files(entries, file_query, 1) > 0 then
      vim.api.nvim_feedkeys(vim.keycode '<C-x><C-o>', 'n', false)
    end
  end)
  synchronous = false
end

---Set up completion on a chat input buffer.
---@param bufnr integer
function M.attach(bufnr)
  vim.bo[bufnr].omnifunc = "v:lua.require'conductor.completion'.omnifunc"
  local options = chat_options()
  if not options.slash_completion and not options.file_completion then
    return
  end
  if options.file_completion then
    -- Warm the file list so the first `@` opens at once.
    M.files(M.folder_for(bufnr), function() end)
  end
  if register_blink() then
    return
  end
  -- No blink: native popup. `popup` (info float) needs a recent Neovim.
  if not pcall(function()
    vim.bo[bufnr].completeopt = 'menuone,noinsert,popup'
  end) then
    pcall(function()
      vim.bo[bufnr].completeopt = 'menuone,noinsert'
    end)
  end
  vim.api.nvim_create_autocmd('TextChangedI', {
    buffer = bufnr,
    callback = function()
      native_auto_trigger(bufnr)
    end,
  })
end

return M
