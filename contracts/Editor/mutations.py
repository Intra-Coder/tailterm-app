"""One regression per build in two disposable copies."""
import os
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory

packages = Path(__file__).resolve().parents[2] / "ios" / "Packages"
cases = [
    ("listing", "Visit", "TextBuffer.check(listedSize)", "TextBuffer.check(nil)", "sizeAtEveryStep"),
    ("handle", "Text", "try Self.check(size)", "try Self.check(nil)", "sizeAtEveryStep"),
    ("growth", "Text", "UInt64(bytes.count) + UInt64(chunk.count)", "UInt64(chunk.count)", "sizeAtEveryStep"),
    ("inclusive", "Text", "size > 1_048_576", "size >= 1_048_576", "sizeAtEveryStep"),
    ("strict", "Text", "String(validating: bytes, as: UTF8.self)", "Optional(String(decoding: bytes, as: UTF8.self))", "retrySameBytes"),
    ("retry", "TextEditor", "[.missing, .dropped, .failed]", "[.permission, .failed]", "retrySameBytes"),
    ("mode", "TextEditor", '== ".md"', '== ".txt"', "modesAndFocus"),
    ("path", "Visit", "[path, destination].map", "[destination].map", "modesAndFocus"),
    ("alias", "Visit", "[path, destination].map", "[path].map", "modesAndFocus"),
    ("first", "Text", "bytes.firstIndex(of: 10)", "bytes.lastIndex(of: 10)", "lineEndings"),
    ("final", "Text", "let final = bytes.last == 10", "let final = false", "lineEndings"),
    ("literalCR", "Text", "byte == 10 && result.last == 13", "byte == 10 && result.last == 13 && result.dropLast().last != 13", "lineEndings"),
    ("paste", "Text", "with: normalized(inserted).unicodeScalars", "with: inserted.unicodeScalars", "pasteUsesOnlyInsertedRange"),
    ("interval", "TextEditor", "after: .seconds(1)", "after: .milliseconds(999)", "oneSecondAndExit"),
    ("exit", "TextEditor", "await inactive()\n        guard (!view.dirty", "guard (!view.dirty", "oneSecondAndExit"),
    ("failedWrite", "Journal", "            view.draftError = nil\n        } catch {\n            // Only a disk failure can leave the bytes behind without telling us.\n            if error == .storage { unconfirmed = Written(origin: held.origin, edit: edit) }\n            view.draftError = error", "        } catch {\n            view.draftError = nil", "slowAndFailedDisk"),
    ("original", "TextEditor", "show(opening)\n            if !found", "show(opening)\n            edit = found.withBase(machine.base)\n            if !found", "conflictKeepsOriginalBase"),
    ("equal", "TextEditor", "!found.text.utf8.elementsEqual(machine.text.utf8)", "found.text != machine.text", "equalAndUndo"),
    ("notice", "TextEditor", "view.recovered = true", "view.recovered = false", "recoveryAndConsent"),
    ("consent", "TextEditor", "view.prompt == .discardRecovered, view.recovered", "view.recovered", "recoveryAndConsent"),
    ("clean", "State", "allowed && dirty && status", "allowed && status", "statusAndNewerText"),
    ("saving", "State", "allowed && dirty && status != .saving", "allowed && dirty", "statusAndNewerText"),
    ("saveAgain", "Save", "} while state.canSave", "} while false", "saveAndCloseWaits"),
    ("after", "Refresh", "let updated = latest.withBase(version, format: format)", "let updated = (remote ?? latest).withBase(version, format: format)", "saveAndCloseWaits"),
    ("base", "Save", "editor.adopt(version)", "editor.adopt(sent.base)", "saveAndCloseWaits"),
    ("wait", "Save", "closeAfterSave = true", "closeAfterSave = false", "saveAndCloseWaits"),
    ("onError", "Save", "await failed(error)", "close()", "failedSaveAndClose"),
    ("keepConflict", "Save", "if conflict {", "if false {", "conflictKeepsOriginalBase"),
    ("readOnly", "TextEditor", "!view.previewing, view.status != .reloading", "!view.previewing", "conflictKeepsOriginalBase"),
    ("dismiss", "TextEditor", "guard view.prompt == .leave, !view.closed", "guard !view.closed", "leaveOptions"),
    ("mismatch", "State", "!closed && !identityMismatch", "!closed", "visitMismatch"),
    ("visit", "TextEditor", "if visit.mismatch {", "if false {", "visitMismatch"),
    ("pending", "State", "pending.isEmpty && unreadable.isEmpty", "unreadable.isEmpty", "pendingAcrossAliases"),
    ("destination", "Journal", "Set([path, destination])", "Set([path])", "damagedDestinationOnly"),
    ("damage", "State", "pending.isEmpty && unreadable.isEmpty", "pending.isEmpty", "damagedDestinationOnly"),
    ("unknown", "Journal", "&& visit.firstWarning()", "", "unknownThenTwoCopies"),
    ("duplicate", "Journal", "if error == .reconciliationRequired", "if error == .invalid", "unknownThenTwoCopies"),
    ("temporary", "State", "$0.reason == .lost", "$0.reason == .unavailableNow", "lossAndRecovery"),
    ("decision", "Save", "await submit(.resolveConflict)", "await submit(.save)", "delegateConflictDecision"),
    ("recheck", "Save", "await inactive()\n            do { try await inspect() }", "await inactive()\n            do { if view.closed { try await inspect() } }", "newBlockBeforeSave"),
    ("privacy", "State", 'var description: String { "<private>" }', 'var description: String { (self as? EditorState)?.text ?? "" }', "privateDiagnostics"),
]
review = [
    # A clean buffer is now independent evidence for adopting the read base.
    # Check the hash-only path with a later edit and the clean path separately.
    ("E1", "Refresh", "if published || reconciledClean", "if false", "verifiedPublication"),
    ("sentHash", "Refresh", "known.sentHash == machine.base.sha256", "false", "sentBytesOnMachineSettleRefusal"),
    ("E2", "Refresh", "adopt(machine.base, format: reconciledClean ? machine : nil)", "if !view.dirty { adopt(machine.base, format: reconciledClean ? machine : nil) }", "verifiedWithNewerEdit"),
    ("E2-retry", "Refresh", "if abandoningVerification {", "if abandoningVerification || view.pending.isEmpty {", "repeatedDropsKeepAttempt"),
    ("E2-undo", "Refresh", "!followsPublication && view.pending.isEmpty", "view.pending.isEmpty", "laterEditMatchesPreviousMachine"),
    ("E2-journal", "Journal", " && !view.needsDraftRetry", "", "reopenedUndoWaitsForComparison"),
    ("E3", "Refresh", "stored != updated {", "stored != updated, false {", "autosaveBeforeVerificationRead"),
    ("E4", "Refresh", "adopt(machine.base, format: reconciledClean ? machine : nil)", "if stored == nil { adopt(machine.base, format: reconciledClean ? machine : nil) }", "autosaveBeforeVerificationRead"),
    ("E5-base", "Refresh", "if previous?.base != local.base", "if false", "newerInputAgainstThirdContent"),
    ("E5-size", "Refresh", "edit.base.size != remote.base.size || ", "", "sizeOrHashConflict"),
    ("E5-hash", "Refresh", " || edit.base.sha256 != remote.base.sha256", "", "sizeOrHashConflict"),
    ("E5-clear", "Refresh", "else if view.prompt == .conflict", "else if false", "verifiedAgainstThirdContent"),
    ("E6", "Refresh", "base.size == machine.base.size && base.sha256 == machine.base.sha256", "false", "notSentKeepsBase"),
    ("E7-before", "Refresh", "updateStatus()\n        await persist()", "updateStatus()", "journalDuringRead"),
    ("E7-tick", "Journal", "guard !view.closed, view.copies.isEmpty,", "guard !view.closed, !retryingDraft, view.copies.isEmpty,", "journalDuringRead"),
    ("E7-close", "TextEditor", "!refreshing || retryingDraft", "!refreshing", "journalDuringRead"),
    ("E7-late", "Refresh", "guard !view.closed else { return }\n            view.readError", "view.readError", "journalDuringRead"),
    ("E8-error", "Refresh", "await enqueueWrite().value", "timer = nil", "latestOnReadReturn"),
    ("E8-success", "Refresh", "await editor.persist(current: true)", "editor.timer = nil", "latestOnReadReturn"),
    ("note8", "Possession", "edit.withBase(draft.edit.base) == draft.edit", "edit.withBase(draft.edit.base) != draft.edit", "retryOwnCopy"),
    ("E9", "Journal", "guard stored != edit else", "guard !retryingDraft || stored != nil, stored != edit else", "recoveryAfterDiscard"),
    ("E10", "Journal", "            view.draftError = nil\n        } catch {\n            // Only a disk failure can leave the bytes behind without telling us.\n            if error == .storage { unconfirmed = Written(origin: held.origin, edit: edit) }\n            view.draftError = error", "        } catch {\n            view.draftError = nil", "refreshWriteFailure"),
    ("E11", "TextEditor", "result.memory = view.copies.isEmpty ? nil : edit", "result.memory = view.copies.first?.edit", "unknownThenTwoCopies"),
    ("E11-defer", "TextEditor", "view.choice != .deferred, !view.previewing", "!view.previewing", "deferAndRevalidate"),
    ("E12-memory", "Choices", "using: current", "using: shown[0].edit", "restoreWhileEditing"),
    ("E12-stored", "Choices", "let chosen = resolved.edit", "let chosen = current", "restoreStoredChoice"),
    ("E12-origin", "Choices", "using: current", "using: shown[0].edit", "unknownThenTwoCopies"),
    ("E12-continue", "Choices", "continuation: current.text", "continuation: nil", "continueActualCopy"),
    ("E12-references", "Choices", "seen: copies.map(\\.reference)", "seen: [selected]", "chooseWithPublication"),
    ("E12-changed", "Choices", "error == .stale ? .changed : .failed", ".failed", "deferAndRevalidate"),
    ("E12-failed", "Choices", "error == .stale ? .changed : .failed", ".changed", "failedChoicePreservesMemory"),
    ("E12-identical", "Journal", "if canCombine(copies)", "if false", "identicalCopies"),
    ("E12-pending", "Choices", "count > 1 ? .verifyPublication", "count > 2 ? .verifyPublication", "twoPublicationsBlockChoice"),
    ("note6", "TextEditor", "current.revision != machine.revision", "current.revision == machine.revision && false", "typingDuringRetryRead"),
]
reopened = [
    # Same five defects as the second review. The stored-choice interval
    # now rejects input, so M1 exercises the still-editable memory choice.
    ("M1", "Choices", "} else if case .memory = choice, let latest = edit, let newer = latest.after(chosen) {\n                edit = newer.withBase(chosen.base, format: chosen)", "} else {\n                edit = chosen", "memoryChoiceKeepsConcurrentInput"),
    ("M2", "Refresh", "let known = verification, generation != nil,", "let known = verification,", "verificationNeedsGeneration"),
    ("M3", "Save", "private func stopSaving() {\n        closeAfterSave = false", "private func stopSaving() {", "plainSaveAfterFailedClose"),
    ("M4", "Save", "if visit.mismatch {", "if false {", "mismatchOnSuccessfulResponse"),
    ("M5", "TextEditor", "(!view.dirty && (!view.needsDraftRetry || !hasLocalInput)) || state.durable", "!view.dirty || state.durable", "failedFlushWhileVerifying"),
    ("R1-allowed", "State", " && !needsDraftRetry", "", "reopenedRetryGate"),
    ("R2", "TextEditor", "edit = next\n        if view.saveError", "edit = next\n        view.needsDraftRetry = false\n        if view.saveError", "reopenedRetryGate"),
    ("R3", "Refresh", "adopt(machine.base, format: reconciledClean ? machine : nil)", "if let previous = edit?.base { adopt(previous) }", "noOldBaseAfterReopening"),
    ("R4-third", "Save", "editor.adopt(version)", "editor.adopt(sent.base)", "thirdRestoresEarlierPublication"),
    ("R5", "Refresh", "published = known.continuesPublication && known.sentHash == machine.base.sha256", "published = true", "thirdDuringVerification"),
    ("R6-ghost", "Journal", "view.status != .saving &&", "view.status != .saving && view.status != .saved &&", "noGhostAfterVerifiedSave"),
    ("R6-signal", "Refresh", "view.needsDraftRetry = false", "view.needsDraftRetry = true", "noGhostAfterVerifiedSave"),
    ("R7-restart", "Refresh", "adopt(Version(size: UInt64(sent.fileBytes.count), seconds: nil, sha256: known.sentHash))", "adopt(known.base)", "recreatedBaseAcrossRestart"),
    ("R7-size", "Refresh", "UInt64(sent.fileBytes.count)", "UInt64(current.fileBytes.count)", "recreatedBaseUsesExactSentBytes"),
    ("R7-third", "Save", "if view.recovered && !conflict", "if false", "recreatedBaseAcrossRestart"),
    ("R8-abandon", "Refresh", "if abandoningVerification {", "if false {", "abandonSurvivesFailedRead"),
    ("R8-retain", "Refresh", "else if !view.needsDraftRetry,", "else if true,", "abandonDoesNotRecapturePendingHash"),
    ("R9", "Journal", "let publishing = view.status == .saving ||", "let publishing =", "autosaveBeforeResponse"),
    ("R10-replace", "TextEditor", "!view.confirmingStoredCopy, ", "", "storedChoiceRejectsConcurrentInput"),
    ("R10-inventory", "Choices", "            accept(opening)", "            accept(opening)\n            view.confirmingStoredCopy = false", "storedChoiceStaysReadOnlyThroughInventory"),
    ("R10-signal", "Choices", "view.confirmingStoredCopy = true", "view.confirmingStoredCopy = false", "storedChoiceRejectsConcurrentInput"),
    ("R11", "Choices", "view.confirmingStoredCopy = false", "if view.choice != .failed { view.confirmingStoredCopy = false }", "storedChoiceFailureUnlocksInput"),
    ("R12", "Choices", "if case .stored = choice { view.confirmingStoredCopy = true }", "view.confirmingStoredCopy = true", "memoryChoiceKeepsConcurrentInput"),
    ("paths", "State", " && !needsDraftRetry", "", "shortPublicationSequences"),
]
coincidence = [
    ("R18-format", "Refresh", "format: reconciledClean ? machine : nil", "format: nil", "reconciledFormat"),
    ("R18-divergent", "Refresh", "!view.needsDraftRetry && !view.dirty", "!view.needsDraftRetry", "divergentFormatStaysLocal"),
    ("R13-abandon", "Refresh", "if published || reconciledClean", "if published", "abandonedTextMatchesSent"),
    ("R13-third", "Refresh", "if published || reconciledClean", "if published", "thirdMatchesCurrentText"),
    ("R13-reopen", "Refresh", "if published || reconciledClean", "if published", "reopenAfterCleanReconciliation"),
    ("R13-clean", "Refresh", "if published || reconciledClean", "if published", "shortPublicationSequences"),
    ("R13-conflict", "Refresh", "!view.needsDraftRetry && !view.dirty", "!view.needsDraftRetry", "differentTextStillConflicts"),
]
transitions = [
    ("R14-discard", "TextEditor", "finishVerification()\n        conflict = false", "conflict = false", "discardEndsVerification"),
    ("R14-reload", "TextEditor", "finishVerification()\n        conflict = false", "conflict = false", "reloadEndsVerification"),
    ("R15", "Journal", "next = edit.withBase(disk.base)", "next = edit", "journalKeepsSettledBase"),
    ("R15-paths", "Journal", "next = edit.withBase(disk.base)", "next = edit", "shortPublicationSequences"),
    ("R16-refresh", "Refresh", "!hasLocalInput || ", "", "cleanAbandonHasNoDraft"),
    ("R16-write", "Journal", "!hasLocalInput || ", "", "cleanAbandonHasNoDraft"),
    ("R16-close", "TextEditor", " || !hasLocalInput", "", "cleanAbandonHasNoDraft"),
    ("R17-saved", "Save", "finishVerification()", "", "successClearsPriorVerification"),
    ("R17-pending", "Refresh", "verification == nil, generation != nil, view.pending.isEmpty", "verification == nil, generation != nil", "abandonmentWaitsForInventory"),
    ("R17-abandon", "Refresh", "            verification = nil\n        } else", "        } else", "abandonmentDropsRetainedHash"),
]
cases += review + reopened + coincidence + transitions


second_round = [
    ("review-reload", "TextEditor", "guard !refreshing, view.prompt == .conflict", "guard view.prompt == .conflict", "reloadCannotRaceVerification"),
    ("detached", "Refresh", "known.continuesPublication && known.sentHash", "known.sentHash", "independentOverSinglePublication"),
    ("binding", "Choices", "verification = view.abandonedVerification ? nil : resolved.pending", "", "choosingUnrelatedCopyKeepsConflict"),
    ("clean-comparison", "Refresh", "let reconciledClean = !view.needsDraftRetry", "let reconciledClean = followsPublication && !view.needsDraftRetry", "equalWithoutAttemptAdoptsFormat"),
    ("restore-order", "TextEditor", "await forgetOwn()\n        guard", "finishVerification()\n        await forgetOwn()\n        guard", "failedDiscardKeepsVerification"),
    ("copies", "Refresh", "&& view.copies.isEmpty && view.pending.isEmpty", "&& view.pending.isEmpty", "disputedMemoryKeepsFormat"),
    ("unknown-write", "Journal", "view.saveError == .unknown ||", "", "unknownJournalFollowsRebasedParent"),
    ("leave", "TextEditor", "if !view.closed { view.prompt = .leave }", "", "leaveAfterFailedCleanFlush"),
    ("leave-choice", "TextEditor", "if !view.copies.isEmpty || (view.needsDraftRetry", "if (view.needsDraftRetry", "leavingDisputeKeepsEveryRecord"),
    ("missing", "TextEditor", "if error == .missing", "if false", "missingFileOffersCopyOnly"),
    ("own-upload", "Refresh", " && !ownUpload", "", "pendingOwnUploadOnlyOffersVerification"),
    ("saved", "Save", "editor.origin = editor.stored", "", "savedAbandonDoesNotCreateDraft"),
    ("terminal-line", "Refresh", "view.dirty, edit?.fileBytes == machine.fileBytes", "view.dirty, false", "publishedTerminalLineIsClean"),
    ("discard-cause", "TextEditor", "view.readError = previousError", "view.readError = nil", "failedDiscardKeepsVerification"),
    ("abandoned", "Refresh", "view.abandonedVerification = true", "", "abandonSurvivesFailedRead"),
    ("key-order", "Save", "if error == .unknown { uncertainEdit = sent }", "", "verificationBeforeKeyRetry"),
    ("retry-flush", "TextEditor", "if timer == nil { await enqueueWrite().value }", "", "inactiveDuringRetryRead"),
    ("retry-memory", "Choices", "shown.first(where: { $0.matchesIndependent(current) })", "shown.first(where: { _ in false })", "retryMemoryAfterFailedUnlink"),
    ("origin-base", "Choices", "origin.withBase($0.edit.base) == $0.edit", "origin == $0.edit", "continueAfterBaseChanges"),
    ("leave-pending", "TextEditor", "view.status == .saving || !view.copies.isEmpty", "view.status == .saving", "disputedExitPreservesAttempt"),
    ("hidden-interruption", "Refresh", "origin == sent, let version = sent.contentVersion", "false, let version = sent.contentVersion", "verificationBeforeKeyRetry"),
    ("memory-option", "State", "memory != nil && choice", "memory == nil && choice", "leaveDisputedMemory"),
    ("availability", "State", " && choice != .verifyPublication", "", "twoPublicationsBlockChoice"),
]
cases += second_round
third_round = [
    ("reload-review", "TextEditor", "await loadDraft()\n        await forget()", "await forget()", "reloadWithoutStoredCopy"),
    ("reload-unconfirmed", "TextEditor", "await loadDraft()\n        await forget()", "if stored == nil { await loadDraft() }\n        await forget()", "reloadRemovesUnconfirmedWrite"),
    ("reload-reason", "TextEditor", "if view.status == .changed { view.reloadError", "if false { view.reloadError", "refusedReloadSaysWhy"),
    ("exit-uncertain", "TextEditor", "            await inactive()\n        } else {", "            await endVisit()\n            return\n        } else {", "confirmedDiscardLeavesWithFailingDisk"),
    ("exit-involuntary", "TextEditor", "|| state.durable else { return }", "|| state.durable || true else { return }", "confirmedDiscardLeavesWithFailingDisk"),
    ("exit-copy", "TextEditor", "await forgetOwn()\n        }", "await forgetOwn()\n            if view.draftError != nil { return }\n        }", "confirmedDiscardLeavesUnremovableCopy"),
    ("exit-mismatch", "TextEditor", "await forgetOwn()\n        }", "await forgetOwn()\n            if visit.mismatch { return }\n        }", "confirmedDiscardLeavesAfterMismatch"),
    ("exit-input", "TextEditor", "!leaving, ", "", "leavingRefusesInput"),
    ("undo-upload", "Save", "try? await inspect()\n", "", "undoSurvivesFailedConclusion"),
    ("undo-revision", "Refresh", " || current.revision <= local.revision", "", "undoWithoutKeyKeepsRevision"),
    ("refusal-size", "Refresh", "known.sentHash == machine.base.sha256", "(uncertainEdit?.contentVersion?.size == machine.base.size || known.sentHash == machine.base.sha256)", "refusalWithSameLengthThirdParty"),
]
cases += third_round
owned = "guard written.contains(where: { $0?.matches(draft) == true }) else { return nil }"
possession = [
    ("own-reload", "Possession", owned, "", "reloadOffersUnseenCopy"),
    ("own-typing", "Possession", owned, "", "typingKeepsUnseenCopy"),
    ("own-exit", "Possession", owned, "", "leavingKeepsUnseenCopy"),
    ("own-short", "Possession", owned, "", "everyShortSequenceKeepsUnseenText"),
    ("own-long", "Possession", owned, "", "longSequencesKeepUnseenText"),
    ("offer", "Journal", "if held == nil, let draft = opening.draft { present([draft]) }", "", "reloadOffersUnseenCopy"),
    ("offer-blocks", "TextEditor", "view.pending.isEmpty, view.copies.isEmpty, !view.closed else", "view.pending.isEmpty, !view.closed else", "reloadOffersUnseenCopy"),
    ("unconfirmed", "Journal", "if error == .storage { unconfirmed = Written(origin: held.origin, edit: edit) }", "", "leavingRemovesUnconfirmedWrite"),
    ("exit-look", "TextEditor", "await forgetOwn()\n        }", "await forget()\n        }", "leavingRemovesUnconfirmedWrite"),
    ("exit-nothing", "TextEditor", "await forgetOwn()\n        }", "await forget()\n        }", "leavingWithNothingStoredHasNoError"),
    ("reason-discard", "TextEditor", "view.saveError = nil\n        view.reloadError = nil", "view.saveError = nil", "discardClearsReloadError"),
    ("reason-choice", "Choices", "view.reloadError = nil", "", "choiceClearsReloadError"),
    ("own-record", "Possession", "draft.reference.origin == origin && ", "", "choiceAfterReloadDecidesUnseenCopy"),
    ("old-reading", "Journal", "if current || !holdsText { await forget() }", "await forget()", "oldReadingDoesNotEraseDraft"),
    ("old-reading-short", "Journal", "if current || !holdsText { await forget() }", "await forget()", "everyShortSequenceKeepsUnseenText"),
    ("old-replace", "Refresh", " && !keepsDraft", "", "oldReadingDoesNotEraseDraft"),
    ("old-notice", "Refresh", "if keepsDraft { view.recovered = true }", "", "oldReadingAfterRefusedCleanup"),
    ("own-notice", "Refresh", "!view.dirty && holdsText", "holdsText", "unconfirmedDeletionIsNotDurable"),
    ("new-reading", "Refresh", "persist(current: true)", "persist()", "oldReadingDoesNotEraseDraft"),
    ("delete-truth", "Journal", "if error == .storage { await loadDraft() }", "", "unconfirmedDeletionIsNotDurable"),
    ("undo-unread", "Journal", " && view.saveError != .unknown", "", "undoSurvivesUnreadInventory"),
]
cases += possession


def run(args, cwd):
    return subprocess.run(args, cwd=cwd, timeout=120, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT)


def lane(number, package="Editor", mutations=None):
    # The tests and dependencies have already been built by SwiftPM. Relink
    # one changed module at a time, keeping both workers in temporary directories.
    selected = cases if mutations is None else mutations
    build = (packages / package / ".build/debug").resolve()
    listing = build / f"{package}PackageTests.product/Objects.LinkFileList"
    objects = [line for line in listing.read_text().splitlines() if f"/{package}.build/" not in line]
    with TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
        root = Path(tmp)
        shutil.copytree(packages / package / "Sources" / package, root / package)

        def test(*extra):
            compile_module = ["swiftc", "-j", "2", "-swift-version", "6", "-parse-as-library",
                              "-module-name", package, "-I", build / "Modules", "-enable-testing",
                              "-Xcc", f"-fmodule-map-file={packages}/Drafts/Sources/CDraftCrypto/module.modulemap",
                              "-Xcc", f"-fmodule-map-file={packages}/Machines/Sources/COpenSSL/module.modulemap",
                              "-whole-module-optimization", "-c", *sorted((root / package).glob("*.swift")),
                              "-o", f"{package}.o"]
            link = ["swiftc", "-j", "2", "-emit-executable", *objects, f"{package}.o",
                    "-l:libcrypto.so.3", "-o", f"{package}PackageTests.xctest"]
            for command in [compile_module, link]:
                result = run(command, root)
                if result.returncode:
                    raise RuntimeError(result.stdout)
            return run([f"./{package}PackageTests.xctest", "--testing-library", "swift-testing", *extra], root)

        def green():
            result = test()
            if result.returncode or "Test run with" not in result.stdout or "passed after" not in result.stdout:
                raise RuntimeError(result.stdout)
            print("green", number, flush=True)

        green()
        failures = []
        for label, module, before, after, name in selected[number::2]:
            path = root / package / (module + ".swift")
            source = path.read_text()
            if source.count(before) != 1:
                failures.append(label)
                print(label, "ambiguous or missing", flush=True)
                continue
            path.write_text(source.replace(before, after))
            try:
                result = test("--filter", name)
                if result.returncode and f"Test {name}() failed" in result.stdout and "recorded an issue" in result.stdout:
                    print("red", label, name, flush=True)
                else:
                    print(label, result.stdout[-800:], flush=True)
                    failures.append(label)
            except (RuntimeError, subprocess.TimeoutExpired) as error:
                print(label, str(error)[-800:], flush=True)
                failures.append(label)
            finally:
                path.write_text(source)
        green()
        return failures


if __name__ == "__main__":
    if sys.argv[1:] == ["--round2"]:
        cases = second_round
    elif sys.argv[1:]:
        requested = set(sys.argv[1:])
        cases = [case for case in cases if case[0] in requested]
        if len(cases) != len(requested):
            raise SystemExit("Unknown mutation")
    with ThreadPoolExecutor(max_workers=2) as pool:
        failures = sum(pool.map(lane, (0, 1)), [])
    print(len(cases) - len(failures), "detected, exceptions", failures)
    sys.exit(bool(failures))
