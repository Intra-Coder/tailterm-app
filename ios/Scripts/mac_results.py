"""One CI snapshot per ref. Plan before generating the project, reconcile even after cancellation."""
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys

from ui_selection import ROOT, RECORDINGS, clips, marked, owners, shares_code
from simulator import select

# UI and composition tests launch the app. Narrow only hosted tests with a known boundary.
APP = "WorkspaceLayout Machines Drafts KeySettings FileListing FileBrowser Access TransportBridge TailtermKit"
UI = set("""MachineUITests WorkspaceUITests ListStateUITests ManualNoticeUITests PreferenceFailureUITests
ProtectionUITests ConnectionUITests FilesUITests WorkspaceWindowUITests HomonymUITests RemovalUITests SessionUITests ProtectionInterruption""".split())
MODULES = {name: APP for name in UI}
MODULES.update({
    "ConnectionGalleryTests": APP, "DeviceCompositionTests": APP, "RecoveryScreenTests": APP,
    "SlowDeviceTests": APP, "DeviceStorageTests": APP,
    # The test server refreshes the list of the app. The visit to Files has the errors of FileBrowser.
    "BridgeTests": APP, "ConnectionTests": "Access FileBrowser",
    "ConnectionScenesTests": APP, "ConnectionWindowTests": APP, "EndedShellTests": APP,
    "QuestionDropTests": APP, "PreferenceTests": APP,
    # Files logs in, reads the list and shares the storage of the app, so each one needs all of it.
    "ReopeningTests": APP, "FilesAccessTests": APP, "FilesBridgeTests": APP, "FilesCompositionTests": APP,
    "FilesGalleryTests": APP, "FilesLoginTests": APP, "FilesNoticeTests": APP, "FilesWindowsTests": APP,
    # Shell and TerminalInput stay out of APP: their manifests name SwiftTerm, so any change there runs every class.
    "InputPromiseTests": APP, "ListGalleryTests": APP, "SessionGalleryTests": APP, "SessionLoginTests": APP,
    "SessionRowTests": APP, "SessionTableTests": APP, "SessionTests": APP, "SessionWindowsTests": APP,
    "SeedQuestionTests": APP,
    "SystemResolverTests": APP,
    "SeedQuestionSheetTests": APP,
    "ListAskerTests": APP,
    "WorkspaceTests": "WorkspaceLayout Machines Access TransportBridge FileBrowser FileListing Drafts KeySettings",
    "publishedVectors": "Drafts",
})
SUPPORT = {"ios/AppTests/MachineFixture.swift", "ios/AppTests/ScriptedTerminal.swift", "ios/UITests/ClipRecording.swift",
           "ios/UITests/RenderedContrast.swift", "ios/UITests/TestSignal.swift"}
GALLERIES = {"ConnectionGalleryTests", "FilesGalleryTests", "ListGalleryTests", "SessionGalleryTests"}
MEDIA = (UI - {"ProtectionInterruption"}) | GALLERIES
# Prova runs separately on a fresh simulator, with the full app and no cached passes.
PROVA = {"ios/AppTests/Prova/ProvaUITests.swift": APP}


def source(name):
    if name == "publishedVectors":
        return "ios/Packages/Drafts/Tests/DraftsTests/PlatformTests.swift"
    folder = "UITests" if name in UI and name != "ProtectionInterruption" else "AppTests"
    if folder == "AppTests" and name.startswith("Files"):
        folder += "/Files"
    return f"ios/{folder}/{name}.swift"


def inputs():
    paths = subprocess.check_output(["git", "ls-files", "-z", "--", "ios", "contracts/Transport",
                                     "app/src/main/assets/fonts", ".github/workflows/ios.yml"], cwd=ROOT)
    return {p: (ROOT / p).read_bytes() for p in paths.decode().split("\0") if p}


def methods(files):
    result = {}
    for name in MODULES:
        text = files.get(source(name), b"").decode()
        names = re.findall(r"^ +(?:@MainActor )?func (test\w+)\(", text, re.M)
        names += re.findall(r"^ *(?:@MainActor )?@Test(?:\(.*\))?\s+func (\w+)\(", text, re.M)
        if names:
            result[name] = sorted(names)
    return result


def recognized(files):
    tests = {p for p in files if p.startswith(("ios/UITests/", "ios/AppTests/"))}
    if tests != SUPPORT | PROVA.keys() | {source(n) for n in MODULES if n != "publishedVectors"}:
        return False
    if set(methods(files)) != set(MODULES):
        return False
    for p in tests:
        text = files[p].decode()
        suites = re.findall(r"\bclass (\w+)\s*:\s*XCTestCase|\bstruct (\w+Tests)\b", text)
        if [a or b for a, b in suites] != ([] if p in SUPPORT else [Path(p).stem]):
            return False
        if p in SUPPORT and re.search(r"@Test\b|\bfunc test\w*\(", text):
            return False
    known = {clip for names in RECORDINGS.values() for clip in names}
    found = set().union(*(marked(files[p].decode()) for p in tests if p.startswith("ios/UITests/")))
    return known == found and all(len(owners(c)) == 1 for c in known)


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def dependencies(files, modules):
    pending, seen = modules.split(), set()
    while pending:
        module = pending.pop()
        if module in seen:
            continue
        seen.add(module)
        manifest = files[f"ios/Packages/{module}/Package.swift"].decode()
        paths = re.findall(r'\.package\(path: "\.\./(\w+)"\)', manifest)
        if len(paths) != manifest.count(".package("):
            raise ValueError("unrecognized package dependency")
        pending.extend(paths)
    return seen


def app_sources(files):
    """Index the app's types, extensions and free functions, including simulator-only code."""
    index = {}
    for path, data in files.items():
        if path.startswith("ios/App/") and path.endswith(".swift"):
            declaration = (r"^(?:@\w+ )?(?:(?:public|final|internal|nonisolated) )?"
                           r"(?:class|struct|enum|func|extension|protocol|typealias|var|let) (\w+)")
            for name in re.findall(declaration, data.decode(), re.M):
                index.setdefault(name, set()).add(path)
    return index


def required_modules(files, name, index=None):
    # This walk can disprove a narrow declaration. It cannot prove the absence of
    # dynamic dispatch or implicit Swift dependencies, so complex suites use APP.
    if name in UI:
        return set(APP.split())
    index = app_sources(files) if index is None else index
    pending, visited, required = [source(name)], set(), set()
    while pending:
        path = pending.pop()
        if path in visited:
            continue
        visited.add(path)
        text = files[path].decode()
        required.update(re.findall(r"\bimport\s+(\w+)", text))
        for symbol in set(re.findall(r"\b\w+\b", text)) & index.keys():
            pending.extend(index[symbol] - visited)
    return required.intersection(APP.split())


def shared(path, data):
    text = data.decode()
    if path.startswith("ios/UITests/"):
        return shares_code(path, text)
    # Hosted suites also use Swift Testing. Private fixtures and extensions of
    # their own suite stay local. Other top-level declarations are shared.
    for line in text.splitlines():
        if not line or line.startswith((" ", "//", "#", "import ", "@testable import ", "private ", "@MainActor")):
            continue
        if line.startswith(("final class " + Path(path).stem + ":", "struct " + Path(path).stem + " ",
                            "@Suite struct " + Path(path).stem + " ", "extension " + Path(path).stem + " ",
                            "@Test func publishedVectors(", "}")):
            continue
        return True
    return False


def keys(files, xcode, family, runtime):
    # Include the inventory even for excluded modules. New, removed and renamed files invalidate all.
    common = [xcode, sorted(files)]
    modules, tests = {}, {}
    standalone = {source(n): n for n in MODULES}
    for path, data in sorted(files.items()):
        entry = (path, hashlib.sha256(data).hexdigest())
        package = re.fullmatch(r"ios/Packages/(\w+)/Sources/.+\.swift", path)
        if package and package[1] in APP.split() and package[1] != "TailtermKit":
            modules.setdefault(package[1], []).append(entry)
        elif path in standalone and not shared(path, data):
            tests[standalone[path]] = entry
        else:
            common.append(entry)
    base = digest(common)
    result = {"Release": digest([base, modules])}
    index = app_sources(files)
    for name, roots in MODULES.items():
        closure = dependencies(files, roots)
        if roots != APP and not required_modules(files, name, index) <= closure:
            closure = dependencies(files, APP)
        closure = sorted(closure)
        result[name] = digest([base, family, runtime, name, tests.get(name), [modules.get(m) for m in closure]])
    return result


def save(path, ref, record):
    value = {"scope": ref, **record}
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps({"value": value, "checksum": digest(value)}))
    temp.replace(path)


def read(path, ref):
    try:
        record = json.loads(path.read_text())
        value = record["value"]
        if (record["checksum"] == digest(value) and value["scope"] == ref
                and isinstance(value["passes"], dict) and isinstance(value["failures"], list)
                and all(isinstance(n, str) for n in value["failures"])
                and all(isinstance(pair, list) and len(pair) == 2 and isinstance(pair[0], str)
                        and re.fullmatch(r"\d+", pair[1]) for pair in value["passes"].values())):
            return value
    except (OSError, ValueError, KeyError, TypeError, RecursionError):
        pass
    return {"passes": {}, "failures": []}


# Per-method exceptions. A declared skip satisfies this run on that family only.
# Never persist even a partial approval for a class containing a skipped method.
NOT_APPLICABLE = {
    ("iPhone", "FilesUITests", "testFilesWidths"),
    ("iPhone", "FilesUITests", "testNoRowIsTheCurrentOneWhileInDoubt"),
    ("iPhone", "FilesUITests", "testProtectionNoticeBesideAnOpenFolder"),
    ("iPhone", "ConnectionUITests", "testNoRowIsTheCurrentOneWhileInDoubt"),
    ("iPhone", "SessionTests", "testATurnAsksForTheKeyboardAgain"),
    ("iPhone", "SessionUITests", "testTheKeyboardOfTheIPadLeavesTheExtraKeysWhole"),
}


def outcomes(log, expected, family):
    """Require the complete method roster AND the suite terminator. A retry cannot erase a failure."""
    started, ended, bad, seen = set(), set(), set(), {}
    skipped = set()
    swift = None
    for line in log.splitlines():
        line = line.strip("\u200b")
        if match := re.match(r"Test Suite '(\w+)' (started|passed|failed) at ", line):
            name, state = match.groups()
        elif match := re.match(r"[◇✔✘] Suite (\w+) (started|passed|failed)\b", line):
            name, state = match.groups()
            swift = name if state == "started" else None
        elif match := re.match(r"Test Case '-\[(Tailterm(?:UI)?Tests)\.(\w+) (\w+)\]' (\w+)", line):
            target, name, method, state = match.groups()
            if state == "skipped" and (family, name, method) in NOT_APPLICABLE:
                skipped.add(name)
                seen.setdefault(name, []).append(method)
            elif state not in ("started", "passed"):
                bad.add(name)
            if target != target_for(name) or name not in started:
                bad.add(name)
            if state == "passed":
                seen.setdefault(name, []).append(method)
            continue
        elif match := re.match(r"[◇✔✘↷] Test (\w+)\(.*?\)(?: with \d+ test cases)? (started|passed|failed|skipped)\b", line):
            method, state = match.groups()
            name = swift or method
            if state == "passed":
                seen.setdefault(name, []).append(method)
            if state in ("failed", "skipped"):
                bad.add(name)
            if swift:
                continue
        else:
            continue
        if state == "started":
            if name in started:
                bad.add(name)
            started.add(name)
        elif state == "passed" and name in started:
            ended.add(name)
        else:
            bad.add(name)
    complete = {n for n in ended - bad if n in expected and sorted(seen.get(n, [])) == expected[n]}
    return complete - skipped, complete & skipped


def target_for(name):
    return "TailtermUITests" if name in UI or name.endswith("UITests") else "TailtermTests"


media_for = runpy.run_path(str(Path(__file__).with_name("extract-sheets.py")))["media_for"]


def batch(folder, family, names, complete):
    folder.mkdir(exist_ok=True)
    (folder / ("classes-" + family)).write_text(",".join(sorted(names)))
    media = sorted(name for name in names & MEDIA if media_for(family, [name]))
    (folder / ("ui-classes-" + family)).write_text(",".join(media))
    movies = RECORDINGS[family] if complete else clips(sorted(names & UI), family)
    (folder / ("ui-clips-" + family)).write_text(",".join(movies))
    minimum = sum(item.endswith(".png") for item in media_for(family, media))
    (folder / ("minimum-" + family)).write_text(str(minimum))
    args = []
    if not complete:
        for name in sorted(names):
            identifier = name + "()" if name == "publishedVectors" else name
            args.append(f"-only-testing:{target_for(name)}/{identifier}\n")
    (folder / ("arguments-" + family)).write_text("".join(args))
    return media


def plan(output, files, xcode, inventory, previous, full, selected=None):
    if selected and selected not in RECORDINGS:
        raise ValueError("Unknown device family")
    families = [selected] if selected else RECORDINGS
    current, reused, media = {}, {}, {}
    supported = recognized(files)
    for family in families:
        kind, runtime = select(inventory, family)
        system = next(r for r in inventory["runtimes"] if r["identifier"] == runtime)
        (output / ("device-" + family)).write_text(kind + " " + runtime)
        try:
            hashes = keys(files, xcode, family, [kind, runtime, system["version"], system.get("buildversion")])
        except (KeyError, ValueError):
            supported = False
            hashes = dict.fromkeys([*MODULES, "Release"], None)
        current["Release"] = hashes.pop("Release")
        current.update({family + "/" + n: key for n, key in hashes.items()})
    current["Debug"] = digest([current["Release"], "Debug"])
    if supported and not full:
        for name, pair in previous["passes"].items():
            if current.get(name) == pair[0]:
                reused[name] = pair
    pending = current.keys() - reused.keys()
    if "Debug" in pending:
        (output / "debug").touch()
    if "Release" in pending:
        (output / "release").touch()
    for family in families:
        names = {name for name in MODULES if family + "/" + name in pending}
        first = {n for n in names if supported and family + "/" + n in previous["failures"]}
        media[family] = []
        for phase, group in [("first", first), ("rest", names - first)]:
            if group:
                media[family] += batch(output / phase, family, group, group == MODULES.keys())
    (output / "ui-classes").write_text(";".join(f + ":" + ",".join(ns) for f, ns in media.items() if ns))
    (output / "plan.json").write_text(json.dumps(dict(keys=current, reused=reused, supported=supported,
                                                     expected=methods(files))))
    print("Executar:", ", ".join(sorted(pending)) or "nada", flush=True)
    print("Reaproveitar:", ", ".join(sorted(reused)) or "nada", flush=True)


def swift_failures(text):
    suites = re.findall(r"^✘ Suite (\w+) failed\b", text, re.M)
    standalone = re.findall(r"^✘ Test (publishedVectors)\(\) failed\b", text, re.M)
    return set(suites + standalone)


def failed_classes(text):
    failed = re.findall(r"^Test Suite '(\w+)' failed\b", text, re.M)
    failed += re.findall(r"^Test Case '-\[\w+\.(\w+) \w+\]' failed\b", text, re.M)
    return set(failed) | swift_failures(text.replace("\u200b", ""))


def failed_batch(folder, family):
    # xcodebuild also exits 65 for infrastructure errors. Only accept that
    # status as a test failure when every scheduled class is accounted for.
    text = (folder / (family + ".log")).read_text(errors="replace")
    names = set((folder / ("classes-" + family)).read_text().split(","))
    plan = json.loads((folder.parent / "plan.json").read_text())
    complete, skipped = outcomes(text, plan["expected"], family)
    failed = names & failed_classes(text)
    # An XCTest assertion cannot explain a separate Swift Testing run failure.
    swift = text.replace("\u200b", "")
    if "«unknown» recorded an issue" in swift:
        sys.exit(1)
    if re.search(r"^✘ Test run\b.*\bfailed\b", swift, re.M) and not names & swift_failures(swift):
        sys.exit(1)
    infrastructure = re.search(r"^(?:xcodebuild|simctl): error:", text, re.M)
    if infrastructure or not plan["supported"] or not failed or names - complete - skipped - failed:
        sys.exit(1)
    media = (names - failed) & MEDIA
    print(sum(item.endswith(".png") for item in media_for(family, media)))


def collect(output, plan, run):
    passes = dict(plan["reused"])
    if (output / "release-ok").exists():
        passes["Release"] = [plan["keys"]["Release"], run]
    exempt, failed_tests = set(), set()
    for family in RECORDINGS:
        for log in output.glob("*/" + family + ".log"):
            # Never combine claims from separate invocations. The shell seals a
            # batch after checking the exit status, recorder, export and count.
            text = log.read_text(errors="replace")
            scheduled = set((log.parent / ("classes-" + family)).read_text().split(","))
            # Prioritize the actual failure, even in an unsealed batch.
            failed = failed_classes(text)
            failed_tests.update(family + "/" + name for name in scheduled.intersection(failed))
            if not (log.parent / ("ok-" + family)).is_file():
                continue
            complete, skipped = outcomes(text, plan["expected"], family)
            sheets_ok = (log.parent / ("sheets-ok-" + family)).is_file()
            inventory = log.parent / ("printed-" + family)
            printed = set(inventory.read_text().splitlines()) if inventory.is_file() else set()
            for name in (scheduled & (complete | skipped)) - failed:
                if name in MEDIA and not sheets_ok and not media_for(family, [name]) <= printed:
                    continue
                key = family + "/" + name
                if name in skipped:
                    exempt.add(key)
                else:
                    passes[key] = [plan["keys"][key], run]
    if (output / "debug-started").exists():
        passes.pop("Debug", None)
    if (output / "debug-ok").exists():
        passes["Debug"] = [plan["keys"]["Debug"], run]
    failures = sorted(plan["keys"].keys() - passes.keys() - exempt)
    return {"passes": passes, "failures": failures}, exempt, sorted(failed_tests)


def finish(output, cache, ref):
    plan = json.loads((output / "plan.json").read_text())
    run = os.environ["GITHUB_RUN_ID"]
    family = os.environ.get("FAMILY")
    if family and (family not in RECORDINGS or
                   set(plan["keys"]) != {"Release", "Debug", *(family + "/" + n for n in MODULES)}):
        sys.exit("Incomplete device plan")
    result, exempt, failed_tests = collect(output, plan, run)
    if not plan["supported"]:
        # A new layout runs the unfiltered scheme. Only xcodebuild judges it, never certify it for reuse.
        result = {"passes": {}, "failures": []}
    save(cache, ref, dict(result, failures=failed_tests or result["failures"]))
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print("### iOS · resultados por aparelho", file=summary)
        for group in ("Release", "Debug", *RECORDINGS):
            grouped = {}
            for name in sorted(plan["keys"]):
                if name.split("/")[0] == group and name not in result["failures"] and name not in exempt:
                    origin = plan["reused"].get(name, [None, run])[1]
                    grouped.setdefault(origin, []).append(name.split("/")[-1])
            for origin, names in grouped.items():
                url = f'{os.environ["GITHUB_SERVER_URL"]}/{os.environ["GITHUB_REPOSITORY"]}/actions/runs/{origin}'
                label = "Executadas" if origin == run else "Reaproveitadas"
                print(f"\n**{group}** · [{label}]({url}) — {', '.join(names)}", file=summary)
        if exempt:
            print("\nPulos declarados neste aparelho, sem aprovação — " + ", ".join(sorted(exempt)), file=summary)
        if not plan["supported"]:
            print("\nSuíte sem filtro. Inventário desconhecido, sem gravar aprovações.", file=summary)
        if result["failures"]:
            print("\nSem aprovação — " + ", ".join(result["failures"]), file=summary)
            sys.exit("Missing complete results: " + ", ".join(result["failures"]))


if __name__ == "__main__":
    if sys.argv[1] == "failed-batch":
        failed_batch(Path(sys.argv[2]), sys.argv[3])
        sys.exit(0)
    action, directory = sys.argv[1:]
    output = Path(directory)
    cache = Path(os.environ["MAC_RESULTS"])
    ref = os.environ["GITHUB_REF"]
    if action == "plan":
        inventory = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "-j"]))
        xcode = subprocess.check_output(["xcodebuild", "-version"], text=True).strip()
        try:
            files = inputs()
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            print("::warning::Cannot identify inputs, running unfiltered:", error)
            files = {}
        plan(output, files, xcode, inventory, read(cache, os.environ.get("MAC_SCOPE") or ref), os.environ.get("FULL") == "true",
             os.environ.get("MAC_FAMILY"))
    elif action == "finish":
        finish(output, cache, ref)
