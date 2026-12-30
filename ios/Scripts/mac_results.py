"""One CI snapshot per ref. Plan before generating the project, reconcile even after cancellation."""
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import time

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
# Prova runs separately on a fresh simulator, with the full app and no cached passes.
PROVA = {"ios/AppTests/Prova/ProvaUITests.swift": APP}
SUPPORT = {"ios/AppTests/MachineFixture.swift", "ios/AppTests/ScriptedTerminal.swift", "ios/UITests/ClipRecording.swift",
           "ios/UITests/RenderedContrast.swift", "ios/UITests/SheetDrag.swift",
           "ios/UITests/SheetScroll.swift", "ios/UITests/TestSignal.swift"}
GALLERIES = {"ConnectionGalleryTests", "FilesGalleryTests", "ListGalleryTests", "SessionGalleryTests"}
MEDIA = (UI - {"ProtectionInterruption"}) | GALLERIES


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
    if known != found or any(len(owners(c)) != 1 for c in known):
        return False
    try:
        dependency_closures(files)
    except (KeyError, ValueError):
        return False
    return True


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


def dependency_closures(files):
    index = app_sources(files)
    closures = {}
    for name, roots in MODULES.items():
        closure = dependencies(files, roots)
        if roots != APP and not required_modules(files, name, index) <= closure:
            closure = dependencies(files, APP)
        closures[name] = sorted(closure)
    return closures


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
    # The tests of TerminalInput run on the iPhone simulator. Its sources are in `base`.
    result = {"Release": digest([base, modules]), "Terminal": digest([base, family, runtime, "Terminal"])}
    for name, closure in dependency_closures(files).items():
        result[name] = digest([base, family, runtime, name, tests.get(name), [modules.get(m) for m in closure]])
    return result


def device_keys(hashes, family):
    release = hashes["Release"]
    return {"Release": release, "Debug": digest([release, "Debug"]),
            **({"Terminal": hashes["Terminal"]} if family == "iPhone" else {}),
            **{family + "/" + name: hashes[name] for name in MODULES}}


def reported_failures(records):
    return {name for record in records for name in record["failures"]}


def reusable_passes(current, records, failed):
    # A part can have rerun a class with no cache while a sibling still has
    # an older approval. Schedule that class again regardless of receipt order.
    return {name: pair for record in records for name, pair in record["passes"].items()
            if name != "Prova" and name not in failed and current.get(name) == pair[0]
            and record.get("skips", {}).get(name, []) == declared_skips(name)}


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
                and isinstance(value.get("skips", {}), dict)
                and all(isinstance(names, list) and all(isinstance(n, str) for n in names)
                        for names in value.get("skips", {}).values())
                and all(isinstance(n, str) for n in value["failures"])
                and all(isinstance(pair, list) and len(pair) == 2 and isinstance(pair[0], str)
                        and re.fullmatch(r"\d+", pair[1]) for pair in value["passes"].values())):
            return value
    except (OSError, ValueError, KeyError, TypeError, RecursionError):
        pass
    return {"passes": {}, "failures": []}


# Per-method exceptions. A declared skip satisfies this run on that family only.
# A receipt names the tests that were skipped, and counts only while they are the ones declared here.
NOT_APPLICABLE = {
    ("iPhone", "FilesUITests", "testFilesWidths"),
    ("iPhone", "FilesUITests", "testNoRowIsTheCurrentOneWhileInDoubt"),
    ("iPhone", "FilesUITests", "testProtectionNoticeBesideAnOpenFolder"),
    ("iPhone", "FilesUITests", "testSwitchingToSessionKeepsTheOpenFolder"),
    ("iPhone", "ConnectionUITests", "testDisconnectClearsTheSelectedMachineInTheSidebar"),
    ("iPhone", "ConnectionUITests", "testNoRowIsTheCurrentOneWhileInDoubt"),
    ("iPhone", "SessionTests", "testATurnAsksForTheKeyboardAgain"),
    ("iPhone", "SessionUITests", "testTheKeyboardOfTheIPadLeavesTheExtraKeysWhole"),
    ("iPhone", "ListStateUITests", "testResizeWhileSearching"),
    ("iPhone", "WorkspaceUITests", "testDesignWidths"),
    ("iPhone", "WorkspaceWindowUITests", "testTheQuestionIsShownAndPassesOn"),
    ("iPhone", "WorkspaceWindowUITests", "testTheWindowWithAnEditHearsAboutTheRemoval"),
    ("iPad", "RemovalUITests", "testBothWaysOutOfTheList"),
    ("iPhone", "ConnectionUITests", "testTrustInAThirdOfTheWindow"),
    ("iPhone", "FilesUITests", "testChoosingFromTheSidebarKeepsTheSession"),
}


def declared_skips(key):
    """The tests that `family/Class` skips, sorted. Release, Debug and Prova have none."""
    family, _, name = key.partition("/")
    return sorted(method for device, owner, method in NOT_APPLICABLE if (device, owner) == (family, name))


def skipped_tests(log, family):
    """The declared skips that a log reports, for each class."""
    found = {}
    pattern = r"^\u200b*Test Case '-\[Tailterm(?:UI)?Tests\.(\w+) (\w+)\]' skipped\b"
    for name, method in re.findall(pattern, log, re.M):
        if (family, name, method) in NOT_APPLICABLE:
            found.setdefault(name, set()).add(method)
    return {name: sorted(methods) for name, methods in found.items()}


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


# Seconds that each class took on the arm64 runners.
TIMES = {
    "iPhone": {
        "HomonymUITests": 505, "ConnectionUITests": 392, "PreferenceFailureUITests": 248, "ListStateUITests": 210,
        "ManualNoticeUITests": 188, "ProtectionUITests": 178, "MachineUITests": 99, "ProtectionInterruption": 73,
        "SessionRowTests": 61, "WorkspaceUITests": 59, "SessionTests": 43, "ConnectionGalleryTests": 43,
        "BridgeTests": 31, "SessionGalleryTests": 24, "SessionTableTests": 14, "FilesGalleryTests": 13,
        "WorkspaceWindowUITests": 0,
        # No complete green run yet: these leave room for what did not finish or did not exist.
        "RemovalUITests": 900, "FilesUITests": 330, "SessionUITests": 300,
        # Estimated from the number of tests, not yet measured.
        "FilesWindowsTests": 20, "ReopeningTests": 15,
    },
    "iPad": {
        # Removal is the figure of the iPhone: the iPad run stopped before its end.
        "RemovalUITests": 900, "HomonymUITests": 795, "PreferenceFailureUITests": 317, "ConnectionUITests": 315,
        "ListStateUITests": 306, "MachineUITests": 190, "ProtectionUITests": 164, "ManualNoticeUITests": 129,
        "ProtectionInterruption": 76, "BridgeTests": 35, "ConnectionGalleryTests": 90,
        # The figure of the iPhone, not yet measured on the iPad.
        "FilesGalleryTests": 13, "SessionGalleryTests": 24, "SessionTableTests": 14,
        # Not yet measured on the iPad.
        "WorkspaceUITests": 300, "WorkspaceWindowUITests": 300,
        # Estimated from the number of tests, not yet measured.
        "FilesUITests": 540, "SessionUITests": 360, "SessionTests": 40, "SessionRowTests": 30,
        "FilesWindowsTests": 20, "ReopeningTests": 15,
    },
}
# The other hosted classes of today take about a second each.
for name in """ConnectionScenesTests ConnectionTests ConnectionWindowTests DeviceCompositionTests
DeviceStorageTests EndedShellTests FilesAccessTests FilesBridgeTests FilesCompositionTests
FilesLoginTests FilesNoticeTests InputPromiseTests ListAskerTests ListGalleryTests PreferenceTests
QuestionDropTests RecoveryScreenTests SeedQuestionSheetTests SeedQuestionTests SessionLoginTests
SessionWindowsTests SlowDeviceTests SystemResolverTests WorkspaceTests publishedVectors""".split():
    for times in TIMES.values():
        times.setdefault(name, 5)
# A class without a number is new: it counts as a long one, and the summary names it.
UNMEASURED_UI, UNMEASURED = 10 * 60, 90
# From the start of the build step to the first test, and the share of it that only Release takes.
# The first job, which also does what ONCE names, reached its first test after 51 minutes on the iPhone and 28 on the
# iPad, on a slow Mac. SETUP, PROVA_SECONDS and TERMINAL_SECONDS add up to that. The other jobs take SETUP - RELEASE.
SETUP, RELEASE = {"iPhone": 20 * 60, "iPad": 13 * 60}, {"iPhone": 7 * 60, "iPad": 3 * 60}
# Building and running the tests of TerminalInput, on the iPhone only.
TERMINAL_SECONDS = 15 * 60
# A job should end by TARGET. CAP limits the Macs of each device: `ios.yml` declares that many outputs and
# receipts, and `mac_selection.py` looks for as many. When nothing fits TARGET, another Mac that saves less
# than GAIN is not asked for.
TARGET, GAIN = 45 * 60, 5 * 60
CAP = {"iPhone": 6, "iPad": 6}


# What only the first job of a device does and proves, such as a build that is the same in every job.
# `macos` asks for each of them, on both devices but for Terminal, the tests of TerminalInput, which only
# the iPhone runs. A workflow step for one of them runs if matrix.part == 1.
ONCE = frozenset({"Release", "Debug", "Prova", "Terminal"})


def once(family):
    return ONCE if family == "iPhone" else ONCE - {"Terminal"}


# Prova installs and tests the app on both devices. The first iPhone job also
# builds the configurations whose Swift compiler settings are compared.
PROVA_SECONDS = {"iPhone": 16 * 60, "iPad": 15 * 60}


def seconds(family, name):
    ui = name in UI or name.endswith("UITests")
    return TIMES[family].get(name, UNMEASURED_UI if ui else UNMEASURED)


def estimate(family, pending):
    """Seconds of the build step of one job that runs `pending`."""
    if not pending:
        return 0
    names = pending - ONCE
    return ((SETUP[family] if "Release" in pending else SETUP[family] - RELEASE[family])
            + (PROVA_SECONDS[family] if "Prova" in pending else 0)
            + (TERMINAL_SECONDS if "Terminal" in pending else 0)
            + sum(seconds(family, n) for n in names))


def share(family, pending, modules, jobs):
    """Longest first to the lighter job, then the classes without a number, then those not pending."""
    parts = [set(once(family)), *(set() for _ in range(jobs - 1))]
    cost = [SETUP[family] - RELEASE[family]] * jobs
    cost[0] = estimate(family, pending & ONCE) or cost[0]
    measured = TIMES[family]
    for names in (modules & pending, modules - pending):
        for name in sorted(names, key=lambda n: (n not in measured, -seconds(family, n), n)):
            if name in pending:
                lighter = min(range(jobs), key=lambda i: (cost[i], len(parts[i]), i))
                cost[lighter] += seconds(family, name)
            else:
                lighter = min(range(jobs), key=lambda i: (len(parts[i]), i))
            parts[lighter].add(name)
    return parts


def split(family, pending, modules=None):
    """Give every class, pending or not, to exactly one job. The first job proves ONCE.

    As few jobs as keep each within TARGET, up to the CAP of the family. A Mac plans with its own keys. A class that
    the runner did not expect to be pending still runs, in the job that holds it.
    """
    modules = set(MODULES if modules is None else modules)
    choices = []
    for jobs in range(1, CAP[family] + 1):
        parts = share(family, pending, modules, jobs)
        if jobs == 1 or all(part & pending - ONCE for part in parts[1:]):
            choices.append((max(estimate(family, part & pending) for part in parts), parts))
    best = min(longest for longest, _ in choices)
    enough = TARGET if best <= TARGET else best + GAIN
    return next(parts for longest, parts in choices if longest <= enough)


def unmeasured(family, pending):
    return sorted(n for n in pending - ONCE if n not in TIMES[family])


def summary(files, planned):
    """What the division expects, for the summary of the job that made it."""
    lines = ["### iOS · divisão entre os Macs"]
    for entry in planned["include"]:
        family, names = entry["family"], set(entry["classes"].split(","))
        if not recognized(files):
            lines.append(f"- {family} {entry['part']}: suíte sem filtro, sem estimativa")
            continue
        pending = set(entry["pending"].split(",")) - {""}
        minutes = round(estimate(family, pending) / 60)
        note = " — acima do alvo" if estimate(family, pending) > TARGET else ""
        lines.append(f"- {family} {entry['part']}: {len(names - ONCE)} classes, {minutes} min previstos{note}")
        if new := unmeasured(family, pending):
            lines.append(f"  - não medida: {', '.join(new)}")
    return "\n".join(lines)


def too_long(family, pending):
    """Classes that no division can bring within TARGET."""
    return sorted(n for n in pending - ONCE if estimate(family, {n}) > TARGET)


def pending_on_linux(files, family, records, full):
    """What a Mac is expected to run. Keys use the Xcode and simulator that the receipts name."""
    everything = {*once(family), *MODULES}
    if full:
        return everything
    reused = set()
    failed = reported_failures(records)
    for record in records:
        try:
            xcode, runtime = record["environment"][family]
            current = device_keys(keys(files, xcode, family, runtime), family)
        except (KeyError, ValueError, TypeError):
            continue
        reused.update(name.removeprefix(family + "/") for name in reusable_passes(current, records, failed))
    return everything - reused


def matrix(files, records, full):
    """One entry for each Mac job. `records` holds the receipts of each family."""
    entries = []
    for family in RECORDINGS:
        if recognized(files):
            pending = pending_on_linux(files, family, records.get(family, []), full)
            for name in too_long(family, pending):
                print(f"::warning::{family}: {name} alone is expected to pass {TARGET // 60} minutes")
            parts = split(family, pending)
            if any(estimate(family, part & pending) > TARGET for part in parts):
                print(f"::warning::{family}: {len(parts)} Macs do not keep every part within {TARGET // 60} minutes")
        else:
            # The unfiltered scheme cannot be divided.
            pending, parts = {*once(family), *MODULES}, [{*once(family), *MODULES}]
        entries += [{"family": family, "part": part, "classes": ",".join(sorted(names)),
                     "pending": ",".join(sorted(names & pending))}
                    for part, names in enumerate(parts, 1)]
    identifier = plan_id(entries)
    return {"include": [dict(entry, plan=identifier) for entry in entries]}


def worth_a_package(planned):
    """Compiling apart saves time only when two or more jobs would compile the app to test it."""
    other = {"Release", "Prova", "Terminal"}
    return sum(bool(set(entry["pending"].split(",")) - other - {""}) for entry in planned["include"]) >= 2


def plan_id(entries):
    """Names one division, so that a proof of another one is refused."""
    return digest([[e["family"], e["part"], e["classes"]] for e in entries])[:16]


def verify(files, planned, proofs, sha, package=""):
    """Problems that keep `macos` red. Every planned job must prove its classes, each class in one job."""
    problems = []
    supported = recognized(files)
    entries = planned.get("include", [])
    identifier = plan_id(entries)
    labels = {f"{entry['family']}_{entry['part']}" for entry in entries}
    if extra := sorted(label for label, proof in proofs.items() if proof and label not in labels):
        problems.append("proof of a part that was not planned: " + ", ".join(extra))
    for family in RECORDINGS:
        jobs = [entry for entry in entries if entry.get("family") == family]
        if not jobs:
            problems.append(f"{family}: no job was planned")
            continue
        if sum(entry["part"] == 1 for entry in jobs) != 1:
            problems.append(f"{family}: expected exactly one part 1")
        if [entry["part"] for entry in jobs] != list(range(1, len(jobs) + 1)) or len(jobs) > CAP[family]:
            problems.append(f"{family}: parts must be 1 to {CAP[family]}, each one once")
        seen = []
        for entry in jobs:
            label = f"{family}_{entry['part']}"
            expected_once = once(family) if entry["part"] == 1 else frozenset()
            try:
                proof = json.loads(proofs[label])
                assigned, proven = set(proof["assigned"]), set(proof["proven"])
                unfiltered = proof["unfiltered"]
            except (KeyError, ValueError, TypeError):
                problems.append(f"{label}: no proof from this job")
                continue
            if proof.get("sha") != sha:
                problems.append(f"{label}: proof of another commit")
            if proof.get("plan") != identifier or entry.get("plan") != identifier:
                problems.append(f"{label}: proof of another division")
            if (used := proof.get("package")) is not None and used != {"sha": sha, "hash": package}:
                problems.append(f"{label}: tested a package of another build")
            if assigned != set(entry["classes"].split(",")):
                problems.append(f"{label}: the job did not run the planned classes")
            if assigned & ONCE != expected_once:
                problems.append(f"{label}: unexpected checks for this part")
            if unfiltered:
                if supported or len(jobs) != 1:
                    problems.append(f"{label}: unfiltered run where a divided one was expected")
                if expected_once - proven:
                    problems.append(f"{label}: without proof " + ", ".join(sorted(expected_once - proven)))
            elif not assigned or assigned - proven:
                problems.append(f"{label}: without proof " + ", ".join(sorted(assigned - proven)))
            seen += assigned
        everything = {*once(family), *MODULES}
        if missing := everything - set(seen):
            problems.append(f"{family}: in no job " + ", ".join(sorted(missing)))
        if twice := {name for name in seen if seen.count(name) > 1}:
            problems.append(f"{family}: in two jobs " + ", ".join(sorted(twice)))
    return problems


# The test products that one job compiles for the others: the archive and, beside it, where it came from.
ARCHIVE, MANIFEST = "products.tar.gz", "package.json"


class ForeignPackage(Exception):
    """A package of another commit. No job may test it."""


def file_hash(path):
    value = hashlib.sha256()
    with path.open("rb") as content:
        for block in iter(lambda: content.read(1 << 20), b""):
            value.update(block)
    return value.hexdigest()


def xcode_version():
    return subprocess.check_output(["xcodebuild", "-version"], text=True, timeout=60).strip()


def commit():
    """The commit that CI names. A run by hand on one Mac asks Git."""
    return os.environ.get("GITHUB_SHA") or subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True, timeout=60).strip()


def note(line):
    print(line, flush=True)
    if path := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(path, "a") as summary:
            print("- " + line, file=summary)


def megabytes(path):
    return subprocess.check_output(["du", "-sh", str(path)], text=True, timeout=60).split()[0]


def pack(work, folder, built_in):
    """Archive what `test-without-building` needs, and hand its hash to the jobs that test."""
    started = time.monotonic()
    contents = ["testserver", "DerivedData/Build/Products"]
    archive = folder / ARCHIVE
    subprocess.run(["tar", "-czf", str(archive), "-C", str(work), *contents], check=True, timeout=600)
    manifest = {"sha": commit(), "xcode": xcode_version(), "hash": file_hash(archive)}
    (folder / MANIFEST).write_text(json.dumps(manifest))
    note(f"Pacote de testes: produtos {megabytes(work / contents[1])}, servidor {megabytes(work / contents[0])}, "
         f"arquivo {megabytes(archive)}. Compilação em {built_in} s, empacotamento em "
         f"{round(time.monotonic() - started)} s.")
    if path := os.environ.get("GITHUB_OUTPUT"):
        with open(path, "a") as out:
            print("hash=" + manifest["hash"], file=out)


def unpack(folder, expected, work):
    """Put the package in `work` and return its identity, or say why this job compiles by itself.

    It opens in a folder of its own: the builds of Release and Prova leave test runs in DerivedData.
    """
    try:
        manifest = json.loads((folder / MANIFEST).read_text())
        sha, xcode, value = manifest["sha"], manifest["xcode"], manifest["hash"]
    except (OSError, ValueError, KeyError, TypeError):
        return None, "não há pacote"
    if sha != commit():
        raise ForeignPackage(f"O pacote é do commit {sha}, não deste")
    if xcode != xcode_version():
        return None, "o pacote é de outra versão do Xcode"
    try:
        if not expected or value != expected or file_hash(folder / ARCHIVE) != expected:
            return None, "o hash do pacote não confere"
        opened = work / "package"
        opened.mkdir()
        subprocess.run(["tar", "-xzf", str(folder / ARCHIVE), "-C", str(opened)], check=True, timeout=300)
    except (OSError, subprocess.SubprocessError):
        return None, "o pacote não abriu"
    if len(list((opened / "DerivedData/Build/Products").glob("*.xctestrun"))) != 1 or not (opened / "testserver").is_file():
        return None, "o pacote está incompleto"
    (opened / "testserver").replace(work / "testserver")
    return {"sha": sha, "hash": expected}, None


def use_package(folder, work, output):
    """Exit status 0 when the job can test the package, 1 when it compiles, 3 for another commit."""
    started = time.monotonic()
    (output / MANIFEST).unlink(missing_ok=True)
    try:
        package, reason = unpack(folder, os.environ.get("PACKAGE_HASH", ""), work)
    except ForeignPackage as error:
        note(str(error))
        return 3
    if not package:
        note(f"Este job compila sozinho: {reason}.")
        return 1
    (output / MANIFEST).write_text(json.dumps(package))
    note(f"Testa o pacote compilado uma vez, conferido e aberto em {round(time.monotonic() - started)} s.")
    return 0


def plan(output, files, xcode, inventory, previous, full, selected=None, assigned=None):
    """`previous` holds one receipt for each job that ran before. `assigned` is this job's share."""
    if isinstance(previous, dict):
        previous = [previous]
    if selected and selected not in RECORDINGS:
        raise ValueError("Unknown device family")
    families = [selected] if selected else RECORDINGS
    current, media, environment = {}, {}, {}
    supported = recognized(files)
    for family in families:
        kind, runtime = select(inventory, family)
        system = next(r for r in inventory["runtimes"] if r["identifier"] == runtime)
        (output / ("device-" + family)).write_text(kind + " " + runtime)
        simulator = [kind, runtime, system["version"], system.get("buildversion")]
        environment[family] = [xcode, simulator]
        hashes = (keys(files, xcode, family, simulator) if supported
                  else dict.fromkeys([*MODULES, "Release", "Terminal"], None))
        current.update(device_keys(hashes, family))
    current["Prova"] = digest([current["Release"], "Prova", environment])
    mine = {name for name in current if not assigned or not supported or name.split("/")[-1] in assigned}
    failed = reported_failures(previous)
    reuse_candidates = {name: current[name] for name in mine}
    reused = reusable_passes(reuse_candidates, previous, failed) if supported and not full else {}
    pending = mine - reused.keys()
    if "Prova" in pending:
        (output / "prova-ok").unlink(missing_ok=True)
        (output / "prova").touch()
    if "Terminal" in pending:
        (output / "terminal-ok").unlink(missing_ok=True)
        (output / "terminal").touch()
    if "Debug" in pending:
        (output / "debug").touch()
    if "Release" in pending:
        (output / "release").touch()
    for family in families:
        names = {name for name in MODULES if family + "/" + name in pending}
        first = {n for n in names if supported and family + "/" + n in failed}
        media[family] = []
        for phase, group in [("first", first), ("rest", names - first)]:
            if group:
                media[family] += batch(output / phase, family, group, group == MODULES.keys())
    (output / "ui-classes").write_text(";".join(f + ":" + ",".join(ns) for f, ns in media.items() if ns))
    (output / "plan.json").write_text(json.dumps(dict(keys=current, reused=reused, supported=supported,
                                                     expected=methods(files), environment=environment,
                                                     assigned=sorted(mine))))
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


def ran_a_test(log):
    """Whether the log of a batch has a test that ran to its end, of XCTest or of Swift Testing."""
    return bool(re.search(r"^(?:Test Case '-\[[^\n]*\]' (?:passed|failed)\b|[✔✘] Test (?!run\b)[^\n]*\b(?:passed|failed) after )",
                          log.replace("\u200b", ""), re.M))


def executed_tests(summary):
    """Tests that ran, by the summary of a result bundle. Xcode may leave out the counts that are zero."""
    result = json.loads(summary)
    if "passedTests" in result or "failedTests" in result:
        return sum(int(result.get(name, 0)) for name in ("passedTests", "failedTests", "expectedFailures"))
    return int(result.get("totalTestCount", 0)) - int(result.get("skippedTests", 0))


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
    for check in ("Release", "Prova", "Terminal"):
        if (output / (check.lower() + "-ok")).exists():
            passes[check] = [plan["keys"][check], run]
    # A reused pass had exactly the declared skips.
    skips = {name: declared_skips(name) for name in passes}
    failed_tests = set()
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
            left_out = skipped_tests(text, family)
            sheets_ok = (log.parent / ("sheets-ok-" + family)).is_file()
            inventory = log.parent / ("printed-" + family)
            printed = set(inventory.read_text().splitlines()) if inventory.is_file() else set()
            for name in (scheduled & (complete | skipped)) - failed:
                if name in MEDIA and not sheets_ok and not media_for(family, [name]) <= printed:
                    continue
                key = family + "/" + name
                passes[key] = [plan["keys"][key], run]
                skips[key] = left_out.get(name, [])
    if (output / "debug-started").exists():
        passes.pop("Debug", None)
    if (output / "debug-ok").exists():
        passes["Debug"] = [plan["keys"]["Debug"], run]
    mine = set(plan.get("assigned", plan["keys"]))
    failed_tests &= mine
    passes = {name: value for name, value in passes.items() if name in mine - failed_tests}
    failures = sorted(mine - passes.keys())
    skips = {name: methods for name, methods in skips.items() if methods and name in passes}
    return {"passes": passes, "skips": skips, "failures": failures}, sorted(failed_tests)


def finish(output, cache, ref):
    plan = json.loads((output / "plan.json").read_text())
    run = os.environ["GITHUB_RUN_ID"]
    family = os.environ.get("FAMILY")
    if family and (family not in RECORDINGS or
                   set(plan["keys"]) != {*once(family), *(family + "/" + n for n in MODULES)}):
        sys.exit("Incomplete device plan")
    result, failed_tests = collect(output, plan, run)
    fresh_passes = result["passes"].keys()
    if not plan["supported"]:
        # Keep the named checks in this job's proof even when the class
        # inventory cannot certify a receipt for later reuse.
        result = {"passes": {}, "skips": {}, "failures": sorted(ONCE & set(plan["assigned"]) - fresh_passes)}
    # `use_package` writes it when the products that another job compiled check out. It counts as tested only
    # when a batch of them ran a test: the job can fail before the first one.
    used = output / MANIFEST
    ran = any(ran_a_test(log.read_text(errors="replace"))
              for family in RECORDINGS for log in output.glob("*/" + family + ".log"))
    package = {"package": json.loads(used.read_text())} if used.is_file() and ran else {}
    save(cache, ref, dict(result, failures=failed_tests or result["failures"],
                          environment=plan.get("environment", {}), **package))
    mine = set(plan.get("assigned", plan["keys"]))
    if family and os.environ.get("MAC_PART"):
        proven = mine & fresh_passes
        proof = {"sha": os.environ.get("GITHUB_SHA"), "plan": os.environ.get("MAC_PLAN"), "assigned": sorted(n.split("/")[-1] for n in mine), "unfiltered": not plan["supported"],
                 "proven": sorted(n.split("/")[-1] for n in proven), **package}
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print(f"{family}_{os.environ['MAC_PART']}=" + json.dumps(proof, separators=(",", ":")), file=out)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print("### iOS · resultados por aparelho", file=summary)
        for group in ("Release", "Debug", "Prova", "Terminal", *RECORDINGS):
            grouped = {}
            for name in sorted(mine | plan["reused"].keys()):
                if name.split("/")[0] == group and name not in result["failures"]:
                    origin = plan["reused"].get(name, [None, run])[1]
                    grouped.setdefault(origin, []).append(name.split("/")[-1])
            for origin, names in grouped.items():
                url = f'{os.environ["GITHUB_SERVER_URL"]}/{os.environ["GITHUB_REPOSITORY"]}/actions/runs/{origin}'
                label = "Executadas" if origin == run else "Reaproveitadas"
                print(f"\n**{group}** · [{label}]({url}) — {', '.join(names)}", file=summary)
        if result["skips"]:
            skipped = (f"{name}.{method}" for name, methods in sorted(result["skips"].items()) for method in methods)
            print("\nPulos declarados neste aparelho — " + ", ".join(skipped), file=summary)
        if not plan["supported"]:
            print("\nSuíte sem filtro. Inventário desconhecido, sem gravar aprovações.", file=summary)
        if result["failures"]:
            print("\nSem aprovação — " + ", ".join(result["failures"]), file=summary)
            sys.exit("Missing complete results: " + ", ".join(result["failures"]))


def receipts(folder, family, ref):
    """The receipts that the workflow restored, one for each earlier job of this family."""
    return [read(path, ref) for path in sorted(folder.glob(f".mac-results-{family}-*.json"))]


if __name__ == "__main__":
    if sys.argv[1] == "failed-batch":
        failed_batch(Path(sys.argv[2]), sys.argv[3])
        sys.exit(0)
    if sys.argv[1] == "pack":
        pack(Path(sys.argv[2]), Path(sys.argv[3]), int(sys.argv[4]))
        sys.exit(0)
    if sys.argv[1] == "unpack":
        folder, work, output = map(Path, sys.argv[2:])
        sys.exit(use_package(folder, work, output))
    if sys.argv[1] == "executed":
        count = executed_tests(sys.stdin.read())
        print(f"Testes executados: {count}")
        sys.exit(0 if count > 0 else "Nenhum teste foi executado")
    if sys.argv[1] == "split":
        folder = Path(sys.argv[2])
        records = {family: receipts(folder, family, os.environ.get("MAC_SCOPE_" + family) or os.environ["GITHUB_REF"])
                   for family in RECORDINGS}
        planned = matrix(inputs(), records, os.environ.get("FULL") == "true")
        for entry in planned["include"]:
            names = set(entry["classes"].split(","))
            print(f"{entry['family']} {entry['part']}: {', '.join(sorted(names))}", flush=True)
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print("matrix=" + json.dumps(planned, separators=(",", ":")), file=out)
            print("package=" + str(worth_a_package(planned)).lower(), file=out)
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
            print(summary(inputs(), planned), file=out)
        sys.exit(0)
    if sys.argv[1] == "verify":
        problems = verify(inputs(), json.loads(os.environ.get("MATRIX") or "{}"),
                          json.loads(os.environ.get("PROOFS") or "{}") or {}, os.environ["GITHUB_SHA"],
                          os.environ.get("PACKAGE_HASH", ""))
        for problem in problems:
            print("::error::" + problem)
        sys.exit(1 if problems else 0)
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
        family = os.environ.get("MAC_FAMILY")
        scope = os.environ.get("MAC_SCOPE") or ref
        previous = [read(cache, scope), *(receipts(cache.parent, family, scope) if family else [])]
        assigned = set(filter(None, os.environ.get("MAC_CLASSES", "").split(",")))
        plan(output, files, xcode, inventory, previous, os.environ.get("FULL") == "true", family,
             assigned or None)
    elif action == "finish":
        finish(output, cache, ref)
