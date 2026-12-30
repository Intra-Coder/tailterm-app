"""Swift 6.2/Linux. Pass the scratch path of a green swift build --build-tests.
Each mutation recompiles only the package sources. The tests are unchanged.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
import tempfile

sources = Path(__file__).resolve().parents[2] / "ios/Packages/WorkspaceLayout/Sources/WorkspaceLayout"
build = (Path(sys.argv[1]) / "debug").resolve()
objects = (build / "WorkspaceLayoutPackageTests.product/Objects.LinkFileList").read_text().splitlines()
original = build / "WorkspaceLayoutPackageTests.xctest"

SIZE = """        if let size, size.width != width || size.height != height { overlayChoice = nil }
        size = (width, height)
"""
COMPACT = """        if metrics.compact {
            return Placement(sidebar: .stack, files: fallback.files,
                             terminalColumns: hasSession && !showsFiles ? full : nil)
        }

"""
REMOTE = """        if case .remoteScreen = route {
            return Placement(sidebar: .overlay(open: false), files: .hidden, terminalColumns: nil)
        }

"""
CLOSED = "return (self[index...].first(where: free) ?? self[..<index].last(where: free))?.session"
LAST = "return last(where: free)?.session"

# test, source, correct text, defect
cases = [
    # 1. The neighbor, never the last tab.
    ("closedTabGivesWayToItsNeighbor", "Tabs", CLOSED, "_ = index; " + LAST),
    ("closedTabGivesWayToItsNeighbor", "Tabs", CLOSED,
     "return (self[..<index].last(where: free) ?? self[index...].first(where: free))?.session"),
    ("closedTabGivesWayToItsNeighbor", "Tabs", CLOSED, "return self[index...].first(where: free)?.session"),
    ("closedTabGivesWayToItsNeighbor", "Tabs", "self[..<index].last(where: free)", "self[..<index].first(where: free)"),
    ("lastTabIsOnlyForOneThatVanished", "Tabs", LAST, "return first(where: free)?.session"),
    ("filesTakeTheNeighborOfTheSameMachine", "Workspace", "nextOnSameMachine: sameMachine.replacement",
     "nextOnSameMachine: tabs.replacement"),
    # 2. A cancelled Approval never leads to another Session.
    ("cancelledApprovalReturnsToMachines", "Tabs", "case .approvalCancelled: return nil",
     "case .approvalCancelled: " + LAST),
    # 3. Windows stay apart.
    ("windowsNeverMeetInOneSession", "Tabs", "tab.session != id && !shownElsewhere.contains(tab.session)",
     "tab.session != id"),
    ("windowsNeverMeetInOneSession", "Workspace", "case .session(let id), .files(_, .session(let id)): id\n",
     "case .session(let id): id\n"),
    ("windowsNeverMeetInOneSession", "Workspace", "if case .remoteScreen = route { remoteOrigin } else { route }", "route"),
    ("windowsThatLoseTheSameTabPartWays", "Workspace",
     "for index in centers + holders.filter({ !centers.contains($0) }) {", "_ = centers; for index in holders {"),
    ("windowsThatLoseTheSameTabPartWays", "Workspace",
     "windows.indices.filter { $0 != index }.compactMap { windows[$0].session }",
     "windows.indices.filter { !holders.contains($0) }.compactMap { windows[$0].session }"),
    # 4. The Remote screen has no sidebar to open.
    ("remoteScreenIgnoresTheSidebarOpening", "Workspace", "        if case .remoteScreen = route { return }\n", ""),
    ("remoteScreenKeepsAnEarlierOpening", "Workspace", "                remoteOrigin = oldValue\n",
     "                remoteOrigin = oldValue; overlayChoice = nil\n"),
    # 5. The size is compared before the early returns.
    ("compactResizeEndsAnExplicitOpening", "Workspace", SIZE + COMPACT, COMPACT + SIZE),
    ("resizeUnderTheRemoteScreenEndsAnExplicitOpening", "Workspace", SIZE + COMPACT + REMOTE, COMPACT + REMOTE + SIZE),
    # 6. Nothing remembered points at a Session that is gone.
    ("closingWithoutReplacementForgetsSelectionAndFocus", "Workspace", "            selection = nil\n", ""),
    ("closingWithoutReplacementForgetsSelectionAndFocus", "Workspace",
     "            selection = nil\n            focus = nil\n", "            selection = nil\n"),
    ("windowElsewhereForgetsOnlyTheClosedSelection", "Workspace",
     "            if selection == id { selection = nil }\n", ""),
    ("windowElsewhereForgetsOnlyTheClosedSelection", "Workspace",
     "            if selection == id { selection = nil }\n", "            selection = nil\n"),
    ("replacementMovesTheSelectionAndKeepsTheFocus", "Workspace",
     "        if selection == id { selection = replacement }\n", ""),
    ("filesKeepTheirFocusWhenTheTerminalGoesAway", "Workspace", "replacement == nil, focus == .terminal", "replacement == nil"),
    ("replacementLeavesAnotherSelectionAlone", "Workspace",
     "        if selection == id { selection = replacement }\n", "        selection = replacement\n"),
    ("filesKeepTheirFocusWhenTheTerminalGoesAway", "Workspace", "replacement == nil, focus == .terminal", "false"),
]


def run(binary, *filters):
    return subprocess.run([binary, "--testing-library", "swift-testing", *filters],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)


def check(case):
    test, module, before, after = case
    source = sources / (module + ".swift")
    text = source.read_text()
    assert text.count(before) == 1, (test, before)
    with tempfile.TemporaryDirectory() as temp:
        path = Path(temp)
        mutant = path / source.name
        mutant.write_text(text.replace(before, after))
        obj = path / "mutant.o"
        binary = path / "mutant.xctest"
        others = [p for p in sources.glob("*.swift") if p != source]
        subprocess.run(["swiftc", "-frontend", "-c", "-primary-file", mutant, *others,
                        "-parse-as-library", "-enable-testing", "-module-name", "WorkspaceLayout",
                        "-swift-version", "6", "-module-cache-path", build / "ModuleCache", "-o", obj], check=True)
        changed = str(build / "WorkspaceLayout.build" / (source.name + ".o"))
        assert objects.count(changed) == 1
        subprocess.run(["swiftc", "-o", binary, *[obj if p == changed else p for p in objects]], check=True)
        result = run(binary, "--filter", test)
        if result.returncode != 1 or f"Test {test}" not in result.stdout or "recorded an issue" not in result.stdout:
            raise RuntimeError(f"{test} did not detect defect\n{after}\n{result.stdout[-1200:]}")
        print(f"detected {test}: {' '.join(after.split())[:90] or 'removed'}", flush=True)


def green():
    result = run(original)
    assert result.returncode == 0, result.stdout[-1500:]
    print("green", flush=True)


if __name__ == "__main__":
    green()
    with ThreadPoolExecutor(max_workers=2) as pool:
        list(pool.map(check, cases))
    print(f"{len(cases)} of {len(cases)} detected", flush=True)
