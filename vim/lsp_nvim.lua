local function is_runnable(bin)
  if vim.fn.executable(bin) ~= 1 then
    return false
  end
  local path = vim.fn.exepath(bin)
  local f = path ~= '' and io.open(path, 'r') or nil
  if not f then
    return true
  end
  local first = f:read('*l') or ''
  f:close()
  local env_bin = first:match('^#!%s*/usr/bin/env%s+(%S+)')
  if env_bin then
    return vim.fn.executable(env_bin) == 1
  end
  local abs_bin = first:match('^#!%s*(/%S+)')
  if abs_bin then
    return vim.fn.executable(abs_bin) == 1
  end
  return true
end

local servers = {
  { 'clangd', 'clangd' },
  { 'pyright', 'pyright-langserver' },
  { 'ts_ls', 'typescript-language-server' },
  { 'rust_analyzer', 'rust-analyzer' },
  { 'gopls', 'gopls' },
  { 'lua_ls', 'lua-language-server' },
  { 'bashls', 'bash-language-server' },
  { 'marksman', 'marksman' },
  { 'texlab', 'texlab' },
}

for _, entry in ipairs(servers) do
  local server, bin = entry[1], entry[2]
  if is_runnable(bin) and vim.lsp.config[server] ~= nil then
    vim.lsp.enable(server)
  end
end

vim.diagnostic.config({
  virtual_text = true,
  severity_sort = true,
})

local group = vim.api.nvim_create_augroup('rc_nvim_lsp', { clear = true })
vim.api.nvim_create_autocmd('LspAttach', {
  group = group,
  callback = function(ev)
    local client = vim.lsp.get_client_by_id(ev.data.client_id)
    if client and client:supports_method('textDocument/completion') then
      vim.lsp.completion.enable(true, client.id, ev.buf, { autotrigger = true })
    end

    local opts = { buffer = ev.buf, silent = true }
    vim.keymap.set('n', 'gd', vim.lsp.buf.definition, opts)
    vim.keymap.set('n', '<Leader>]', vim.lsp.buf.definition, opts)
    vim.keymap.set('n', '<Leader>[', vim.lsp.buf.references, opts)
    vim.keymap.set('n', '<Leader>i', vim.lsp.buf.hover, opts)
    vim.keymap.set('n', '<Leader>r', vim.lsp.buf.rename, opts)
    vim.keymap.set('n', "<Leader>'", vim.lsp.buf.code_action, opts)
    vim.keymap.set('n', '[d', function()
      vim.diagnostic.jump({ count = -1, float = true })
    end, opts)
    vim.keymap.set('n', ']d', function()
      vim.diagnostic.jump({ count = 1, float = true })
    end, opts)
  end,
})
