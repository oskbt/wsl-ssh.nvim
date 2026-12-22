local M = {}

function M.check()
  local health, ssh = vim.health, require('wsl-ssh')
  health.start('wsl-ssh')
  if vim.fn.has('win32') == 0 then
    return health.info('Not on Windows: this plugin does nothing.')
  end
  if vim.fn.has('nvim-0.13') == 0 then
    return health.error('Nvim 0.13 or later is required.')
  end
  if vim.fn.executable('wsl.exe') == 0 then
    return health.error('wsl.exe was not found.', { 'Install WSL: `wsl --install`' })
  end
  local function succeeds(script)
    local out = vim.system(ssh.wsl({ 'sh', '-c', script })):wait(30000)
    return out.code == 0
  end
  local command = ssh.config().command
  if succeeds('command -v ' .. command:match('^%S+')) then
    health.ok(('`%s` was found in WSL.'):format(command))
  else
    health.error(('`%s` was not found in WSL.'):format(command), { 'Install the OpenSSH client in WSL.' })
  end
  if succeeds(ssh.HAS_RELAY_SH) then
    health.ok('A relay program (python3, socat, or nc with -U) was found in WSL.')
  else
    health.error('No relay program was found in WSL.', { 'Install python3, socat, or an nc that has the option -U, in WSL.' })
  end
end

return M
