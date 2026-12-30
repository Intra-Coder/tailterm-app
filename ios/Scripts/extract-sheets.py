#!/usr/bin/env python3
"""Read a Mac job log on stdin and recover the synthetic sheets, screenshots and iPad recording."""
import base64
import hashlib
from pathlib import Path
import re
import sys

MAX_BYTES = {".jpg": 180 * 1024, ".png": 320 * 1024, ".mp4": 3_900_000}
BY_CLASS = {}
WORKSPACE = {
    f"{family}-{theme}-{group}.jpg"
    for family in ("iPhone", "iPad")
    for theme in ("light", "dark")
    for group in ("portrait", "landscape", "narrow", "wide", "sidebar")
    if family == "iPad" or group in ("portrait", "landscape")
}

WORKSPACE.update(
    f"{family}-{theme}-{orientation}-{page}.png"
    for family in ("iPhone", "iPad")
    for theme in ("light", "dark")
    for orientation in ("portrait", "landscape")
    for page in ("machines", "session", "files")
)
WORKSPACE.update(f"iPad-{theme}-{width}pt.png" for theme in ("light", "dark") for width in (500, 834))
WORKSPACE.update(
    f"iPad-{theme}-{size}-sidebar.png"
    for theme in ("light", "dark")
    for size in ("portrait", "834pt", "1194pt")
)
WORKSPACE.update(['navigation.mp4'])
BY_CLASS["WorkspaceUITests"] = WORKSPACE

MACHINE = set()
MACHINE.update(f"{family}-{name}.png" for family in ("iPhone", "iPad")
                for name in ("list", "search", "no-match", "invalid", "add", "options", "discard", "seed-error", "seeds", "keys"))
MACHINE.update(['add.mp4', 'keys.mp4', 'seeds.mp4'])
BY_CLASS["MachineUITests"] = MACHINE

LISTSTATE = set()
LISTSTATE.update(f"{family}-large-{page}.png" for family in ("iPhone", "iPad")
                for page in ("list", "add", "options", "seeds", "keys"))
LISTSTATE.update(["iPad-search-sidebar.png", "iPad-narrow-list.png"])
LISTSTATE.update(["iPhone-large-invalid.png", "iPhone-large-seed-error.png"])
LISTSTATE.update(f"{family}-{theme}-state-{state}.png"
                for family in ("iPhone", "iPad") for theme in ("light", "dark")
                for state in ("release", "loading", "failure", "empty", "offline", "recent",
                              "cache-loading", "cache-failure", "warnings", "repair"))
BY_CLASS["ListStateUITests"] = LISTSTATE

BY_CLASS["ManualNoticeUITests"] = {
    f"{family}-notice-{name}.png" for family in ("iPhone", "iPad") for name in ("registry", "names", "unavailable")
}

BY_CLASS["PreferenceFailureUITests"] = {
    f"{family}-preference-{name}.png" for family in ("iPhone", "iPad") for name in ("rejected", "conflict", "current")
}

CONNECTION = set()
CONNECTION.update(f"{family}-connection-{name}.png" for family in ("iPhone", "iPad")
                for name in ("identity", "open", "disconnected", "open-landscape", "identity-dark", "refused", "mismatch",
                "cedro", "duna", "fiorde", "approval-page", "approval", "approval-denied", "large-identity",
                "large-fingerprint", "large-fingerprint-end", "large-failure", "release"))
CONNECTION.update(["iPad-connection-narrow-identity.png", "iPad-connection-narrow-open.png"])
CONNECTION.update(f"{family}-gallery-large-{name}.png" for family in ("iPhone", "iPad") for name in ("policy", "elsewhere"))
CONNECTION.update(f"{family}-gallery-{theme}-{name}.png" for family in ("iPhone", "iPad") for theme in ("light", "dark")
                for name in ("vpn", "unreachable", "outside", "login", "policy", "user", "declined", "unanswered", "denied",
                         "expired", "approval-dropped", "dropped", "removed", "replaced", "closed", "connecting", "question", "mismatch-login", "mismatch-open",
                         "elsewhere", "page-failed", "unreadable", "unverified", "unsaved", "changed", "early-drop"))
CONNECTION.update(['iPhone-connect.mp4', 'iPad-connect.mp4'])
BY_CLASS["ConnectionUITests"] = CONNECTION

BY_CLASS["WorkspaceWindowUITests"] = {
    "iPad-connection-windows-waiting.png", "iPad-connection-windows-shown.png",
    "iPad-connection-windows-passed.png", "windows.mp4",
}

EXPECTED = set().union(*BY_CLASS.values())


def extract(lines):
    sheets = {}
    expected = EXPECTED
    name = None
    for line in lines:
        # gh and the raw Actions log both prepend timestamps.
        _, selected, classes = line.rstrip().partition("TAILTERM-UI ")
        if selected:
            if name is not None or sheets or expected is not EXPECTED:
                raise ValueError("Unexpected selection")
            expected = set().union(*(BY_CLASS[c] for c in classes.split(",")))
            continue
        _, marker, record = line.rstrip().partition("TAILTERM-MEDIA ")
        if not marker:
            continue
        if record.startswith("BEGIN "):
            if name is not None:
                raise ValueError("Incomplete sheet")
            _, name, digest = record.split()
            if name not in expected or name in sheets:
                raise ValueError("Unexpected or duplicate sheet")
            suffix = Path(name).suffix
            limit = MAX_BYTES[suffix]
            chunks = bytearray()
        elif name and record.startswith("DATA "):
            chunk = record[5:]
            if not re.fullmatch(r"[a-zA-Z0-9+/=]{1,4096}", chunk):
                raise ValueError("Malformed base64")
            chunks.extend(chunk.encode("ascii"))
            if len(chunks) > 4 * ((limit + 2) // 3):
                raise ValueError("Oversized sheet")
        elif name and record == "END":
            data = base64.b64decode(chunks, validate=True)
            if len(data) > limit:
                raise ValueError(f"Oversized file: {name}")
            if suffix == ".mp4" and data[4:8] != b"ftyp":
                raise ValueError("Invalid movie header")
            if suffix == ".png" and not data.startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError(f"Invalid PNG: {name}")
            if suffix == ".jpg" and not (data.startswith(b"\xff\xd8") and data.endswith(b"\xff\xd9")):
                raise ValueError(f"{name} is not a JPEG")
            if hashlib.sha256(data).hexdigest() != digest:
                raise ValueError(f"Corrupt sheet: {name}")
            sheets[name] = data
            name = None
        else:
            raise ValueError("Unexpected sheet record")
    missing = expected - sheets.keys()
    if missing:
        raise ValueError(f"Missing sheets: {sorted(missing)}")
    return sheets


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: gh run view --job ID --log | ios/Scripts/extract-sheets.py NEW_DIRECTORY")
    images = extract(sys.stdin)
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=False)
    for filename, image in sorted(images.items()):
        (output / filename).write_bytes(image)
        print(output / filename)
