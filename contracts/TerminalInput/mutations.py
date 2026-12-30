"""Run each regression in a private copy. Pass test names to select a subset."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile

packages = Path(__file__).resolve().parents[2] / "ios/Packages"
cases = {
    "sessionReaderStopsAtFirstEnd": ("Reading", "guard !reading, !ended else", "guard !reading else"),
    "outputDuringAlternateDrag": ("Reading", "if old.alternate != frame.alternate || (!resized",
                                  "if frame.alternate || old.alternate != frame.alternate || (!resized"),
    "cancelOnlyTheMarkedText": ("Keyboard", "case .cancel: cancel()", "case .cancel: cancel(all: true)"),
    "fontPerTab": ("Reading", "size.rounded(.up)", "size.rounded(.down)"),
    "anchoredReading": ("Reading", "!resized && frame.live > old.live", "frame.live > old.live"),
    "physicalAndOneShotModifiers": ("Keyboard", "physical.union(latched)", "physical"),
    "composedTextOnce": ("Keyboard", "case .cancel: cancel()", "case .cancel: break"),
    "mousePriorityAndDirection": ("Scroll", "pendingRows / 3", "pendingRows / 2"),
    "dragAndGestureExclusion": ("Scroll", "guard dragState.active,", "guard true,"),
    "copiedRows": ("Selection", 'piece.last == " "', 'piece.last == "!"'),
    "selectionAndScreenCopy": ("Selection", "guard selection == nil else", "guard true else"),
    "pastePaths": ("Writer", "allow && keyboard.focus == focus", "keyboard.focus == focus"),
    "readOnlyAfterRevocation": ("Reading", "ended = true\n            setLease(nil)", "ended = true"),
    "redaction": ("Selection", 'String { "CopyResult" }', 'String { text ?? "" }'),
}
selected = sys.argv[1:] or list(cases)
env = dict(os.environ, TERMINAL_SWIFTTERM="0", SHELL_SWIFTTERM="0")


def run(package, test=None):
    cmd = ["timeout", "120", "swift", "test", "--package-path", package, "-j", "2"]
    if test:
        cmd.extend(["--filter", test])
    result = subprocess.run(cmd, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    expected = f"Test {test}() failed" if test else "tests in 0 suites passed"
    if (expected not in result.stdout or result.returncode != int(bool(test))
            or (test and f"Test {test}() recorded an issue" not in result.stdout)):
        raise SystemExit(result.stdout)
    print(f"{test} caught its mutation" if test else "Unchanged tests passed", flush=True)


with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    for module in ["Shell", "TerminalInput"]:
        shutil.copytree(packages / module, root / module,
                        ignore=shutil.ignore_patterns(".build", ".swiftpm", "Package.resolved"))
    package = root / "TerminalInput"
    run(package)
    for test in selected:
        name, old, new = cases[test]
        file = package / "Sources/TerminalInput" / f"{name}.swift"
        original = file.read_text()
        assert original.count(old) == 1, test
        file.write_text(original.replace(old, new))
        run(package, test)
        file.write_text(original)
    run(package)
