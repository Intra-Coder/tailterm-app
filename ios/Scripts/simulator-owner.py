"""Track only the disposable simulator reserved by this check.sh invocation."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import uuid


NAME = re.compile(r"Tailterm-[A-Za-z0-9]{8}-(?:iPhone|iPad)")


def inventory():
    data = subprocess.check_output(["xcrun", "simctl", "list", "devices", "-j"], timeout=60 if os.getenv("CI") == "true" else 20)
    return [device for group in json.loads(data)["devices"].values() for device in group
            if NAME.fullmatch(device["name"])]


def reserve(folder, name):
    if not NAME.fullmatch(name) or any(device["name"] == name for device in inventory()):
        raise SystemExit("Unsafe or already occupied Tailterm simulator name")
    # Persist the exact, previously unused name BEFORE simctl create. A hard kill
    # can leave an empty stdout file even after CoreSimulator created the device.
    with (folder / "simulator.name").open("x") as marker:
        marker.write(name)
    print(f"Reserved {name}", flush=True)


def clean(folder):
    marker = folder / "simulator.name"
    output = folder / "simulator.udid"
    if not marker.exists():
        return
    name = marker.read_text()
    if not NAME.fullmatch(name) or name.split("-")[1] != folder.name.removeprefix("tailterm."):
        raise SystemExit("Invalid Tailterm simulator reservation")
    recorded = output.read_text().strip() if output.exists() else ""
    # If the tool was killed mid-create, allow the simulator service to finish.
    for attempt in range(6):
        matches = [device for device in inventory() if device["name"] == name]
        if matches or recorded or attempt == 5:
            break
        time.sleep(1)
    if matches:
        identifier = matches[0]["udid"]
        if len(matches) != 1 or (recorded and recorded != identifier):
            raise SystemExit(f"Ambiguous ownership of {name}, refusing deletion")
        if str(uuid.UUID(identifier)) != identifier.lower():
            raise SystemExit(f"Invalid simulator identifier for {name}")
        print(f"Deleting {name} ({identifier})", flush=True)
        subprocess.run(["xcrun", "simctl", "delete", identifier], check=True, timeout=60 if os.getenv("CI") == "true" else 30)
        if any(device["udid"] == identifier for device in inventory()):
            raise SystemExit(f"Still present: {name} ({identifier})")
        print(f"Confirmed absent: {name} ({identifier})")
    else:
        print(f"Already absent: {name}")
    output.unlink(missing_ok=True)
    marker.unlink()


if __name__ == "__main__":
    action = sys.argv[1]
    if action == "list":
        # A matching name alone could belong to the owner's live manual check.
        devices = inventory()
        print(f"Existing Tailterm simulators: {len(devices)}")
        for device in devices:
            print(f"Preserving unowned {device['name']} ({device['udid']})")
    elif action == "reserve":
        reserve(Path(sys.argv[2]), sys.argv[3])
    elif action == "clean":
        clean(Path(sys.argv[2]))
    elif action == "clean-job":
        # The runner gives each job attempt its own root. Never search global temp.
        for work in Path(sys.argv[2]).glob("tailterm.????????"):
            if work.is_dir() and not work.is_symlink():
                clean(work)
        print("Job simulator cleanup complete")
    else:
        raise SystemExit("Expected list, reserve, clean or clean-job")
