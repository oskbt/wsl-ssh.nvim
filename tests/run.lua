-- Run on Windows with WSL, from the repository: nvim --clean --headless -l tests/run.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, 'S').source:sub(2))))
vim.opt.runtimepath:prepend(root)
local W = require('wsl-ssh')
local eq = function(got, want)
  assert(vim.deep_equal(got, want), vim.inspect(got) .. '\n~=\n' .. vim.inspect(want))
end

-- Arguments
local plan = W.plan({ '-T', '-o', 'BatchMode=yes', '-o', 'ControlPath=C:/x', '-o', 'ControlPersist=10m',
  '-L', '//./pipe/nvim-ssh.h.01:/tmp/r/nvim.sock', '-p', '22', '--', 'h', 'sh', '-o', 'ControlPath=kept' })
eq(plan.pipe, [[\\.\pipe\nvim-ssh.h.01]])
eq(plan.sock, '/tmp/nvim-ssh.h.01')
eq(plan.args, { '-o', 'ControlMaster=no', '-o', 'ControlPath=none', '-T', '-o', 'BatchMode=yes',
  '-L', '/tmp/nvim-ssh.h.01:/tmp/r/nvim.sock', '-p', '22', '--', 'h', 'sh', '-o', 'ControlPath=kept' })
eq(W.plan({ '-O', 'cancel', '-L', '//./pipe/a:/b', '--', 'h' }).cancel, true)

-- A session, with tests/fake_ssh.py as ssh
local function wsl(script)
  local out = vim.system(W.wsl({ 'sh', '-c', script }), { text = true }):wait(30000)
  return vim.trim(out.stdout)
end
local function wslpath(p)
  return (vim.fs.normalize(p):gsub('^(%a):', function(d) return '/mnt/' .. d:lower() end))
end
local dir = '/tmp/wsl-ssh-test-' .. vim.fn.getpid()
vim.g.wsl_ssh = { command = ("python3 '%s/tests/fake_ssh.py' '%s' %s"):format(wslpath(root), wslpath(vim.v.progpath), dir) }
local config = vim.fn.tempname()
vim.env.XDG_CONFIG_HOME = config
vim.fn.mkdir(config .. '/nvim', 'p')
-- CRLF line ends become LF in *.vim, and only there.
vim.fn.writefile({ 'let g:x = "日本語"\r', 'let g:y = "\r"\r' }, config .. '/nvim/init.vim')
vim.fn.writefile({ 'a\r' }, config .. '/nvim/a.txt')
vim.fn.writefile({ 'kept\r' }, config .. '/nvim/init.vim.crlf')
vim.fn.confirm = function() return 1 end
vim.cmd('source ' .. vim.fn.fnameescape(root .. '/plugin/wsl-ssh.lua'))

-- A Nvim without UI that carries a tunnel. Its end is checked below, as it takes a while.
local idle_name = 'wsl-ssh-idle.' .. vim.fn.getpid()
local idle_exit ---@type integer?
wsl('mkdir -p ' .. dir)
vim.system({ vim.v.progpath, '--clean', '--headless', '--cmd', 'set rtp^=' .. vim.fn.fnameescape(root), '+lua ' .. ([[
  vim.g.wsl_ssh = { idle_timeout = 5, command = %q }
  require('wsl-ssh').system({ 'wsl.exe', '-L', '//./pipe/%s:/x', '--', 'h' })
]]):format(("python3 '%s/tests/flood.py' sink %s/idle"):format(wslpath(root), dir), idle_name):gsub('\n%s*', ' ') }, {},
  function(out) idle_exit = out.code end)
eq(wsl('for _ in $(seq 100); do test -S /tmp/' .. idle_name .. ' && echo ready && break; sleep 0.1; done'), 'ready')
local idle_client = assert(vim.uv.new_pipe())
local idle_connected
idle_client:connect([[\\.\pipe\]] .. idle_name, function(err) idle_connected = err or true end)
vim.wait(5000, function() return idle_connected ~= nil end)
eq(idle_connected, true)
local idle_start = vim.uv.now()

-- ssh fails when the tunnel starts: the pipe is not left behind
local ok, failed = pcall(require('vim.net._ssh').connect, 'ssh://me@refused')
assert(not ok or not failed)
assert(vim.fn.execute('messages'):find('Connection refused'), vim.fn.execute('messages'))
eq(vim.wait(5000, function() return vim.fn.glob([[\\.\pipe\nvim-ssh.refused.*]]) == '' end), true)

local addr, teardown = require('vim.net._ssh').connect('ssh://me@fakehost:2222')
assert(addr and teardown, vim.fn.execute('messages'))
local copied = dir .. '/config/nvim-remote'
eq((wsl('od -An -c ' .. copied .. '/a.txt'):gsub('%s+', ' ')), 'a \\r \\n')
eq(wsl("tr '\\r' R <" .. copied .. '/init.vim'), 'let g:x = "日本語"\nlet g:y = "R"')
eq(wsl('ls ' .. copied), 'a.txt\ninit.vim\ninit.vim.crlf')
eq(wsl('test -S /tmp/' .. vim.fs.basename(addr) .. ' && echo socket'), 'socket')

local a = vim.fn.sockconnect('pipe', addr, { rpc = true })
local b = vim.fn.sockconnect('pipe', addr, { rpc = true })
local big = ('あ'):rep(1500000)
eq(vim.rpcrequest(a, 'nvim_exec_lua', 'return ...', { big }) == big, true)
eq(vim.rpcrequest(b, 'nvim_eval', '1 + 1'), 2)
vim.fn.chanclose(a)
eq(vim.rpcrequest(b, 'nvim_eval', '2 + 2'), 4)

-- The remote Nvim exits: the connection closes
vim.rpcnotify(b, 'nvim_command', 'qa!')
eq(vim.wait(10000, function() return vim.tbl_isempty(vim.api.nvim_get_chan_info(b)) end), true)

teardown()
eq(pcall(vim.fn.sockconnect, 'pipe', addr, { rpc = true }), false)
-- Nothing is left running in WSL. ([.] keeps pgrep from finding its own shell.)
local left
for _ = 1, 20 do
  left = wsl("pgrep -af 'fake_ssh[.]py .*" .. dir .. "'")
  if left == '' then break end
  vim.wait(250)
end
eq(left, '')
eq(wsl('ls /tmp/' .. vim.fs.basename(addr) .. ' 2>/dev/null'), '')

-- The end of a connection loses nothing, in either direction
local SIZE = 8 * 1024 * 1024
local function flood(mode, label)
  local name = ('wsl-ssh-%s.%d'):format(label or mode, vim.fn.getpid())
  vim.g.wsl_ssh = { command = ("python3 '%s/tests/flood.py' %s %s/%s"):format(wslpath(root), mode, dir, mode) }
  local ready = false
  local job = W.system({ 'wsl.exe', '-L', '//./pipe/' .. name .. ':/x', '--', 'h' }, {
    stdout = function(_, data) ready = ready or data ~= nil end,
  })
  eq(vim.wait(10000, function() return ready end), true)
  local pipe = assert(vim.uv.new_pipe())
  local connected
  pipe:connect([[\\.\pipe\]] .. name, function(err) connected = err or true end)
  vim.wait(5000, function() return connected ~= nil end)
  eq(connected, true)
  return pipe, job, name
end

local function relays(of)
  return wsl("pgrep -f '/tmp/" .. of:gsub('^wsl', '[w]sl') .. "$'")
end

-- A client leaves while the remote does not read what it has sent. Checked below, as it takes a while.
local stuck_pipe, stuck_job, stuck_name = flood('hang', 'stuck')
stuck_pipe:write(('z'):rep(SIZE))
vim.wait(1000)
assert(relays(stuck_name) ~= '')
stuck_pipe:close()
local stuck_start = vim.uv.now()

local pipe, job, name = flood('flood')
vim.wait(1500) -- The other end is done before the first byte is read here.
local got, eof = 0, false
pipe:read_start(function(_, data)
  got, eof = got + #(data or ''), data == nil
end)
eq(vim.wait(10000, function() return eof end), true)
eq(got, SIZE)
pipe:close()
job:wait(5000)
wsl('rm -f /tmp/' .. name)

pipe, job, name = flood('sink')
pipe:write(('z'):rep(SIZE), function() pipe:close() end)
eq(job:wait(10000).code, 0)
eq(wsl('cat ' .. dir .. '/sink'), tostring(SIZE))
wsl('rm -f /tmp/' .. name)

-- A client leaves a remote that does not react: the relay ends all the same
pipe, job, name = flood('hang')
eq(vim.wait(5000, function() return relays(name) ~= '' end), true)
pipe:close()
eq(vim.wait(10000, function() return relays(name) == '' end), true)
job:kill('sigkill')
wsl('rm -f /tmp/' .. name)

-- Stays while the tunnel is in use, exits when it no longer is
vim.wait(math.max(0, 12000 - (vim.uv.now() - idle_start)), function() return idle_exit ~= nil end)
eq(idle_exit, nil)
idle_client:close()
eq(vim.wait(20000, function() return idle_exit ~= nil end), true)
eq(idle_exit, 0)
wsl('rm -f /tmp/' .. idle_name)

eq(vim.wait(math.max(0, 40000 - (vim.uv.now() - stuck_start)), function() return relays(stuck_name) == '' end), true)
stuck_job:kill('sigkill')
wsl('rm -f /tmp/' .. stuck_name)

wsl('rm -rf ' .. dir)
vim.fn.delete(config, 'rf')
print('ok\n')
