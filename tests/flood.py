"""Stands in for ssh in tests/run.lua: serves the socket of -L itself.

Sends SIZE bytes to each client and closes, or ("sink") counts what a client sends, or ("hang")
neither reads nor closes.  usage: flood.py {flood|sink|hang} {file for the count} {ssh arguments}
"""
import socket
import sys
import time

mode, out, args = sys.argv[1], sys.argv[2], sys.argv[3:]
SIZE = 8 * 1024 * 1024
path = next(args[i + 1] for i, a in enumerate(args) if a == "-L").split(":")[0]
s = socket.socket(socket.AF_UNIX)
s.bind(path)
s.listen()
print("ready", flush=True)
c, _ = s.accept()
if mode == "flood":
    c.sendall(b"x" * SIZE)
    c.close()
elif mode == "hang":
    time.sleep(60)
else:
    c.sendall(b"y" * 1000)
    n = 0
    while d := c.recv(65536):
        n += len(d)
    with open(out, "w") as f:
        f.write(str(n))
