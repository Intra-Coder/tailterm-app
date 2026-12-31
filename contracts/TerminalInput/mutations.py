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
    "aDragMayBeginWithoutTravel": ("Scroll", "guard dx != 0 || dy != 0 else { return }", ""),
    "copiedRows": ("Selection", 'piece.last == " "', 'piece.last == "!"'),
    "selectionAndScreenCopy": ("Selection", "guard selection == nil else", "guard true else"),
    "pastePaths": ("Writer", "guard allow else { return giveUp(turn, refused: true) }", ""),
    "readOnlyAfterRevocation": ("Reading", "if lease == nil { giveUpAll() } else { setLease(nil) }", ""),
    "aSecondReadingNeverOvertakes": ("Reading", "guard !reading, !ended", "guard !ended"),
    "aDeliveredEventSurvivesTheCancellation": ("Reading", "            receive(event)\n", "            if Task.isCancelled { return nil }\n            receive(event)\n"),
    "outputReachesTheViewWhileReadingBack": ("Reading", "        defer { changed?() }\n        switch event", "        switch event"),
    "cursorAndRoutingFollowTheProgram": ("Scroll", "case 25: showsCursor = set", "case 25: break"),
    "aLostLeaseIsSeenByTheView": ("Reading", "var lease: Lease? { didSet { changed?() } }", "var lease: Lease?"),
    "compositionIsVisibleUntilItLeaves": ("Drawing", "String? { keyboard.marked }", "String? { nil }"),
    "theFontStartsWithTheSystem": ("Reading", "min(20, max(6, scaled))", "max(6, scaled)"),
    "nothingOvertakesAPaste": ("Writer", "            await previous?.value\n", ""),
    "aRefusedPasteTakesWhatCameAfterIt": ("Writer", "        queue.removeSubrange(index...)\n", "        queue.remove(at: index)\n"),
    "aPlaceThatStaysEmptyTakesWhatCameAfterIt": ("Writer", "        queue.removeSubrange(index...)\n", "        queue.remove(at: index)\n"),
    "aPasteThatDidNotLeaveYetTakesTheEnterToo": ("Keyboard", "if let place = queue.first(where: \\.isOpen) { giveUp(place, composing: composing) } else if composing", "if composing"),
    "droppedTextKeepsItsPlaceAndItsWindow": ("Writer", "        queue = []\n        var unsent", "        var unsent"),
    "whatTheShellStillHadIsLostAndToldOnce": ("Writer", "if unsent { lost?(.typing) }\n        else if", "if"),
    "aTextUnderAQuestionWaitsForTheAnswer": ("Keyboard", "guard !text.isEmpty else {", "guard !text.isEmpty, pending == nil else {"),
    "aCompositionLeavesOrIsMissed": ("Writer", "else if composing { lost?(.typing) }", ""),
    "aTurnOfTheWheelIsNoLoss": ("Writer", "InputPeriod.$program.withValue(turn.program)", "InputPeriod.$program.withValue(nil)"),
    "theWheelInTheShellGoesWithItsProgram": ("Reading", "                program.invalidate()\n", ""),
    "theWheelIsNotForTheNextProgram": ("Reading", "(modes.programs, frame.alternate) {", "(before.0, frame.alternate) {"),
    "theWheelOfAProgramThatEndedGoesNowhere": ("Reading", "                program.invalidate()\n", ""),
    "eachQuestionHasItsTurn": ("Writer", "guard pending == request, let turn", "guard pending != nil, let turn"),
    "backspaceRespectsTheChoiceInAComposition": ("Keyboard", "var range = selected ??", "var range ="),
    "theSelectionStaysOnItsTextDuringADrag": ("Selection", "anchor: current.anchor, focus: absolute(cell)", "anchor: Cell(0, top), focus: absolute(cell)"),
    "eachHandleMovesItsOwnEnd": ("Selection", "end == .start ? (range.upperBound", "end == .end ? (range.upperBound"),
    "handlesCanBeTouched": ("Handles", "one < other ? .start", "one < .infinity ? .start"),
    "aLongBlockKeepsItsEnd": ("Spoken", "lines.count < 3", "lines.count < 4"),
    "typingWithoutEchoIsNeverSpoken": ("Spoken", "        skipSpoken()\n        remember()\n        return text", "        return text"),
    "theLineBeingTypedWaitsForItsEnd": ("Spoken", "if voice.told { remember(); return nil }", ""),
    "readingBackHearsOfNewOutputOnce": ("Spoken", "voice.toldNewOutput = true", "voice.toldNewOutput = false"),
    "aFullScreenProgramIsSilent": ("Spoken", "guard !frame.alternate else", "guard true else"),
    "clearingAndLosingRowsGoesOn": ("Reading", "if modes.cleared {", "if false {"),
    "speaksAtMostOncePerPace": ("Spoken", "wait == 0 || speaking", "speaking"),
    "theNextBlockWaitsForTheVoice": ("Spoken", "wait == 0 || speaking", "wait == 0"),
    "silentWithoutVoiceOver": ("Spoken", "guard allowed() else { input.skipSpoken(); break }", ""),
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
