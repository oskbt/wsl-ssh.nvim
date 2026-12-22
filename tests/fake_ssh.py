"""Stands in for ssh in WSL. "The remote host" is this WSL, with files under $FAKE_DIR.

The remote Nvim is the Nvim of Windows ($1), started through WSL interop: one per connection.
"""
import os, socket, subprocess, sys, threading

nvim, base, args = sys.argv[1], sys.argv[2], sys.argv[3:]
split = args.index('--')
opts, rest = args[:split], args[split + 1:]
os.makedirs(base, exist_ok=True)
with open(base + '/log', 'a') as f:
    f.write(repr(args) + '\n')
if '-G' in opts:
    print('stricthostkeychecking ask\nserveraliveinterval 0')
    sys.exit()
remote = ' '.join(rest[1:])
if not remote.startswith('sh -s'):
    # As sshd does: the login shell gets the words joined by spaces.
    env = dict(os.environ, HOME=base, XDG_CONFIG_HOME=base + '/config')
    sys.exit(subprocess.run(['sh', '-c', remote], env=env).returncode)

if rest[0].endswith('refused'):
    sys.exit('Connection refused')

script = b''
while not script.rstrip().endswith(b'main "$@"'):
    d = os.read(0, 65536)
    if not d:
        sys.exit('no script')
    script += d
check = subprocess.run(['sh', '-n'], input=script, capture_output=True)
if check.returncode or b'\r' in script:
    sys.exit('bad script: ' + check.stderr.decode())

path = opts[opts.index('-L') + 1].split(':')[0]
listener = socket.socket(socket.AF_UNIX)
listener.bind(path)
listener.listen()

def connection(c):
    # Through /init: works even if the binfmt entry for .exe files is missing.
    p = subprocess.Popen(['/init', nvim, '--clean', '--embed'], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    def up():
        while d := c.recv(65536):
            p.stdin.write(d)
            p.stdin.flush()
        p.stdin.close()
    threading.Thread(target=up, daemon=True).start()
    while d := os.read(p.stdout.fileno(), 65536):
        c.sendall(d)
    c.shutdown(socket.SHUT_RDWR)  # close() alone does nothing while up() is reading.
    c.close()

def accept():
    while True:
        threading.Thread(target=connection, args=(listener.accept()[0],), daemon=True).start()

threading.Thread(target=accept, daemon=True).start()
print('NVIM_READY', flush=True)
while os.read(0, 65536):
    pass
with open(base + '/log', 'a') as f:
    f.write('disconnected\n')
os._exit(0)
