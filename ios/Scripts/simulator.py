"""Pick an installed iOS runtime and a compatible device type for a disposable simulator."""
import json
import sys


def select(inventory, family):
    choices = []
    for runtime in inventory["runtimes"]:
        identifier = runtime["identifier"]
        if not runtime.get("isAvailable") or ".SimRuntime.iOS-" not in identifier:
            continue
        version = tuple(map(int, runtime["version"].split(".")))
        if version < (26,):
            continue
        # Older simctl versions list the types only on configured devices.
        types = runtime.get("supportedDeviceTypes") or [
            {"identifier": d["deviceTypeIdentifier"]}
            for d in inventory["devices"].get(identifier, []) if d.get("isAvailable")
        ]
        for device in types:
            kind = device["identifier"]
            if ".SimDeviceType." + family not in kind:
                continue
            choices.append((version, "13-inch" in kind, kind, identifier))
    if not choices:
        raise SystemExit(f"No installed iOS 26+ simulator runtime with {family} support")
    _, _, kind, runtime = max(choices)
    return kind, runtime


if __name__ == "__main__":
    print(*select(json.load(sys.stdin), sys.argv[1]))
