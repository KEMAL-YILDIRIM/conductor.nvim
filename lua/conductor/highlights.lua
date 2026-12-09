-- Shared highlights for rendered conversation buffers (chat log, browser
-- content pane, picker/search previews).
local M = {}

local namespace = vim.api.nvim_create_namespace 'conductor_user_header'

---The exact line every renderer writes above a user message.
M.USER_HEADER = '## You'

---Default `## You` header colour, the same in every theme.
M.DEFAULT_GREEN = 0x12c000

---Define `ConductorUserHeader` as bold `#12c000`. `default = true` so a
---user-defined group wins.
function M.define()
  vim.api.nvim_set_hl(0, 'ConductorUserHeader', { fg = M.DEFAULT_GREEN, bold = true, default = true })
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

---Paint every `## You` line in `bufnr` green. A line highlight, not an inline
---one: markdown renderers (e.g. markview.nvim) colour heading lines with a
---`line_hl_group` at the default priority 4096, and a line highlight's text
---colour overrides inline highlights at any priority. Between line highlights
---the higher priority wins, so 4500 outranks them (and Treesitter's <= 100).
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
        line_hl_group = 'ConductorUserHeader',
        priority = 4500,
      })
    end
  end
end

---Announce that conductor rewrote a rendered conversation buffer, as
---`User ConductorContentChanged` with `data = { buf = bufnr }`. Rewrites often
---happen while another window is current, where `TextChanged` does not fire,
---so markdown renderers (e.g. markview.nvim) can listen for this to redraw.
---@param bufnr integer
function M.content_changed(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.api.nvim_exec_autocmds('User', { pattern = 'ConductorContentChanged', modeline = false, data = { buf = bufnr } })
end

---@return integer
function M.namespace()
  return namespace
end

return M
