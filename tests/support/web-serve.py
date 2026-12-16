# Drives rakazo-web-serve (pkgs/rakazo-web-serve.mjs) the ways it listens, against a stand-in for
# the web bundle that answers with its web root, an environment value and the peer address it sees.
import http.client
import os
import shutil
import signal
import socket
import subprocess
import tempfile
import time

NODE = os.environ["NODE"]
SERVE = os.environ["SERVE"]
ROOT = os.environ["WEBROOT"]

os.makedirs(os.path.join(ROOT, "dist-server"))
with open(os.path.join(ROOT, "dist-server", "index.js"), "w") as bundle:
    bundle.write(
        'import http from "node:http";\n'
        "export function createWebServer(root, env) {\n"
        '  return http.createServer((req, res) => res.end("ok " + root + " " + env.MARK + " " + req.socket.remoteAddress + "\\n"));\n'
        "}\n"
    )


def env(**extra):
    return {"PATH": os.environ["PATH"], **extra}


class UnixConnection(http.client.HTTPConnection):
    def __init__(self, path):
        super().__init__("web.test")
        self.unix_path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(self.unix_path)


def get(path):
    conn = UnixConnection(path)
    try:
        conn.request("GET", "/")
        response = conn.getresponse()
        return response.status, response.read().decode()
    finally:
        conn.close()


def answers(path, mark):
    deadline = time.time() + 20
    while True:
        try:
            status, body = get(path)
            break
        except OSError:
            if time.time() > deadline:
                raise SystemExit(f"nothing answered on {path}")
            time.sleep(0.1)
    assert status == 200, status
    # A unix socket has no peer address; the server is given the local proxy's, 127.0.0.1.
    assert body == f"ok {ROOT} {mark} 127.0.0.1\n", body


def stop(child):
    child.send_signal(signal.SIGTERM)
    assert child.wait(timeout=20) == 0, child.returncode


def refused(path, reason, **extra):
    # Runs the server where it must refuse: it exits non-zero, says why, and leaves the path alone.
    before = os.lstat(path)
    result = subprocess.run(
        [NODE, SERVE, ROOT],
        env=env(MARK="refused", WEB_SOCKET=path, **extra),
        check=False,  # it must exit non-zero; the caller checks the code
        capture_output=True,
        text=True,
        timeout=60,
    )
    assert result.returncode != 0, result.returncode
    assert reason in result.stderr, result.stderr
    assert os.lstat(path).st_ino == before.st_ino, "the path was replaced"


# A short directory: a unix socket path is limited to 108 bytes.
tmp = tempfile.mkdtemp(prefix="ws-", dir="/tmp")

# 1. Socket activation: systemd passes a listening socket as fd 3 and names the process it
# execs in LISTEN_PID. The shell's exec keeps its pid, so LISTEN_PID is the server's.
activated_path = os.path.join(tmp, "activated.sock")
listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
listener.bind(activated_path)
listener.listen(16)
os.dup2(listener.fileno(), 3)
child = subprocess.Popen(
    ["sh", "-c", 'LISTEN_PID=$$ exec "$0" "$@"', NODE, SERVE, ROOT],
    pass_fds=(3,),
    env=env(LISTEN_FDS="1", MARK="activated"),
)
try:
    answers(activated_path, "activated")
finally:
    stop(child)
listener.close()

# 2. WEB_SOCKET: the server binds the path itself, over a socket file a killed run left behind.
bound_path = os.path.join(tmp, "bound.sock")
stale = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
stale.bind(bound_path)
stale.close()
assert os.path.exists(bound_path)
child = subprocess.Popen(
    [NODE, SERVE, ROOT], env=env(WEB_SOCKET=bound_path, MARK="bound")
)
try:
    answers(bound_path, "bound")
finally:
    stop(child)

# 3. LISTEN_PID names another process: the inherited fd is not ours, so WEB_SOCKET is used.
other_path = os.path.join(tmp, "other.sock")
child = subprocess.Popen(
    [NODE, SERVE, ROOT],
    env=env(LISTEN_FDS="1", LISTEN_PID="1", WEB_SOCKET=other_path, MARK="other-pid"),
)
try:
    answers(other_path, "other-pid")
finally:
    stop(child)

# 4. A live socket is another server's: it is refused, not taken over, and still accepts.
live_path = os.path.join(tmp, "live.sock")
live = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
live.bind(live_path)
live.listen(4)
refused(live_path, "already served by another process")
probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
probe.connect(live_path)
probe.close()
live.close()

# 5. A regular file at the path is not ours to remove.
file_path = os.path.join(tmp, "file.sock")
with open(file_path, "w") as plain:
    plain.write("not a socket\n")
refused(file_path, "exists and is not a socket")

# 6. Neither: it refuses to start, and says why.
refusal = subprocess.run(
    [NODE, SERVE, ROOT],
    env=env(MARK="none"),
    check=False,  # it must exit non-zero; checked below
    capture_output=True,
    text=True,
    timeout=60,
)
assert refusal.returncode != 0, refusal.returncode
assert "no listening socket" in refusal.stderr, refusal.stderr

shutil.rmtree(tmp)
print(
    "rakazo-web-serve: socket activation, WEB_SOCKET over a stale socket, a foreign LISTEN_PID, "
    "a live socket and a file refused, and no-socket refusal behave"
)
