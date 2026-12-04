-- Headless checks that the input bar's statusline shows the session folder.
-- Run from the repository root:
--   nvim -u NONE -l tests/statusline_cwd_spec.lua
-- Exits non-zero on failure.
package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
for name in pairs(package.loaded) do
  if name:match '^conductor' or name:match '^lualine' then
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

local supervisor = require 'conductor.supervisor'
local statusline = require 'conductor.statusline'
local extension = dofile './lua/lualine/extensions/conductor_input.lua'

local function input_buffer(instance)
  supervisor.instances[instance.id] = instance
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.b[bufnr].conductor_instance_id = instance.id
  vim.api.nvim_set_current_buf(bufnr)
  return bufnr
end

-- Component functions of a lualine section, called in the current buffer.
local function section_text(section)
  local parts = {}
  for _, component in ipairs(section) do
    if type(component) == 'function' then
      parts[#parts + 1] = component()
    end
  end
  return table.concat(parts, ' ')
end

-- 1. Input buffer of a session with a folder: the plain statusline shows it.
local instance = { id = 901, status = 'idle', cwd = 'D:/Projects/demo', info = { model = 'opus' }, log = {}, partial = '' }
input_buffer(instance)
check(statusline.cwd() == 'D:/Projects/demo', 'cwd() returns the session folder')
local rendered = statusline.render()
check(rendered:find('D:/Projects/demo', 1, true) ~= nil, 'render() includes the folder')
check(rendered:find('idle', 1, true) ~= nil, 'render() still includes the status')

-- 2. lualine extension shows the folder whether the window is focused or not.
check(section_text(extension.sections.lualine_x):find('D:/Projects/demo', 1, true) ~= nil, 'extension: folder in active sections')
check(section_text(extension.inactive_sections.lualine_x):find('D:/Projects/demo', 1, true) ~= nil, 'extension: folder in inactive sections')

-- 3. `%` in a path is escaped so it renders literally.
local percent = { id = 902, status = 'idle', cwd = 'D:/100%done', info = {}, log = {}, partial = '' }
input_buffer(percent)
check(statusline.render():find('D:/100%%done', 1, true) ~= nil, 'render() escapes % in the folder')
check(section_text(extension.sections.lualine_x) == 'D:/100%%done', 'extension escapes % in the folder')

-- 4. No folder known: nothing dangling, status still shown.
local unknown = { id = 903, status = 'idle', info = {}, log = {}, partial = '' }
input_buffer(unknown)
check(statusline.cwd() == '', 'cwd() is empty without a folder')
check(statusline.render():find('·%* idle', 1, true) == nil, 'render() shows no folder separator without a folder')

-- 5. Not a session buffer: empty folder.
vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(false, true))
check(statusline.cwd() == '', 'cwd() is empty outside a session buffer')

if failures > 0 then
  print(failures .. ' failure(s)')
  os.exit(1)
end
print 'all passed'
