---blink.cmp source for `/` commands and `@` file references in the chat input
---bar. Registered at runtime by `conductor.completion` (no user config
---needed); enabled only in the `conductor_input` filetype.
local completion = require 'conductor.completion'

local source = {}

function source.new()
  return setmetatable({}, { __index = source })
end

function source:enabled()
  return vim.bo.filetype == completion.FILETYPE
end

function source:get_trigger_characters()
  return { '/', '@' }
end

---@type table<string, integer>
local KIND_BY_SOURCE = { builtin = 3, prompt = 15, skill = 9, extension = 2 } -- Function, Snippet, Module, Method
local KIND_FILE, KIND_FOLDER = 17, 19

local EMPTY = { is_incomplete_forward = false, is_incomplete_backward = false, items = {} }

---@param context table blink.cmp.Context
---@param row integer
---@param col integer
---@param callback fun(response: table)
local function command_completions(context, row, col, callback)
  completion.items(context.bufnr, function(commands)
    local items = {}
    for _, command in ipairs(commands) do
      local text = '/' .. command.name
      items[#items + 1] = {
        label = text,
        -- `/` is not a keyword character: blink fuzzy-matches the bare name.
        filterText = command.name,
        kind = KIND_BY_SOURCE[command.source] or 2,
        labelDetails = { detail = command.args and (' ' .. command.args) or nil, description = command.source },
        documentation = command.description ~= '' and command.description or nil,
        textEdit = {
          newText = text,
          range = { start = { line = row - 1, character = 0 }, ['end'] = { line = row - 1, character = col } },
        },
      }
    end
    callback { is_incomplete_forward = false, is_incomplete_backward = false, items = items }
  end)
end

---Paths are ranked here against the whole `@query` (blink only sees the
---last keyword, e.g. `chat` in `@lua/chat`), so ask again on every keystroke.
---@param context table blink.cmp.Context
---@param query string
---@param start integer 0-based column of the `@`
---@param row integer
---@param col integer
---@param callback fun(response: table)
local function file_completions(context, query, start, row, col, callback)
  completion.files(completion.folder_for(context.bufnr), function(entries)
    local items = {}
    for _, entry in ipairs(completion.filter_files(entries, query)) do
      items[#items + 1] = {
        label = entry.path,
        filterText = entry.path,
        -- Keep the ranking from `filter_files` when blink scores ties.
        sortText = string.format('%05d', #items),
        kind = entry.directory and KIND_FOLDER or KIND_FILE,
        textEdit = {
          newText = completion.file_insert_text(entry),
          range = { start = { line = row - 1, character = start }, ['end'] = { line = row - 1, character = col } },
        },
      }
    end
    callback { is_incomplete_forward = true, is_incomplete_backward = true, items = items }
  end)
end

function source:get_completions(context, callback)
  local row, col = context.cursor[1], context.cursor[2]
  local options = require('conductor.config').options.chat
  if options.slash_completion and completion.slash_query(context.line, row, col) then
    command_completions(context, row, col, callback)
    return
  end
  if options.file_completion then
    local query, start = completion.file_query(context.line, col)
    if query then
      file_completions(context, query, start, row, col, callback)
      return
    end
  end
  callback(EMPTY)
end

return source
