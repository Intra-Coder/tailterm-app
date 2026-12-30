"""Evaluate the login switch using the archiving target's Swift compilation conditions."""
from pathlib import Path
import subprocess
import sys
import xml.etree.ElementTree as ET

from prova import APP, app_settings, driver_settings, flags, require


def evaluate(source, conditions):
    start = source.index("        #if DEBUG", source.index("static func reach("))
    declarations = source.index("        var sample =", start)
    policy = source.index("        #if DEBUG", declarations)
    end = source.index("        if let network {", policy)
    # Execute both the switch and the actual product branch. Replace only the
    # SSH constructor, so evaluating an unsafe build never starts a connection.
    constructor = "network = SSHAccess(trust: trust, resolver: resolver, dialer: dialer, networks: { nil })"
    branch = source[policy:end]
    require(branch.count(constructor) == 1, "Expected a single product SSH constructor")
    program = source[start:declarations] + "var connected = false\n"
    program += branch.replace(constructor, "connected = true") + "\nprint(connected)\n"
    command = ["swift", *["-D" + flag for flag in conditions], "-"]
    return subprocess.check_output(command, input=program, text=True, timeout=60).strip()


def check(source, conditions):
    require(evaluate(source, conditions) == "false", "SSH login enabled in archived Release")


if __name__ == "__main__":
    settings = app_settings(Path(sys.argv[1]))
    archive = ET.parse(sys.argv[2]).find("ArchiveAction")
    require(archive is not None and archive.get("buildConfiguration") == settings["CONFIGURATION"] == "Release",
            "Tailterm must archive Release")
    require(settings["PLATFORM_NAME"] == "iphoneos", "Expected device settings")
    conditions = driver_settings(Path(sys.argv[3]))[APP]["conditions"]
    require(set(flags(settings)) <= set(conditions), "Archive settings absent from compiled app")
    source = (Path(__file__).resolve().parents[1] / "App/MachineServices.swift").read_text()
    for name, old, new in [
        ("Inverted Release", "let enabled = false", "let enabled = true"),
        ("Bypassed switch", "if enabled && product", "if product"),
    ]:
        require(source.count(old) == 1, f"Missing mutation site: {name}")
        try:
            check(source.replace(old, new), conditions)
        except SystemExit as error:
            require(str(error) == "SSH login enabled in archived Release", str(error))
            print(f"{name} rejected: {error}")
        else:
            sys.exit(f"{name} mutation was not detected")
    check(source, conditions)
    print("Tailterm Release: SSH login disabled")
