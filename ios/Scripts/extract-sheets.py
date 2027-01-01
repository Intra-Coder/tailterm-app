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
    f"{family}-notice-{name}.png" for family in ("iPhone", "iPad")
    for name in ("registry", "names", "replace", "conflict", "unavailable")
} | {"iPhone-notice-conflict-large.png"}

BY_CLASS["PreferenceFailureUITests"] = {
    f"{family}-preference-{name}.png" for family in ("iPhone", "iPad") for name in
        ("rejected", "conflict", "current", "digits", "digits-saved", "large-digits", "large-digits-saved", "removed", "removed-later")

}

FAMILIES = ("iPhone", "iPad")
PROTECTION = {
    f"{family}-protection-{name}.png" for family in FAMILIES
    for name in ("damage", "question", "after", "storage", "registry-dark", "registry-landscape", "large", "large-question", "large-question-end")
}
PROTECTION.update(["iPad-protection-narrow.png", "reset.mp4"])
BY_CLASS["ProtectionUITests"] = PROTECTION

CONNECTION = {f"{family}-connection-{name}.png" for family in FAMILIES
              for name in ("identity", "open", "disconnected", "open-landscape", "identity-dark", "refused", "mismatch",
                    "cedro", "duna", "fiorde", "approval-page", "approval", "approval-denied", "large-identity",
                    "large-fingerprint", "large-fingerprint-end", "large-failure", "release", "choose")}
CONNECTION.update(["iPad-connection-narrow-identity.png", "iPad-connection-narrow-open.png", "iPad-connection-doubt.png"])
CONNECTION.update(["iPhone-connect.mp4", "iPad-connect.mp4"])
BY_CLASS["ConnectionUITests"] = CONNECTION

SESSION = {f"{family}-session-{name}.png" for family in FAMILIES
           for name in ("open", "output", "history", "landscape", "keyboard", "menu", "exit", "dropped", "question", "selection",
                        "row", "latched")}
SESSION.update(["iPhone-session.mp4", "iPad-session.mp4", "iPhone-session-landscape-closed.png",
                "iPad-session-opened-landscape.png", "iPad-session-reopened-landscape.png"])
BY_CLASS["SessionUITests"] = SESSION

HOMONYM = {"list", "search", "options", "large-list", "large-options", "narrow-list", "narrow-options", "identity",
           "large-identity", "unavailable", "large-unavailable", "add-one", "add-two", "large-add-one", "large-add-two",
           "add-address", "large-add-address"}
BY_CLASS["HomonymUITests"] = {f"{family}-homonym-{name}.png" for family in ("iPhone", "iPad") for name in HOMONYM}

REMOVAL = {"unmark-stays", "options", "question", "question-landscape", "typed", "appeared", "seed", "large-question",
           "unidentified", "typed-row-left", "typed-row-left-again", "large-question-end", "taken-removed", "taken-unmarked"}
BY_CLASS["RemovalUITests"] = {f"{family}-removal-{name}.png" for family in ("iPhone", "iPad") for name in REMOVAL} | {"unmark.mp4", "remove.mp4"}

BY_CLASS["WorkspaceWindowUITests"] = {
    "iPad-connection-windows-waiting.png", "iPad-connection-windows-shown.png",
    "iPad-connection-windows-passed.png", "windows.mp4",
    "iPad-connection-windows-before-removal.png", "iPad-connection-windows-after-removal.png", "taken.mp4",
}

FILES = set()
FILES.update(f"{family}-files-{name}.png" for family in ("iPhone", "iPad")
                for name in ("home", "details", "links", "permission", "jump-error", "dropped", "empty",
                             "hidden", "landscape", "approval", "sftp", "choose", "choose-scrolled"))
FILES.update(f"{family}-gallery-files-{name}.png" for family in ("iPhone", "iPad")
                for name in ("large", "dark", "mismatch", "large-details", "large-error",
                             "large-jump", "large-approval", "dark-drop", "mismatch-list", "long", "long-wide", "approval-wide",
                             "invisible", "two-errors", "choose", "dark-choose", "large-choose"))
FILES.update(["iPad-files-beside.png", "iPad-files-narrow.png", "iPad-files-doubt.png", "iPad-files-protection.png"])
FILES.update(["iPhone-files-large-approval.png", "iPhone-files-large-approval-end.png"])
FILES.update(['iPhone-files.mp4', 'iPad-files.mp4', 'iPhone-files-retry.mp4', 'iPad-files-retry.mp4'])
# From the hosted tests. Without a plan of the Mac they run with any choice of classes.
HOSTED_BY_CLASS = {"SessionGalleryTests": {f"{family}-panel-{name}.png" for family in FAMILIES
          for name in ("check", "late-copy", "exit", "dropped", "no-status", "away", "identity", "replaced", "elsewhere",
                "signal", "refused", "removed", "missing", "choose", "coming", "coming-stuck", "large-coming-stuck", "lost", "copied", "new-output", "large-terminal", "large-exit", "large-elsewhere")}}
GALLERY = {f"{family}-gallery-address-{theme}-{variant}-{pane}.png"
           for family in FAMILIES for theme in ("light", "dark") for variant in ("regular", "largest", "missing")
           for pane in (("failure", "beside") if family == "iPad" else ("failure", "session", "files"))}
GALLERY.update(f"{family}-gallery-large-{name}.png" for family in FAMILIES
               for name in ("policy", "elsewhere", "choose", "approval-dropped", "approval-dropped-end", "mismatch",
                            "mismatch-end"))
GALLERY.add("iPhone-gallery-large-approval-dropped-landscape.png")
GALLERY.update(f"{family}-gallery-{theme}-{name}.png" for family in FAMILIES for theme in ("light", "dark")
              for name in ("vpn", "unreachable", "outside", "login", "policy", "user", "declined", "unanswered", "denied",
                     "expired", "approval-dropped", "question-dropped", "seed-question-dropped", "dropped", "removed", "replaced", "closed", "connecting", "question",
                     "mismatch-login", "mismatch-open", "elsewhere", "page-failed", "unreadable", "unverified", "unsaved",
                     "changed", "early-drop", "missing", "choose", "choose-short", "terminal-refused", "terminal-closed",
                     "removal-changed", "removal-failed", "removal-unfinished", "removal-unconfirmed", "removal-stopped",
                     "removal-notices", "removal-changed-texts", "removal-changed-part", "removal-unidentified", "removal-identified"))
HOSTED_BY_CLASS["ConnectionGalleryTests"] = GALLERY
HOSTED_BY_CLASS["ListGalleryTests"] = {f"{family}-list-outside-{name}.png" for family in FAMILIES
              for name in ("homonyms", "homonyms-dark", "ended", "empty", "notice", "large")}
HOSTED_BY_CLASS["FilesGalleryTests"] = {item for item in FILES if "-gallery-" in item}
BY_CLASS["FilesUITests"] = FILES - HOSTED_BY_CLASS["FilesGalleryTests"]
HOSTED = set().union(*HOSTED_BY_CLASS.values())

EXPECTED = HOSTED.union(*BY_CLASS.values())


def media_for(family, classes):
    from ui_selection import RECORDINGS
    media = BY_CLASS | HOSTED_BY_CLASS
    single = {clip + ".mp4" for clip in RECORDINGS[family]}
    return {item for name in classes for item in media[name] if item.startswith(family + "-") or item in single}


def extract(lines, partial=False):
    sheets = {}
    expected = EXPECTED
    name = None
    for line in lines:
        # gh and the raw Actions log both prepend timestamps.
        _, selected, classes = line.rstrip().partition("TAILTERM-UI ")
        if selected:
            # Each job of a run prints its own selection. Together they name what the logs must hold.
            if name is not None:
                raise ValueError("Unexpected selection")
            if expected is EXPECTED:
                if sheets:
                    raise ValueError("Unexpected selection")
                expected = set()
            if ":" in classes:
                for batch in classes.split(";"):
                    family, names = batch.split(":")
                    expected.update(media_for(family, names.split(",")))
            else:
                expected.update(HOSTED, *(BY_CLASS[c] for c in classes.split(",")))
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
    if missing and partial:
        print(f"Missing sheets: {sorted(missing)}", file=sys.stderr)
    elif missing:
        raise ValueError(f"Missing sheets: {sorted(missing)}")
    return sheets


if __name__ == "__main__":
    # "partial" is for the log of a run that failed.
    partial = sys.argv[2:] == ["partial"]
    if len(sys.argv) != 2 and not partial:
        sys.exit("Usage: gh run view --job ID --log | ios/Scripts/extract-sheets.py NEW_DIRECTORY [partial]")
    images = extract(sys.stdin, partial)
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=False)
    for filename, image in sorted(images.items()):
        (output / filename).write_bytes(image)
        print(output / filename)
