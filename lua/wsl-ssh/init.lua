--- Makes `:connect ssh://…` work on Windows by running the ssh of WSL.
---
--- Nvim's remote-ssh module (vim.net._ssh) is loaded with an environment of its own, in which:
---   - `ssh` commands run as `wsl.exe … ssh`,
---   - the local end of the tunnel is a named pipe. Nvim on Windows cannot open the Unix socket that
---     ssh listens on inside WSL, so this module serves the pipe and relays each connection.
--- Nothing outside that module is changed.

local uv = vim.uv
local M = {}

local MODULE = 'vim.net._ssh'
local PIPE_DIR = '//./pipe'
--- First word of the ssh commands that the module builds. system() below looks for it.
local SSH = 'wsl.exe'
--- Milliseconds that a relay gets to end after its client has left.
local LINGER = 2000
--- Milliseconds without progress after which a relay counts as stuck.
local STALL = 5000
--- Stop reading from one side while the other has this many bytes unsent.
local HIGH_WATER = 1024 * 1024

--- Connects stdin/stdout to the Unix socket $1, with whatever WSL has. The nc of OpenBSD needs -N to
--- pass on the end of stdin; others do so anyway, and do not know -N.
local RELAY_SH = [=[
if command -v python3 >/dev/null; then exec python3 -c "$WSL_SSH_RELAY" "$1"
elif command -v socat >/dev/null; then exec socat - "UNIX-CONNECT:$1"
fi
case $(nc -h 2>&1) in *[[:space:]]-N[[:space:]]*) exec nc -N -U "$1" ;; esac
exec nc -U "$1"]=]

--- Succeeds if WSL has what RELAY_SH needs. Some versions of nc have no -U.
M.HAS_RELAY_SH = 'command -v python3 || command -v socat || nc -h 2>&1 | grep -e -U'

local RELAY_PY = [[
import os, socket, sys, threading
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
def up():
    while True:
        d = os.read(0, 65536)
        if not d:
            break
        s.sendall(d)
    s.shutdown(socket.SHUT_WR)
threading.Thread(target=up, daemon=True).start()
while True:
    d = s.recv(65536)
    if not d:
        break
    while d:
        d = d[os.write(1, d):]
os._exit(0)
]]

---@class wsl-ssh.Config
---@field distro? string WSL distribution. Default: the default one.
---@field command string Shell command that runs ssh in WSL.
---@field idle_timeout integer Seconds until a local Nvim that only carries an unused tunnel exits.

---@return wsl-ssh.Config
function M.config()
  return vim.tbl_extend('force', { command = 'ssh', idle_timeout = 60 }, vim.g.wsl_ssh or {})
end

--- Command line that runs `argv` in WSL.
---@param argv string[]
---@return string[]
function M.wsl(argv)
  local cmd = { 'wsl.exe' }
  local distro = M.config().distro
  if distro then
    vim.list_extend(cmd, { '-d', distro })
  end
  return vim.list_extend(vim.list_extend(cmd, { '--cd', '~', '-e' }), argv)
end

--- Environment that passes `vars` through wsl.exe, which does not pass every argument verbatim.
---@param vars table<string,string>
---@return table<string,string>
local function wslenv(vars)
  local names = vim.tbl_keys(vars)
  if (vim.env.WSLENV or '') ~= '' then
    table.insert(names, 1, vim.env.WSLENV)
  end
  return vim.tbl_extend('force', vars, { WSLENV = table.concat(names, ':') })
end

---@param s string
---@return string
local function sh_quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

--- Command with which Nvim's remote-ssh module unpacks the config on the remote host, in $d.
local UNPACK = 'tar -xzf - -C "$d"'
--- Vimscript with CRLF line ends, common on Windows, fails on other systems. Lua does not mind them.
--- For any POSIX sh and sed. No single quotes: the whole script is in single quotes.
local FIX_EOL = table.concat({
  [[ && cr=$(printf "\r") && find "$d" -type f -name "*.vim" | while IFS= read -r f; do]],
  [[t=$(mktemp "$f.XXXXXX") && sed "s/$cr\$//" "$f" >"$t" && mv -f "$t" "$f" || exit 1; done]],
}, ' ')

--- Adds FIX_EOL to `script`, if it unpacks the config.
---@param script string
---@return string
function M.fix_eol(script)
  local _, e = script:find(UNPACK, 1, true)
  return e and script:sub(1, e) .. FIX_EOL .. script:sub(e + 1) or script
end

---@class wsl-ssh.Plan
---@field args string[] Arguments for ssh in WSL.
---@field pipe? string Named pipe to serve.
---@field sock? string Unix socket in WSL that the pipe leads to.
---@field cancel? boolean The forward is to be stopped (`ssh -O cancel`).

--- Adapts the arguments of an ssh command. Multiplexing is turned off: its master would outlive the
--- wsl.exe that started it.
---@param args string[]
---@return wsl-ssh.Plan
function M.plan(args)
  local plan = { args = { '-o', 'ControlMaster=no', '-o', 'ControlPath=none' } }
  local i = 1
  while i <= #args do
    local a, value = args[i], args[i + 1]
    if a == '--' then
      vim.list_extend(plan.args, args, i)
      break
    elseif a == '-o' and value:match('^Control%a+=') then
      i = i + 1
    elseif a == '-O' then
      plan.cancel = value == 'cancel'
      i = i + 1
    elseif a == '-L' and vim.startswith(value, PIPE_DIR .. '/') then
      -- "//./pipe/{name}:{remote socket}"
      local name, remote = value:sub(#PIPE_DIR + 2):match('^([^:]+):(.+)$')
      plan.pipe = [[\\.\pipe\]] .. name
      plan.sock = '/tmp/' .. name
      vim.list_extend(plan.args, { '-L', plan.sock .. ':' .. remote })
      i = i + 1
    else
      table.insert(plan.args, a)
    end
    i = i + 1
  end
  return plan
end

---@class wsl-ssh.Server
---@field pipe uv.uv_pipe_t
---@field active integer Open connections.
---@field close fun()

local servers = {} ---@type table<string, wsl-ssh.Server>

--- Copies `from` to `to` until `from` ends or `to` fails.
---@param from uv.uv_pipe_t
---@param to uv.uv_pipe_t
---@param on_end fun(failed: boolean) `failed`: `to` failed. Else it may have unsent data still.
---@param timer? uv.uv_timer_t With it, the end of `from` is noticed even while `to` is stuck.
local function pump(from, to, on_end, timer)
  local paused, ended = false, false
  local read ---@type fun()
  local function finish(failed)
    if not ended then
      ended = true
      if not from:is_closing() then
        from:read_stop()
      end
      if timer and not timer:is_closing() then
        timer:stop()
      end
      on_end(failed)
    end
  end
  local function on_write(err)
    if err then
      finish(true)
    elseif paused and not ended and not from:is_closing() and to:get_write_queue_size() < HIGH_WATER then
      paused = false
      if timer then
        timer:stop()
      end
      read()
    end
  end
  function read()
    from:read_start(function(err, data)
      if err or not data then
        finish(false)
      elseif to:is_closing() then
        finish(true)
      else
        to:write(data, on_write)
        if to:get_write_queue_size() >= HIGH_WATER then
          paused = true
          from:read_stop()
          if timer then
            -- Only reading tells whether `from` has ended: one chunk now and then.
            timer:start(STALL, 0, read)
          end
        end
      end
    end)
  end
  read()
end

--- Calls `done` once the data written to `pipe` has arrived, or cannot arrive.
---@param pipe uv.uv_pipe_t
---@param done fun()
local function flush(pipe, done)
  if pipe:is_closing() or not pipe:shutdown(done) then
    done()
  end
end

--- Serves `plan.pipe`: each connection gets its own relay process to `plan.sock`.
---@param plan wsl-ssh.Plan
local function serve(plan)
  local cmd = M.wsl({ 'sh', '-c', RELAY_SH, 'sh', plan.sock })
  -- Collected now: the callbacks below cannot call vim.fn.
  local env = {}
  for k, v in pairs(vim.tbl_extend('force', vim.fn.environ(), wslenv({ WSL_SSH_RELAY = RELAY_PY }))) do
    table.insert(env, k .. '=' .. v)
  end

  local listener = assert(uv.new_pipe())
  local conns = {} ---@type table<fun(), true>
  local server = { pipe = listener, active = 0 }
  local ok, err = listener:bind(plan.pipe)
  if not ok then
    listener:close()
    error(('wsl-ssh: cannot listen on %s: %s'):format(plan.pipe, err), 0)
  end
  listener:listen(16, function(listen_err)
    if listen_err then
      return
    end
    local client, stdin, stdout = assert(uv.new_pipe()), assert(uv.new_pipe()), assert(uv.new_pipe())
    listener:accept(client)
    local process ---@type uv.uv_process_t?
    local linger = assert(uv.new_timer())
    local closed = false
    local function close()
      if closed then
        return
      end
      closed = true
      conns[close] = nil
      server.active = server.active - 1
      for _, h in ipairs({ client, stdin, stdout, linger }) do
        if not h:is_closing() then
          h:close()
        end
      end
      -- The relay does not end by itself while the remote is silent. It ends with its wsl.exe.
      if process and not process:is_closing() then
        process:kill('sigkill')
      end
    end
    conns[close] = true
    server.active = server.active + 1
    process = uv.spawn(cmd[1], {
      args = vim.list_slice(cmd, 2),
      env = env,
      stdio = { stdin, stdout, nil },
      hide = true,
    }, function()
      if process then
        process:close()
      end
    end)
    if not process then
      return close()
    end
    -- Reads on for a client that has left: a relay that cannot write could end before it has sent
    -- everything.
    local function discard()
      if not closed then
        stdout:read_start(function(err, data)
          if err or not data then
            close()
          end
        end)
      end
    end
    pump(client, stdin, function(failed)
      if failed then
        return -- The relay is ending. What it has sent still goes to the client.
      end
      discard()
      if closed then
        return
      end
      local unsent = stdin:get_write_queue_size()
      linger:start(STALL, STALL, function()
        local now = stdin:get_write_queue_size()
        if now == unsent then
          close()
        end
        unsent = now
      end)
      flush(stdin, function()
        if not closed then
          stdin:close()
          linger:start(LINGER, 0, close)
        end
      end)
    end, linger)
    pump(stdout, client, function(failed)
      if failed then
        discard()
      else
        flush(client, close)
      end
    end)
  end)

  function server.close()
    servers[plan.pipe] = nil
    if not listener:is_closing() then
      listener:close()
    end
    for close in pairs(conns) do
      close()
    end
  end
  servers[plan.pipe] = server
end

local reaper ---@type uv.uv_timer_t?

--- Exits this Nvim when it has no UI and nobody has used its tunnels for a while. On Windows Nvim
--- cannot list named pipes, so there is no way back to such a server from the `:connect` menu.
local function reap()
  if reaper then
    return
  end
  local idle, step = 0, 5
  reaper = assert(uv.new_timer())
  reaper:start(
    step * 1000,
    step * 1000,
    vim.schedule_wrap(function()
      local used = vim.iter(pairs(servers)):any(function(_, s)
        return s.active > 0
      end)
      if used or next(servers) == nil or #vim.api.nvim_list_uis() > 0 then
        idle = 0
        return
      end
      idle = idle + step
      if idle >= M.config().idle_timeout then
        pcall(vim.cmd.qall)
      end
    end)
  )
end

--- vim.system() as seen by Nvim's remote-ssh module.
---@param cmd string[]
---@param opts? vim.SystemOpts
---@param on_exit? fun(out: vim.SystemCompleted)
---@return vim.SystemObj
function M.system(cmd, opts, on_exit)
  if cmd[1] ~= SSH then
    return vim.system(cmd, opts, on_exit)
  end
  cmd = vim.list_slice(cmd, 2)
  cmd[#cmd] = M.fix_eol(cmd[#cmd])
  local plan = M.plan(cmd)
  if plan.cancel then
    if servers[plan.pipe] then
      servers[plan.pipe].close()
    end
    -- ssh leaves its socket behind.
    return vim.system(M.wsl({ 'rm', '-f', plan.sock }), opts, on_exit)
  end
  if plan.pipe then
    serve(plan)
    reap()
  end
  opts = vim.deepcopy(opts or {})
  local args = vim.iter(plan.args):map(sh_quote):join(' ')
  opts.env = vim.tbl_extend('force', opts.env or {}, wslenv({ WSL_SSH_ARGS = args }))
  local run = ('eval "exec %s $WSL_SSH_ARGS"'):format(M.config().command)
  local ok, obj = pcall(vim.system, M.wsl({ 'sh', '-c', run }), opts, on_exit)
  if not ok then
    if plan.pipe then
      servers[plan.pipe].close()
    end
    error(obj, 0)
  end
  return obj
end

--- `vim` as seen by Nvim's remote-ssh module.
local function vim_env()
  local fn = setmetatable({
    stdpath = function(what)
      return what == 'run' and PIPE_DIR or vim.fn.stdpath(what)
    end,
    -- The bootstrap script has CRLF line ends in the Windows builds of Nvim, which sh rejects.
    readblob = function(...)
      return (vim.fn.readblob(...):gsub('\r\n', '\n'))
    end,
  }, { __index = vim.fn })
  return setmetatable({ fn = fn, system = M.system }, { __index = vim })
end

--- Loads Nvim's remote-ssh module in the environment described at the top of this file.
function M.load()
  local path = vim.api.nvim_get_runtime_file('lua/vim/net/_ssh.lua', false)[1]
  if not path then
    error('wsl-ssh: this version of Nvim has no ' .. MODULE)
  end
  local chunk = assert(loadfile(path))
  setfenv(chunk, setmetatable({ vim = vim_env() }, { __index = _G }))
  local mod = chunk(MODULE)
  mod.ssh_cmd = { SSH }
  return mod
end

--- Takes effect when Nvim loads the module, i.e. at the first `:connect`.
function M.install()
  package.preload[MODULE] = M.load
end

return M
