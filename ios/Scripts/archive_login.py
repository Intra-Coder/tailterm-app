"""Evaluate the login switch using the archiving target's Swift compilation conditions."""
from pathlib import Path
import shlex
import subprocess
import sys
import xml.etree.ElementTree as ET

from prova import app_settings, flags, require


def evaluate(source, conditions):
    start = source.index("        #if DEBUG", source.index("static func reach("))
    end = source.index("        #endif", start) + len("        #endif")
    program = source[start:end] + "\nprint(enabled)\n"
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
    other = shlex.split(settings.get("OTHER_SWIFT_FLAGS", ""))
    require(not any(arg.startswith("-D") for arg in other), "Unexpected additional Swift conditions")
    source = (Path(__file__).resolve().parents[1] / "App/MachineServices.swift").read_text()
    conditions = flags(settings)
    inverted = source.replace("let enabled = false", "let enabled = true")
    try:
        check(inverted, conditions)
    except SystemExit as error:
        print(f"Inverted Release rejected: {error}")
    else:
        sys.exit("Release mutation was not detected")
    check(source, conditions)
    print("Tailterm Release: SSH login disabled")
