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
UI_TESTS = "TailtermUITests"
OPTIMIZATIONS = {"-Onone", "-O", "-Osize", "-Ounchecked"}
TEST_FLAGS = {"DEBUG", "TAILTERMTEST"}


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


def driver_settings(log):
    modules = {}
    for line in log.read_text().splitlines():
        if not line.lstrip().startswith("builtin-SwiftDriver -- "):
            continue
        command = shlex.split(line)
        module = command[command.index("-module-name") + 1]
        if module in {RUNNER, UI_TESTS, "TailtermTests"}:
            continue
        forwarded = {"-Xcc", "-Xlinker", "-Xllvm", "-Xassembler"}
        args = [arg for i, arg in enumerate(command[1:], 1)
                if command[i - 1] not in forwarded and arg != "-Xfrontend"]
        conditions = sorted({args[i + 1] if arg == "-D" else arg[2:]
                             for i, arg in enumerate(args) if arg.startswith("-D")})
        settings = dict(
            optimization=next((arg for arg in reversed(args) if arg in OPTIMIZATIONS), "-Onone"),
            conditions=conditions,
            whole_module=any(arg in ("-whole-module-optimization", "-wmo") for arg in args),
        )
        require(module not in modules or settings == modules[module], f"Inconsistent Swift settings: {module}")
        modules[module] = settings
    require({APP, "Machines"} <= modules.keys(), "Missing SwiftDriver settings for Tailterm or Machines")
    return modules


def compare(work):
    release_path = work / "ReleaseSimulator.json"
    prova_path = work / "Prova.json"
    release = app_settings(release_path)
    prova = app_settings(prova_path)
    device = app_settings(work / "ReleaseDevice.json")
    allowed = {}
    manifest = Path(__file__).with_name("prova-settings.tsv")
    for line in manifest.read_text().splitlines():
        key, rule, reason = line.split("\t")
        require(key not in allowed and reason.strip(), f"Missing or duplicate justification for {key}")
        allowed[key] = rule

    expected = {
        "config": ("Release", "Prova"),
        "login": ([], ["PROVA"]),
        "identity": ("tech.intrador.tailterm", "tech.intrador.tailterm.prova"),
        "name": ("Tailterm", "Tailterm Prova"),
        "simulator": ("iphoneos iphonesimulator", "iphonesimulator"),
    }
    for settings in (release, prova):
        require(settings.get("PLATFORM_NAME") == "iphonesimulator", "Compare using the same simulator SDK")
    require(device.get("CONFIGURATION") == "Release" and device.get("PLATFORM_NAME") == "iphoneos",
            "Expected evaluated Release settings for the device")

    # Xcode uses the configuration in build products and intermediates,
    # including inside shell-quoted lists. Preserve every other character.
    def normalize(value, configuration):
        if not isinstance(value, str):
            return value
        component = re.compile(rf"""(^|[/\s"']){configuration}(?=(?:-iphonesimulator|\.build)(?:[/\s"']|$))""")
        return component.sub(r"\g<1><configuration>", value)

    def difference(key, left, right, left_name="Release", right_name="Prova"):
        return (f"{key}: {left_name}={json.dumps(left, ensure_ascii=False)}"
                f" {right_name}={json.dumps(right, ensure_ascii=False)}")

    unexpected = []
    for key in sorted(release.keys() | prova.keys() | allowed.keys()):
        left, right = release.get(key), prova.get(key)
        if key in allowed:
            pair = (" ".join(sorted(left.split())) if allowed[key] == "simulator" and isinstance(left, str)
                    else left, right)
            if allowed[key] == "login":
                pair = (flags(release), flags(prova))
            if pair != expected[allowed[key]]:
                unexpected.append(difference(key, left, right))
        elif left != right and normalize(left, "Release") != normalize(right, "Prova"):
            unexpected.append(difference(key, left, right))
    require(not unexpected, "Unlisted Release / Prova setting differences:\n" + "\n".join(unexpected))

    for key in ("SWIFT_OPTIMIZATION_LEVEL", "SWIFT_COMPILATION_MODE", "SWIFT_ACTIVE_COMPILATION_CONDITIONS",
                "SWIFT_VERSION", "OTHER_SWIFT_FLAGS", "GCC_PREPROCESSOR_DEFINITIONS"):
        if device.get(key) != release.get(key):
            unexpected.append(difference(key, device.get(key), release.get(key), "ReleaseDevice", "ReleaseSimulator"))
    require(not unexpected, "Release device / simulator setting differences:\n" + "\n".join(unexpected))

    for settings in (release, prova, device):
        require(settings.get("SWIFT_OPTIMIZATION_LEVEL") in ("-O", "-Osize"), "Expected optimized Swift")
        require(not TEST_FLAGS.intersection(flags(settings)), "Test flags in an app build")
    for row in json.loads(prova_path.read_text()):
        require(not TEST_FLAGS.intersection(flags(row["buildSettings"])),
                "Test flags in the Prova scheme")

    modules = {name: json.loads((work / f"{name}.swift.json").read_text())
               for name in ("ReleaseDevice", "ReleaseSimulator", "Prova")}
    baseline = modules["ReleaseDevice"]
    require({APP, "Machines"} <= baseline.keys(), "Missing Swift settings in Release for the device")
    for name, targets in modules.items():
        require(targets.keys() == baseline.keys(), f"Swift module inventory differs in {name}")
        for module, settings in targets.items():
            wanted = baseline[module]
            if name == "Prova" and module == APP:
                require("PROVA" not in wanted["conditions"], "Release cannot enable login")
                wanted = dict(wanted, conditions=sorted(wanted["conditions"] + ["PROVA"]))
            if settings != wanted:
                unexpected.append(difference(module, wanted, settings, "ReleaseDevice", name))
    require(not unexpected, "Swift compiler setting differences:\n" + "\n".join(unexpected))
    for module, settings in baseline.items():
        require(settings["optimization"] in ("-O", "-Osize"), f"Unoptimized Swift module {module}")
        require(not TEST_FLAGS.intersection(settings["conditions"]), f"Test flags in {module}")
    print("Release and Prova settings match within the allowlist. Only the Prova app enables login.")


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
    targets = test.findall("./Testables/TestableReference")
    require(len(targets) == 2 and
            {(row.get("skipped"), row.find("BuildableReference").get("BlueprintName"))
             for row in targets} == {("NO", RUNNER), ("NO", UI_TESTS)},
            "TailtermProva must offer both UI test bundles")
    require({entry.find("BuildableReference").get("BlueprintName") for entry in entries
             if entry.get("buildForTesting") == "YES"} == {APP, RUNNER, UI_TESTS},
            "TailtermProva must build the app and both UI test bundles for testing")
    examples = next(row for row in targets if row.find("BuildableReference").get("BlueprintName") == UI_TESTS)
    skipped = [row.get("Identifier", "") for row in examples.findall("./SkippedTests/Test")]
    require(skipped and all(re.fullmatch(r"\w+/test\w+", method) and not re.search(r"_P\d+$", method)
                            for method in skipped),
            "Skip individual Debug examples while keeping feature tests selectable")
    print("Tailterm archives Release, and TailtermProva offers both UI test bundles in Prova")


def slice_check(path, kind, arch):
    with path.open("rb") as file:
        libraries = plistlib.load(file)["AvailableLibraries"]
    require(len(libraries) == 1, f"Expected exactly one transport slice for {kind}")
    info = libraries[0]
    variant = "simulator" if kind == "simulator" else None
    require(info["SupportedPlatform"] == "ios" and info.get("SupportedPlatformVariant") == variant
            and info["SupportedArchitectures"] == [arch], f"Wrong transport destination for {kind}")
    print(f"Transport slice: {kind}, {arch}")


# These two complete functions are the policy for the simulator exception.
# Validate the original Swift before marking the rejection in the SIL harness.
EXPECTED_PROTECT = """    public static func protect(_ url: URL, directory: Bool) throws {
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: directory ? 0o700 : 0o600], ofItemAtPath: url.path)
        #if os(iOS)
        var file = url
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try file.setResourceValues(flags)
        let requested: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try manager.setAttributes(requested, ofItemAtPath: url.path)
        file.removeAllCachedResourceValues()
        #if targetEnvironment(simulator)
        #if DEBUG
        let attributes = try manager.attributesOfItem(atPath: file.path)
        guard let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { throw Failure.unchanged }
        protectionRequest?(inode, requested[.protectionKey] as? FileProtectionType == .complete)
        #endif
        #else
        let attributes = try manager.attributesOfItem(atPath: file.path)
        guard attributes[.protectionKey] as? FileProtectionType == .complete else { throw Failure.unchanged }
        #endif
        guard try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
        else { throw Failure.unchanged }
        #endif
    }"""
EXPECTED_PROBE = """    private func probe(_ file: String) throws {
        let marker = url(file)
        guard unlocked() else { throw StorageFailure.load }
        #if !targetEnvironment(simulator)
        guard try FileManager.default.attributesOfItem(atPath: marker.path)[.protectionKey]
            as? FileProtectionType == .complete else { throw StorageFailure.load }
        #endif
        _ = try Data(contentsOf: marker)
    }"""


def protection_source(ios=IOS):
    sources = {}
    for file, declaration, expected, predicate, failure, module, header in [
        ("Packages/Machines/Sources/Machines/DurableFile.swift", "public static func protect", EXPECTED_PROTECT,
         "attributes[.protectionKey] as? FileProtectionType == .complete", "Failure.unchanged",
         "Machines", """enum DurableFile {
    enum Failure: Error { case unchanged }
    #if DEBUG && targetEnvironment(simulator)
    static var protectionRequest: ((UInt64, Bool) -> Void)? { nil }
    #endif
"""),
        ("App/Protection/DeviceStorage.swift", "private func probe", EXPECTED_PROBE,
         "as? FileProtectionType == .complete", "StorageFailure.load",
         APP, """struct DeviceStorage {
    enum StorageFailure: Error { case load }
    func url(_ file: String) -> URL { URL(fileURLWithPath: file) }
    func unlocked() -> Bool { true }
"""),
    ]:
        body = re.search(rf"^    {declaration}\(.*?^    \}}", (ios / file).read_text(), re.M | re.S)
        require(body is not None and body[0] == expected, f"Unexpected protection function: {declaration}")
        rejection = predicate + " else { throw " + failure + " }"
        marked = body[0].replace(rejection, predicate + " else {\n            requireCompleteProtection()\n"
                                 + "            throw " + failure + "\n        }", 1)
        prelude = """import Foundation
@inline(never) func requireCompleteProtection() {}
"""
        sources[module] = prelude + header + marked + "\n}\n"
    return sources


def protection_check(work):
    sources = protection_source()
    for module, source in sources.items():
        (work / f"Protection{module}.swift").write_text(source)
    sdks = {platform: subprocess.check_output(["xcrun", "--sdk", platform, "--show-sdk-path"],
                                              text=True, timeout=30).strip()
            for platform in ("iphoneos", "iphonesimulator")}
    for name, receipt in (("Debug", "DebugDevice"), ("Release", "ReleaseDevice"), ("Prova", "Prova")):
        settings = app_settings(work / f"{receipt}.json")
        require(settings["CONFIGURATION"] == name, f"Wrong protection compiler settings for {name}")
        modules = json.loads((work / f"{receipt}.swift.json").read_text())
        device = "arm64-apple-ios" + settings["IPHONEOS_DEPLOYMENT_TARGET"]
        for platform, triple in (("iphoneos", device), ("iphonesimulator", device + "-simulator")):
            for module in sources:
                sil = subprocess.check_output([
                    "xcrun", "swiftc", "-emit-silgen", "-o", "-", "-swift-version",
                    settings["SWIFT_VERSION"].split(".")[0], "-sdk", sdks[platform], "-target", triple,
                    *(f"-D{flag}" for flag in modules[module]["conditions"]), str(work / f"Protection{module}.swift"),
                ], text=True, timeout=90)
                rejection = re.search(r"function_ref @[^\n]*requireCompleteProtection", sil)
                require(bool(rejection) == (platform == "iphoneos"),
                        f"{name} {platform}: unexpected complete protection check ({module})")
    print("Complete protection is checked on devices in Debug, Release and Prova")


if __name__ == "__main__":
    action, *arguments = sys.argv[1:]
    if action == "compare":
        compare(Path(arguments[0]))
    elif action == "compiler-settings":
        print(json.dumps(driver_settings(Path(arguments[0]))))
    elif action == "schemes":
        schemes(Path(arguments[0]))
    elif action == "slice":
        slice_check(Path(arguments[0]), *arguments[1:])
    elif action == "protection":
        protection_check(Path(arguments[0]))
    else:
        raise SystemExit("Expected compare, compiler-settings, schemes, slice or protection")
