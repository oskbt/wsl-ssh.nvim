if vim.g.loaded_wsl_ssh or vim.fn.has('win32') == 0 or vim.fn.has('nvim-0.13') == 0 then
  return
end
vim.g.loaded_wsl_ssh = true
require('wsl-ssh').install()
