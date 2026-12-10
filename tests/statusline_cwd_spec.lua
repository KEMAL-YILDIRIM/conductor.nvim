-- Headless checks that the input bar's statusline leaves out the session
-- folder, which the chat log window's statusline shows.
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

-- 1. Input buffer of a session with a folder: details and status, no folder.
local instance = { id = 901, status = 'idle', cwd = 'D:/Projects/demo', info = { model = 'opus' }, log = {}, partial = '' }
input_buffer(instance)
local rendered = statusline.render()
check(rendered:find('D:/Projects/demo', 1, true) == nil, 'render() leaves out the folder')
check(rendered:find('opus', 1, true) ~= nil, 'render() still includes the model')
check(rendered:find('idle', 1, true) ~= nil, 'render() still includes the status')

-- 2. lualine extension shows no folder, focused or not.
local function all_text(sections)
  local parts = {}
  for _, name in ipairs { 'lualine_a', 'lualine_b', 'lualine_c', 'lualine_x', 'lualine_y', 'lualine_z' } do
    parts[#parts + 1] = section_text(sections[name] or {})
  end
  return table.concat(parts, ' ')
end
check(all_text(extension.sections):find('D:/Projects/demo', 1, true) == nil, 'extension: no folder in active sections')
check(all_text(extension.inactive_sections):find('D:/Projects/demo', 1, true) == nil, 'extension: no folder in inactive sections')
check(all_text(extension.inactive_sections):find('idle', 1, true) ~= nil, 'extension: status in inactive sections')

-- 3. Chat log buffer (no instance id) still shows its session folder.
local log_buf = vim.api.nvim_create_buf(false, true)
vim.b[log_buf].conductor_cwd = 'D:/Projects/demo'
vim.api.nvim_set_current_buf(log_buf)
check(statusline.render():find('D:/Projects/demo', 1, true) ~= nil, 'log window: render() shows the folder')

if failures > 0 then
  print(failures .. ' failure(s)')
  os.exit(1)
end
print 'all passed'
