"""Reproduce the Linux protection checks on a throwaway copy of Shell."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

package = Path(__file__).resolve().parents[2] / "ios/Packages/Shell"
RAW = "} else {\n            // A raw 9D"
# Each substitution must compile and fail the named behavior test.
cases = {
    "OutputFilter": [
        ("legacyTextIsUntouched", RAW, "} else if byte == 0x9d { open(.osc, [27, 93])\n        " + RAW),
        ("legacyTextIsUntouched", RAW, "} else if byte == 0x90 { open(.dcsEntry, [27, 80])\n        " + RAW),
        ("aRawIntroducerInTextOpensNothing", RAW, "} else if byte == 0x9d { open(.osc, [27, 93])\n        " + RAW),
        ("everyBoundary", "104, 110,", "52, 104, 110,"),
        ("everyBoundary", "104, 110,", "5522, 104, 110,"),
        ("everyBoundary", "} else if byte == 0x9c && state == .osc {", "} else if byte == 0x91 {"),
        ("seededCombinations", "if !isString { output.append(byte) }", ""),
        ("reviewedCasesStayClosed", "if number == 52 && !altered, let", "if number == 52, let"),
        ("reviewedCasesStayClosed", "altered = fromText", "altered = false"),
        ("reviewedCasesStayClosed", "if byte == 92 {", "if byte == 92 || state == .osc {"),
        ("reviewedCasesStayClosed", "afterControl = true\n    }", "afterControl = true\n        owed = 0\n    }"),
        ("scalarsInTextAndTitlesAreUntouched", "if owed > 0 && Self", "if false && Self"),
        ("droppedCommands", "} else if Self.length(byte) > 1 {", "} else if false {"),
        ("anUnfinishedCommandIsHeldWithinTheLimitAndDropped", "held.append(byte) } else { rejected = true }", "held.append(byte) }"),
        ("anUnfinishedCommandIsHeldWithinTheLimitAndDropped", "if held.count < Self.limit {", "if true {"),
        ("droppedCommands", "} else if byte == 0x9c && state == .dcsData {", "} else if byte == 0x91 {"),
        ("reviewedCasesStayClosed", "insideScalar || owed > 0", "insideScalar"),
        ("droppedCommands", "guard number != 7501 || !altered else { return }", ""),
        ("droppedCommands", "if state == .dcsData { rejected = true }\n        } else", "} else"),
        ("droppedCommands", "        partial = []\n        state = next", "        state = next"),
        ("aLegacyTitleTakesNothingWithIt", "} else {\n            // Any other C1", "} else if byte == 0x90 {\n            introduce(byte)\n        } else {\n            // Any other C1"),
        *[("everyListedCommandPasses", f" {number},", "") for number in (7, 9, 22, 133, 777)],
        ("droppedCommands", "104, 110,", "104, 110, 1337,"),
        ("validationAndCancellation", "byte == 0x19 || byte == 0x1a ||", "byte == 0x19 ||"),
        ("validationAndCancellation", "cpsq01234567", "xcpsq012345678"),
        ("validationAndCancellation", "String(validating: decoded", "String(decoding: decoded"),
        ("validationAndCancellation", "decoded.base64EncodedData().elementsEqual(encoded)", "true"),
        ("validationAndCancellation", "                flush()\n", ""),
        ("payloadLimitIncludesSelectorAndSeparator", "payload.count <= 100_000", "payload.count <= 100_001"),
        ("sixelAndOtherDeviceControls", "body.starts(with: [36, 113]) ||", "body.starts(with: [36, 113]) || body.starts(with: [113]) ||"),
        ("controlAfterControlDoesNotJoinTheNext", "afterControl = true\n    }", "}"),
        ("interruptedCommandsMatchTheRecord", "(byte == 0x18 && text)", "byte == 0x18"),
        ("interruptedCommandsMatchTheRecord", "if byte != 0x19 { output.append(byte) }", "output.append(byte)"),
        ("droppedCommands", "String(validating: body", "String(decoding: body"),
        ("interruptedCommandsMatchTheRecord", "case 0x58, 0x5e: state = .sos", "case 0x58, 0x5e: close()"),
    ],
    "Session": [
        ("typedInputAndLatestGrid", "0...31, 127...159", "0...9, 127...159"),
    ],
    "SessionOwner": [
        ("aKeyLeftBehindKeepsTheReason", "if broken { continue }", "if broken { await session.end(.dropped) }"),
        ("oneWriteAtATimeAndTheLastGrid", "if let last = flight.withLock({ $0 }), await !last.value { broken = true }", ""),
        ("closingReleasesAWriteThatWaits", "await pty.close()", ""),
        ("theNextWindowWaitsForTheWriteOnItsWay", "        _ = await flight.withLock { $0 }?.value\n", ""),
        ("everythingBeforeTheReason", "case .stderr(let data): (bytes, isError) = (data, true)", "case .stderr: continue"),
    ],
    "CopyRequests": [
        ("copiesInARowAreAllWrittenInOrder", "            $0 += clipboard() - before\n", "            $0 += 0 * before\n"),
        ("aCopyFromAMouseSelectionIsWrittenAtOnce", "origin.moment.period != nil", "origin.number > 1"),
        ("aCopyAtTheEndOfALongCommandIsWrittenAtOnce", "origin.moment.period != nil", "origin.number > 1"),
        ("aDirectCopyReplacesTheOneThatWaits", "            waiting = nil\n", ""),
        ("aCopyProducedOutOfUseWaits", "origin.moment.period != nil, ", ""),
        ("anInterruptionBetweenProductionAndUseMakesItWait", "origin.moment == watch.now", "watch.now.period != nil"),
        ("whatTheOwnerCopiedMeanwhileStays", "origin.moment == watch.now", "origin.moment.period == watch.now.period"),
        ("onlyTheLatestOfTwoLateCopiesStays", ", number >= latest", ""),
        ("emptyTextNeverWaits", "if !text.isEmpty, ", "if "),
        ("anotherWindowMakesItWait", "origin.lease == lease, ", ""),
        ("anotherWindowMakesItWait", "if let origin, let lease, ", "if let origin, "),
    ],
    "TerminalSession": [
        ("aDropWithExpiredInputEndsAtOnce", "guard !closed else { return }\n        // The", "guard !closed, !item.expired, current == lease else { return }\n        // The"),
        ("windowsComeAndGoDuringTheReading", "        current = nil\n", "        current = nil\n        reader?.wake()\n        reader = nil\n"),
        ("replacementsKeepTheOrderAndTheInput", "        events.append(event)\n        reader?.wake()",
         "        if hasReader { events.append(event) }\n        reader?.wake()"),
        ("staleAuthority", "pending == request else { throw .spent }", "pending == request else { throw .stale }"),
        ("pasteTable", "paste.lines > 5", "paste.lines > 6"),
        ("pasteTable", "previous == 13", "previous == 12"),
        ("pasteTable", "if bytes.last != 13", "if bytes.last != 11"),
        ("controlsAndCancellation", "0, 4, 5, 8, 27, 127", "0, 4, 5, 8, 127"),
        ("controlsAndCancellation", "return allow ?", "return !allow ?"),
        ("pasteTable", "bracketed() ?", "!bracketed() ?"),
        ("pasteTable", "prompt = nil\n        return allow", "return allow"),
        ("pasteTable", "approved = nil\n        enqueue", "enqueue"),
        ("staleAuthority", "guard current == lease else", "guard current != nil else"),
        ("staleAuthority", "prompt = nil\n        approved = nil", "approved = nil"),
        ("recheckAtSendAndOneWriter", "guard !writing,", "guard true,"),
        ("recheckAtSendAndOneWriter", "guard current == lease, !closed", "guard !closed"),
        ("gridChangesDuringBackpressure", "size = grid", "size = size ?? grid"),
        ("saturationAndFinalStderr", "64 + text.utf8.count", "text.utf8.count"),
        ("saturationAndFinalStderr", "unread < Self.limit else", "unread < Self.limit * 2 else"),
        ("aNewPasteReplacesTheOneApproved", "approved = nil\n        let paste", "let paste"),
        ("aConnectionThatCannotSendKeepsWhatItDelivered", "guard ready, !Task.isCancelled else { end(.dropped); return }", ""),
        ("saturationAndFinalStderr", "guard !closed else { return }\n        ending", "ending"),
        ("theWriterIsToldOfEveryInput", "        input.continuation.yield()\n    }", "    }"),
        ("theWriterIsToldOfEveryInput", "if !writes.isEmpty { input.continuation.yield() }", ""),
        ("aWokenReaderLeavesTheOutputItNoLongerOwns", "return Task.isCancelled ? nil : take()", "return take()"),
        ("theNextReaderLosesNothing", "reader?.wake() // The newest", "if hasReader { reader?.wake(); return nil } // The newest"),
        ("aWokenReaderLeavesTheOutputItNoLongerOwns", "guard reader === waiter else { return nil }", ""),
        ("typedEndAndWaitingReader", "if let event = take() { return event }",
         "if let event = take() { if case .ended = event { return nil }; return event }"),
        ("aFullQueueResumesWithTheNextReader", "if wasFull && unread < Self.limit {", "if false {"),
        ("typedEndAndWaitingReader", "ending = reason", "ending = .dropped"),
    ],
}


def run(root, test=None):
    command = ["swift", "test", "--package-path", str(root), "-j", "2"]
    if test:
        command += ["--filter", test]
    result = subprocess.run(command, capture_output=True, text=True, timeout=180)
    log = result.stdout + result.stderr
    if test and result.returncode == 1 and re.search(rf"Test {test}\(.*\).* failed after", log):
        return
    if not test and result.returncode == 0 and "tests" in log:
        print(log.split("Test run with ")[-1].splitlines()[0], flush=True)
        return
    raise RuntimeError(log[-2000:])


def check(shard, total):
    """Shards are independent copies, so they can run side by side."""
    every = [(file, *mutation) for file, mutations in cases.items() for mutation in mutations]
    survivors = []
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory) / "Shell"
        shutil.copytree(package, root, ignore=shutil.ignore_patterns(".build", ".swiftpm", "Package.resolved"))
        run(root)
        for file, test, old, new in every[shard::total]:
            path = root / "Sources/Shell" / (file + ".swift")
            original = path.read_text()
            if original.count(old) != 1:
                raise ValueError((file, old))
            path.write_text(original.replace(old, new))
            try:
                run(root, test)
                print(test, repr(old), "→", repr(new), flush=True)
            except (RuntimeError, subprocess.TimeoutExpired) as problem:
                survivors.append((test, old))
                print("SURVIVED", test, repr(old), problem, flush=True)
            path.write_text(original)
        run(root)
    if survivors:
        raise SystemExit(f"{len(survivors)} not caught")


if __name__ == "__main__":
    os.environ.pop("SHELL_SWIFTTERM", None)
    # mutations.py [shard total], shard counting from 0
    check(*(map(int, sys.argv[1:3]) if len(sys.argv) == 3 else (0, 1)))
