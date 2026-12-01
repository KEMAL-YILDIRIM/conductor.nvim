-- Shared highlights for rendered conversation buffers (chat log, browser
-- content pane, picker/search previews).
local M = {}

local namespace = vim.api.nvim_create_namespace 'conductor_user_header'

---The exact line every renderer writes above a user message.
M.USER_HEADER = '## You'

local FALLBACK_GREEN = 0x98c379

---Define `ConductorUserHeader`: bold green taken from the theme's
---`DiagnosticOk` foreground, falling back to a fixed green. `default = true`
---so a user-defined group wins.
function M.define()
  local ok = vim.api.nvim_get_hl(0, { name = 'DiagnosticOk', link = false })
  local green = type(ok.fg) == 'number' and ok.fg or FALLBACK_GREEN
  vim.api.nvim_set_hl(0, 'ConductorUserHeader', { fg = green, bold = true, default = true })
end

local initialized = false

---Define the group once and re-define it on every colour scheme change.
local function ensure_defined()
  if initialized then
    return
  end
  initialized = true
  M.define()
  vim.api.nvim_create_autocmd('ColorScheme', {
    group = vim.api.nvim_create_augroup('ConductorUserHeaderHl', { clear = true }),
    callback = M.define,
  })
end

---Paint every `## You` line in `bufnr` green. Priority 200 sits above the
---Treesitter / syntax markdown heading colours (priority 100 or lower).
---@param bufnr integer
function M.highlight_user_headers(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  ensure_defined()
  vim.api.nvim_buf_clear_namespace(bufnr, namespace, 0, -1)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  for index, line in ipairs(lines) do
    if line == M.USER_HEADER then
      vim.api.nvim_buf_set_extmark(bufnr, namespace, index - 1, 0, {
        end_col = #line,
        hl_group = 'ConductorUserHeader',
        priority = 200,
      })
    end
  end
end

---@return integer
function M.namespace()
  return namespace
end

return M
