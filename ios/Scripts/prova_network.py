"""A temporary loopback address for the disposable GitHub-hosted Mac only."""
from contextlib import contextmanager, ExitStack
import json
import os
from pathlib import Path
import selectors
import socket
import socketserver
import subprocess
import sys
import threading

ADDRESS = "100.64.0.1"
HOSTS = Path("/etc/hosts")
ENTRY = b"\n100.64.0.1 acorn acorn.example.ts.net pine elm\n"


def guard():
    expected = {"GITHUB_ACTIONS": "true", "RUNNER_OS": "macOS", "PROVA_RUNNER": "github-hosted",
                "GITHUB_REPOSITORY": "Intra-Coder/tailterm-app"}
    if sys.platform != "darwin" or any(os.getenv(key) != value for key, value in expected.items()):
        raise SystemExit("Prova requires a disposable GitHub-hosted macOS runner")


def admin(*command, data=None):
    subprocess.run(["sudo", "-n", *command], input=data, stdout=subprocess.DEVNULL, check=True, timeout=15)


# XNU in_pcb.c requires PRIV_NETINET_RESERVEDPORT for a specific IPv4 address.
# Only bind needs that privilege. The helper sends a single descriptor over
# its inherited Unix socket and exits before the caller starts listening.
BIND = """
import socket
with socket.socket(fileno=0) as channel, socket.socket() as bound:
    bound.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    bound.bind(("100.64.0.1", 22))
    socket.send_fds(channel, [b"B"], [bound.fileno()])
"""


def bound_socket():
    guard()
    if os.geteuid() == 0:
        raise SystemExit("The Prova process must run without privileges")
    receiver, sender = socket.socketpair()
    with receiver:
        with sender:
            subprocess.run(["sudo", "-n", "/usr/bin/python3", "-I", "-S", "-c", BIND],
                           stdin=sender, check=True, timeout=15)
        receiver.settimeout(5)
        message, descriptors, _, _ = socket.recv_fds(receiver, 1, 1)
    if message != b"B" or len(descriptors) != 1:
        for fd in descriptors:
            os.close(fd)
        raise SystemExit("Expected one bound socket")
    return socket.socket(fileno=descriptors[0])


@contextmanager
def network():
    guard()
    original = HOSTS.read_bytes()
    names = set(ENTRY.split()[1:])
    if any(names.intersection(line.partition(b"#")[0].split()[1:]) for line in original.splitlines()):
        raise SystemExit("Prova names already configured")
    with ExitStack() as cleanup:
        admin("/sbin/ifconfig", "lo0", "alias", ADDRESS, "255.255.255.255")
        cleanup.callback(admin, "/sbin/ifconfig", "lo0", "-alias", ADDRESS)
        listener = cleanup.enter_context(bound_socket())
        if listener.getsockname() != (ADDRESS, 22):
            raise SystemExit("Unexpected Prova address")
        listener.listen()
        print("Prova: listening on loopback alias, port 22", flush=True)
        cleanup.callback(admin, "/usr/bin/tee", str(HOSTS), data=original)
        admin("/usr/bin/tee", "-a", str(HOSTS), data=ENTRY)
        yield listener


class Forward(socketserver.BaseRequestHandler):
    def handle(self):
        if self.client_address[0] not in {ADDRESS, "127.0.0.1"}:
            return
        with socket.create_connection(("127.0.0.1", self.server.port), timeout=10) as local:
            local.settimeout(None)
            with selectors.DefaultSelector() as streams:
                streams.register(local, selectors.EVENT_READ, self.request)
                streams.register(self.request, selectors.EVENT_READ, local)
                while True:
                    for key, _ in streams.select():
                        block = key.fileobj.recv(65536)
                        if not block:
                            return
                        key.data.sendall(block)


def run(listener, binary, command):
    with subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as server:
        try:
            port = json.loads(server.stdout.readline())["shell"]
            with socketserver.ThreadingTCPServer((ADDRESS, 22), Forward, bind_and_activate=False) as bridge:
                bridge.socket.close()
                bridge.socket = listener.dup()
                bridge.daemon_threads = True
                bridge.port = port
                thread = threading.Thread(target=bridge.serve_forever, daemon=True)
                thread.start()
                try:
                    env = dict(os.environ, TEST_RUNNER_PROVA_DISPOSABLE="1")
                    return subprocess.call(command, env=env, timeout=1800)
                finally:
                    bridge.shutdown()
                    thread.join()
        finally:
            server.stdin.close()


if __name__ == "__main__":
    guard()
    action = sys.argv[1]
    if action == "probe":
        with network() as listener:
            subprocess.run(["xcrun", "simctl", "spawn", *sys.argv[2:]], check=True, timeout=30)
            listener.settimeout(5)
            connection, _ = listener.accept()
            connection.close()
            print("Prova: simulator getaddrinfo and TCP connection succeeded")
    elif action == "test":
        with network() as listener:
            sys.exit(run(listener, sys.argv[2], sys.argv[3:]))
    elif action != "guard":
        raise SystemExit("Unknown Prova operation")
