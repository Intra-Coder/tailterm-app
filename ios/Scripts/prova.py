"""Check the generated Prova build boundary and the iOS file-protection branches."""
import json
from pathlib import Path
import plistlib
import re
import shlex
import subprocess
import sys
import xml.etree.ElementTree as ET


IOS = Path(__file__).resolve().parents[1]
APP = "Tailterm"
SCHEME = "TailtermProva"
RUNNER = "TailtermProvaUITests"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def app_settings(path):
    rows = json.loads(path.read_text())
    apps = [row["buildSettings"] for row in rows if row.get("target") == APP]
    require(len(apps) == 1, "Expected exactly one evaluated Tailterm target")
    return apps[0]


def flags(settings):
    return shlex.split(settings.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", ""))


def compare(release_path, prova_path):
    release = app_settings(release_path)
    prova = app_settings(prova_path)
    allowed = {}
    manifest = Path(__file__).with_name("prova-settings.tsv")
    for line in manifest.read_text().splitlines():
        key, rule, reason = line.split("\t")
        require(key not in allowed and reason.strip(), f"Missing or duplicate justification for {key}")
        allowed[key] = rule

    expected = {
        "identity": ("tech.intrador.tailterm", "tech.intrador.tailterm.prova"),
        "name": ("Tailterm", "Tailterm Prova"),
        "simulator": (None, "iphonesimulator"),
    }
    for key, rule in allowed.items():
        if rule == "config":
            continue
        left, right = expected[rule]
        if rule == "simulator":
            require(set(release.get(key, "").split()) == {"iphoneos", "iphonesimulator"},
                    "Release must support iOS devices and simulators")
        else:
            require(release.get(key) == left, f"Unexpected Release {key}")
        require(prova.get(key) == right, f"Unexpected Prova {key}")

    require(release.get("CONFIGURATION") == "Release" and prova.get("CONFIGURATION") == "Prova",
            "Expected evaluated Release and Prova configurations")
    for settings in (release, prova):
        require(settings.get("PLATFORM_NAME") == "iphonesimulator", "Compare using the same simulator SDK")
        require(settings.get("SWIFT_OPTIMIZATION_LEVEL") in ("-O", "-Osize"), "Expected optimized Swift")
        require(not {"DEBUG", "TAILTERMTEST"}.intersection(flags(settings)), "Test flags in an app build")

    for row in json.loads(prova_path.read_text()):
        require(not {"DEBUG", "TAILTERMTEST"}.intersection(flags(row["buildSettings"])),
                "Test flags in the Prova scheme")

    # Xcode expands the configuration in paths. Match the configuration as a
    # whole component or as the prefix of a platform-qualified component.
    component = re.compile(r"(^|/)Release(?=/|$|-iphonesimulator(?:/|$))")
    unexpected = []
    for key in sorted(release.keys() | prova.keys()):
        left, right = release.get(key), prova.get(key)
        if left == right or allowed.get(key) in expected:
            continue
        if allowed.get(key) == "config" and isinstance(left, str) and component.sub(r"\g<1>Prova", left) == right:
            continue
        unexpected.append(key)
    require(not unexpected, "Unlisted Release / Prova setting differences: " + ", ".join(unexpected))
    print("Release and Prova: evaluated simulator settings match within the allowlist")


def schemes(folder):
    files = {path.stem: ET.parse(path).getroot() for path in folder.glob("*.xcscheme")}
    require(APP in files and SCHEME in files, "Expected both shared schemes")
    for name, scheme in files.items():
        archive = scheme.find("ArchiveAction")
        require(archive is None or archive.get("buildConfiguration") != "Prova",
                f"Prova configuration in archive action: {name}")
        if name != SCHEME:
            require("Prova" not in ET.tostring(scheme, encoding="unicode"), f"Prova in {name}")
    entries = files[SCHEME].findall("./BuildAction/BuildActionEntries/BuildActionEntry")
    require(entries and all(entry.get("buildForArchiving") == "NO" for entry in entries),
            "An entry in TailtermProva builds for archive")
    require(files[APP].find("ArchiveAction").get("buildConfiguration") == "Release",
            "Tailterm must archive Release")
    test = files[SCHEME].find("TestAction")
    require(test is not None and test.get("buildConfiguration") == "Prova", "Expected a Prova test action")
    targets = [(row.get("skipped"), row.find("BuildableReference").get("BlueprintName"))
               for row in test.findall("./Testables/TestableReference")]
    require(targets == [("NO", RUNNER)], "TailtermProva must test only its UI bundle")
    print("Tailterm archives Release, and TailtermProva runs only its UI tests")


def slice_check(path, kind, arch):
    with path.open("rb") as file:
        libraries = plistlib.load(file)["AvailableLibraries"]
    require(len(libraries) == 1, f"Expected exactly one transport slice for {kind}")
    info = libraries[0]
    variant = "simulator" if kind == "simulator" else None
    require(info["SupportedPlatform"] == "ios" and info.get("SupportedPlatformVariant") == variant
            and info["SupportedArchitectures"] == [arch], f"Wrong transport destination for {kind}")
    print(f"Transport slice: {kind}, {arch}")


def protection_source():
    durable = IOS / "Packages/Machines/Sources/Machines/DurableFile.swift"
    storage = IOS / "App/Protection/DeviceStorage.swift"
    sources = []
    for path, declaration, gate, guard, marker in [
        (durable, "public static func protect", "#if targetEnvironment(simulator)",
         r"guard attributes\[\.protectionKey\] as\? FileProtectionType == \.complete else \{ throw Failure\.unchanged \}",
         "requireDurableProtection"),
        (storage, "private func probe", "#if !targetEnvironment(simulator)",
         r"guard try FileManager\.default\.attributesOfItem\(atPath: marker.path\)\[\.protectionKey\]"
         r"\s+as\? FileProtectionType == \.complete else \{ throw StorageFailure\.load \}",
         "requireStorageProtection"),
    ]:
        body = re.search(rf"^    {declaration}\(.*?^    \}}", path.read_text(), re.M | re.S)
        require(body is not None, f"Missing {declaration}")
        source = body[0]
        require("        " + gate in source.splitlines(),
                f"Expected simulator-only exception in {declaration}")
        match = re.search(guard, source)
        require(match is not None, f"Missing complete protection check in {declaration}")
        # Mark the exact rejection branch in SIL. The source conditions and
        # predicate are compiled by Swift against the iOS SDK.
        checked = match[0].replace("{ throw", "{\n            " + marker + "()\n            throw")
        sources.append(source.replace(match[0], checked, 1))
    return """import Foundation
@inline(never) func requireDurableProtection() {}
@inline(never) func requireStorageProtection() {}
enum DurableFile {
    enum Failure: Error { case unchanged }
    #if DEBUG && targetEnvironment(simulator)
    static var protectionRequest: ((UInt64, Bool) -> Void)? { nil }
    #endif
""" + sources[0] + """
}
struct DeviceStorage {
    enum StorageFailure: Error { case load }
    func url(_ file: String) -> URL { URL(fileURLWithPath: file) }
    func unlocked() -> Bool { true }
""" + sources[1] + "\n}\n"


def protection_check(work, debug_path, release_path, prova_path):
    source = work / "FileProtection.swift"
    source.write_text(protection_source())
    for name, path in (("Debug", debug_path), ("Release", release_path), ("Prova", prova_path)):
        settings = app_settings(path)
        require(settings["CONFIGURATION"] == name, f"Wrong protection compiler settings for {name}")
        device = "arm64-apple-ios" + settings["IPHONEOS_DEPLOYMENT_TARGET"]
        for platform, triple in (("iphoneos", device), ("iphonesimulator", device + "-simulator")):
            sdk = subprocess.check_output(["xcrun", "--sdk", platform, "--show-sdk-path"],
                                          text=True, timeout=30).strip()
            sil = subprocess.check_output([
                "xcrun", "swiftc", "-emit-silgen", "-o", "-", "-swift-version", settings["SWIFT_VERSION"].split(".")[0],
                "-sdk", sdk, "-target", triple, *(f"-D{flag}" for flag in flags(settings)), str(source),
            ], text=True, timeout=90)
            for marker in ("requireDurableProtection", "requireStorageProtection"):
                rejection = re.search(r"function_ref @[^\n]*" + marker, sil)
                require(bool(rejection) == (platform == "iphoneos"),
                        f"{name} {platform}: unexpected complete protection check ({marker})")
    print("Complete protection is checked on devices in Debug, Release and Prova")


if __name__ == "__main__":
    action, *arguments = sys.argv[1:]
    if action == "compare":
        compare(*map(Path, arguments))
    elif action == "schemes":
        schemes(Path(arguments[0]))
    elif action == "slice":
        slice_check(Path(arguments[0]), *arguments[1:])
    elif action == "protection":
        protection_check(*map(Path, arguments))
    else:
        raise SystemExit("Expected compare, schemes, slice or protection")
