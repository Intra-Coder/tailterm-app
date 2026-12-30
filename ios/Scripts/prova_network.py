"""A temporary loopback address for the disposable GitHub-hosted Mac only."""
from contextlib import contextmanager, ExitStack
import os
from pathlib import Path
import socket
import subprocess
import sys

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
        listener = cleanup.enter_context(socket.socket())
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind((ADDRESS, 22))
        listener.listen()
        print("Prova: listening on loopback alias, port 22", flush=True)
        cleanup.callback(admin, "/usr/bin/tee", str(HOSTS), data=original)
        admin("/usr/bin/tee", "-a", str(HOSTS), data=ENTRY)
        yield listener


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
    elif action != "guard":
        raise SystemExit("Unknown Prova operation")
