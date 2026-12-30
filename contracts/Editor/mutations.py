"""One regression per build in two disposable copies. See the contract for how to run it."""
import os
import re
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
    ("retry", "TextEditor", "guard state.canReadAgain", "guard view.readError != .dropped, state.canReadAgain", "retrySameBytes"),
    ("mode", "TextEditor", '== ".md"', '== ".txt"', "modesAndFocus"),
    ("path", "Visit", "[path, destination].map", "[destination].map", "modesAndFocus"),
    ("alias", "Visit", "[path, destination].map", "[path].map", "modesAndFocus"),
    ("first", "Text", "bytes.firstIndex(of: 10)", "bytes.lastIndex(of: 10)", "lineEndings"),
    ("final", "Text", "let final = bytes.last == 10", "let final = false", "lineEndings"),
    ("literalCR", "Text", "byte == 10 && result.last == 13", "byte == 10 && result.last == 13 && result.dropLast().last != 13", "lineEndings"),
    ("paste", "Text", "with: normalized(inserted).unicodeScalars", "with: inserted.unicodeScalars", "pasteUsesOnlyInsertedRange"),
    ("interval", "TextEditor", "after: .seconds(1)", "after: .milliseconds(999)", "oneSecondAndExit"),
    ("exit", "TextEditor", "await inactive()\n        guard !view.closed else { return }\n        guard !needsCopy", "guard !needsCopy", "oneSecondAndExit"),
    ("failedWrite", "Journal", "            if error == .storage { unconfirmed = Written(origin: held.origin, edit: edit) }\n            view.draftError = error", "            if error == .storage { unconfirmed = Written(origin: held.origin, edit: edit) }\n            view.draftError = nil", "slowAndFailedDisk"),
    ("original", "TextEditor", "show(opening)\n            if !found", "show(opening)\n            edit = found.withBase(machine.base)\n            if !found", "conflictKeepsOriginalBase"),
    ("equal", "TextEditor", "!found.text.utf8.elementsEqual(machine.text.utf8)", "found.text != machine.text", "equalAndUndo"),
    ("notice", "TextEditor", "view.recovered = true", "view.recovered = false", "recoveryAndConsent"),
    ("consent", "TextEditor", "guard question.kind == .discardRecovered, question.covers(state.question) else", "guard question.kind == .discardRecovered else", "answerToAnOldQuestion"),
    ("clean", "State", "allowed && dirty && status", "allowed && status", "statusAndNewerText"),
    ("saving", "State", "allowed && dirty && status != .saving", "allowed && dirty", "statusAndNewerText"),
    ("saveAgain", "Save", "} while view.draftError == nil && state.canSave", "} while false", "saveAndCloseWaits"),
    ("after", "Refresh", "let updated = latest.withBase(version, format: format)", "let updated = (remote ?? latest).withBase(version, format: format)", "saveAndCloseWaits"),
    ("base", "Save", "editor.adopt(version)", "editor.adopt(sent.base)", "saveAndCloseWaits"),
    ("wait", "Save", "closeAfterSave = true", "closeAfterSave = false", "saveAndCloseWaits"),
    ("onError", "Save", "await failed(error)", "close()", "failedSaveAndClose"),
    ("keepConflict", "Save", "if conflict {", "if false {", "conflictKeepsOriginalBase"),
    ("readOnly", "TextEditor", "&& view.status != .reloading && edit != nil", "&& edit != nil", "conflictKeepsOriginalBase"),
    ("dismiss", "TextEditor", "if view.prompt != nil { turn += 1 }", "", "answerToAnOldQuestion"),
    ("mismatch", "State", "sendObstacle == nil && !identityMismatch", "sendObstacle == nil", "visitMismatch"),
    ("visit", "TextEditor", "if visit.mismatch {", "if false {", "visitMismatch"),
    ("pending", "State", "        if let unconfirmed { return unconfirmed }\n        if needsDraftRetry", "        if needsDraftRetry", "pendingAcrossAliases"),
    ("destination", "Journal", "Set([path, destination])", "Set([path])", "damagedDestinationOnly"),
    ("damage", "State", "if !unreadable.isEmpty { return .unreadableCopies }", "", "damagedDestinationOnly"),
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
    ("E2-undo", "Refresh", "!followsPublication && view.pending.isEmpty", "view.pending.isEmpty", "undoneTextWaitsForALockedCheck"),
    ("E2-journal", "Journal", "!view.pending.isEmpty || view.needsDraftRetry || view.saveError == .unknown || claim", "!view.pending.isEmpty || view.saveError == .unknown || claim", "undoneTextWaitsForAHiddenSend"),
    ("E3", "Refresh", "stored != updated {", "stored != updated, false {", "autosaveBeforeVerificationRead"),
    ("E4", "Refresh", "adopt(machine.base, format: reconciledClean ? machine : nil)", "if stored == nil { adopt(machine.base, format: reconciledClean ? machine : nil) }", "autosaveBeforeVerificationRead"),
    ("E5-base", "Refresh", "if previous?.base != local.base", "if false", "newerInputAgainstThirdContent"),
    ("E5-size", "Refresh", "edit.base.size != remote.base.size || ", "", "sizeOrHashConflict"),
    ("E5-hash", "Refresh", " || edit.base.sha256 != remote.base.sha256", "", "sizeOrHashConflict"),
    ("E5-clear", "Refresh", "else if view.prompt == .conflict", "else if false", "verifiedAgainstThirdContent"),
    ("E6", "Refresh", "base.size == machine.base.size && base.sha256 == machine.base.sha256", "false", "notSentKeepsBase"),
    ("E7-before", "Refresh", "updateStatus()\n        await persist()", "updateStatus()", "journalDuringRead"),
    ("E7-tick", "Journal", "guard !view.closed, view.copies.isEmpty,\n              let held, let edit", "guard !view.closed, !retryingDraft, view.copies.isEmpty,\n              let held, let edit", "journalDuringRead"),
    ("E7-close", "TextEditor", "if busy && !retryingDraft { await stopReading() }", "if busy { return }", "journalDuringRead"),
    ("E7-late", "Refresh", "guard !view.closed else { return }\n            view.readError", "view.readError", "answerAtTheEndOfTheVisitChangesNothing"),
    ("E8-error", "Refresh", "view.readError = error\n            await enqueueWrite().value", "view.readError = error\n            timer = nil", "latestOnReadReturn"),
    ("E8-success", "Refresh", "await editor.persist(current: true)", "editor.timer = nil", "latestOnReadReturn"),
    ("note8", "Possession", "edit.withBase(draft.edit.base) == draft.edit", "edit.withBase(draft.edit.base) != draft.edit", "retryOwnCopy"),
    ("E9", "Journal", "guard stored != edit else", "guard !retryingDraft || stored != nil, stored != edit else", "recoveryAfterDiscard"),
    ("E10", "Journal", "            if error == .storage { unconfirmed = Written(origin: held.origin, edit: edit) }\n            view.draftError = error", "            if error == .storage { unconfirmed = Written(origin: held.origin, edit: edit) }\n            view.draftError = nil", "refreshWriteFailure"),
    ("E11", "TextEditor", "result.memory = view.copies.isEmpty ? nil : edit", "result.memory = view.copies.first?.edit", "unknownThenTwoCopies"),
    ("E11-defer", "TextEditor", "view.choice != .deferred && !view.previewing", "!view.previewing", "deferAndRevalidate"),
    ("E12-memory", "Choices", "using: current", "using: shown[0].edit", "restoreWhileEditing"),
    ("E12-stored", "Choices", "if edit == current {\n            edit = chosen", "if edit == current {\n            edit = current", "restoreStoredChoice"),
    ("E12-origin", "Choices", "using: current", "using: shown[0].edit", "unknownThenTwoCopies"),
    ("E12-continue", "Choices", "continuation: current.text", "continuation: nil", "continueActualCopy"),
    ("E12-references", "Choices", "seen: copies.map(\\.reference)", "seen: [selected]", "identicalCopies"),
    ("E12-changed", "Choices", "error == .stale ? .changed : .failed", ".failed", "deferAndRevalidate"),
    ("E12-failed", "Choices", "error == .stale ? .changed : .failed", ".changed", "failedChoicePreservesMemory"),
    ("E12-identical", "Journal", "if canCombine(copies)", "if false", "identicalCopies"),
    ("E12-pending", "Choices", "count > 1 ? .verifyPublication", "count > 2 ? .verifyPublication", "twoPublicationsBlockChoice"),
    ("note6", "TextEditor", "current.revision != machine.revision", "current.revision == machine.revision && false", "typingDuringRetryRead"),
]
reopened = [
    # Same five defects as the second review. The stored-choice interval
    # now rejects input, so M1 exercises the still-editable memory choice.
    ("M1", "Choices", "} else if case .memory = choice, let latest = edit, let newer = latest.after(chosen) {\n            edit = newer.withBase(chosen.base, format: chosen)", "} else {\n            edit = chosen", "memoryChoiceKeepsConcurrentInput"),
    ("M2", "Refresh", "let known = verification, generation != nil,", "let known = verification,", "verificationNeedsGeneration"),
    ("M3", "Save", "private func stopSaving() {\n        closeAfterSave = false", "private func stopSaving() {", "plainSaveAfterFailedClose"),
    ("M4", "Save", "if visit.mismatch {\n                    // It landed", "if false {\n                    // It landed", "mismatchOnSuccessfulResponse"),
    ("M5", "TextEditor", "guard !needsCopy || state.durable", "guard !view.dirty || state.durable", "failedFlushWhileVerifying"),
    ("R1-allowed", "State", "needsDraftRetry || saveError == .unknown", "saveError == .unknown", "reopenedRetryGate"),
    ("R2", "TextEditor", "edit = next\n        changes += 1\n", "edit = next\n        changes += 1\n        view.needsDraftRetry = false\n", "reopenedRetryGate"),
    ("R3", "Refresh", "adopt(machine.base, format: reconciledClean ? machine : nil)", "if let previous = edit?.base { adopt(previous) }", "noOldBaseAfterReopening"),
    ("R4-third", "Save", "editor.adopt(version)", "editor.adopt(sent.base)", "thirdRestoresEarlierPublication"),
    ("R5", "Refresh", "published = known.continuesPublication && known.sentHash == machine.base.sha256", "published = true", "thirdDuringVerification"),
    ("R6-ghost", "Journal", "return view.dirty || view.status == .saving", "return view.dirty || view.status == .saving || view.status == .saved", "noGhostAfterVerifiedSave"),
    ("R6-signal", "Refresh", "view.needsDraftRetry = false", "view.needsDraftRetry = true", "noGhostAfterVerifiedSave"),
    ("R7-restart", "Journal", "adopt(Version(size: UInt64(sent.fileBytes.count), seconds: nil, sha256: attempt.sentHash))", "adopt(attempt.base)", "recreatedBaseAcrossRestart"),
    ("R7-size", "Journal", "UInt64(sent.fileBytes.count)", "UInt64(edit!.fileBytes.count)", "recreatedBaseUsesExactSentBytes"),
    ("R7-third", "Save", "if view.recovered && !conflict", "if false", "recreatedBaseAcrossRestart"),
    ("R8-abandon", "Refresh", "if abandoningVerification {", "if false {", "abandonSurvivesFailedRead"),
    ("R8-retain", "Refresh", "else if !view.needsDraftRetry,", "else if true,", "abandonDoesNotRecapturePendingHash"),
    ("R9", "Journal", "let publishing = view.status == .saving ||", "let publishing =", "autosaveBeforeResponse"),
    ("R10-replace", "TextEditor", "!view.confirmingStoredCopy && ", "", "storedChoiceRejectsConcurrentInput"),
    ("R10-inventory", "Choices", "            accept(opening)", "            accept(opening)\n            view.confirmingStoredCopy = false", "storedChoiceStaysReadOnlyThroughInventory"),
    ("R10-signal", "Choices", "view.confirmingStoredCopy = true", "view.confirmingStoredCopy = false", "storedChoiceRejectsConcurrentInput"),
    ("R11", "Choices", "view.confirmingStoredCopy = false", "if view.choice != .failed { view.confirmingStoredCopy = false }", "storedChoiceFailureUnlocksInput"),
    ("R12", "Choices", "if case .stored = choice { view.confirmingStoredCopy = true }", "view.confirmingStoredCopy = true", "memoryChoiceKeepsConcurrentInput"),
    ("paths", "State", "needsDraftRetry || saveError == .unknown", "saveError == .unknown", "shortPublicationSequences"),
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
    ("R16-write", "Journal", "(hasLocalInput && (remotePrecedesEdit", "(true && (remotePrecedesEdit", "cleanAbandonHasNoDraft"),
    ("R17-saved", "Save", "finishVerification()", "", "successClearsPriorVerification"),
    ("R17-pending", "Refresh", "verification == nil, generation != nil, view.pending.isEmpty", "verification == nil, generation != nil", "abandonmentWaitsForInventory"),
    ("R17-abandon", "Refresh", "            verification = nil\n        } else", "        } else", "abandonmentDropsRetainedHash"),
]
cases += review + reopened + coincidence + transitions


second_round = [
    ("review-reload", "State", "if !idle { return .checking }", "if closed { return .checking }", "reloadCannotRaceVerification"),
    ("detached", "Refresh", "known.continuesPublication && known.sentHash", "known.sentHash", "independentOverSinglePublication"),
    ("binding", "Choices", "verification = view.abandonedVerification ? nil : copy.pending", "", "choosingUnrelatedCopyKeepsConflict"),
    ("clean-comparison", "Refresh", "let reconciledClean = !view.needsDraftRetry", "let reconciledClean = followsPublication && !view.needsDraftRetry", "equalWithoutAttemptAdoptsFormat"),
    ("restore-order", "TextEditor", "await forgetOwn()\n        guard", "finishVerification()\n        await forgetOwn()\n        guard", "failedDiscardKeepsVerification"),
    ("copies", "Refresh", "&& view.copies.isEmpty && view.pending.isEmpty", "&& view.pending.isEmpty", "disputedMemoryKeepsFormat"),
    ("unknown-write", "Journal", "view.status == .saving || view.saveError == .unknown ||", "view.status == .saving ||", "unknownJournalFollowsRebasedParent"),
    ("leave", "TextEditor", "if !view.closed { view.prompt = .leave }", "", "leaveAfterFailedCleanFlush"),
    ("leave-choice", "TextEditor", "} else if question.keepsCopies || leavesRecords(durable: state.durable) || leavesUnreadableCopy {", "} else if false {", "leavingKeepsAStoredChoice"),
    ("missing", "TextEditor", "if error == .missing", "if false", "missingFileOffersCopyOnly"),
    ("own-upload", "Refresh", " && !ownUpload", "", "pendingOwnUploadOnlyOffersVerification"),
    ("saved", "Save", "editor.origin = editor.stored", "", "savedTextIsNoLongerLocalInput"),
    ("terminal-line", "Refresh", "!late, edit?.fileBytes == machine.fileBytes", "false", "publishedTerminalLineIsClean"),
    ("discard-cause", "TextEditor", "view.readError = previousError", "view.readError = nil", "failedDiscardKeepsVerification"),
    ("abandoned", "Refresh", "view.abandonedVerification = true", "", "abandonSurvivesFailedRead"),
    ("key-order", "Save", "            uncertainEdit = sent\n", "", "verificationBeforeKeyRetry"),
    ("retry-flush", "TextEditor", "if timer == nil { await enqueueWrite().value }", "", "inactiveDuringRetryRead"),
    ("origin-base", "Choices", "Written(origin: lineage, edit: origin).matches($0)", "$0.reference.origin == lineage && $0.edit == origin", "continueAfterBaseChanges"),
    ("leave-pending", "TextEditor", "        if disputed {\n            if unsavedText", "        if false {\n            if unsavedText", "untouchedCopiesCloseWithoutQuestion"),
    ("hidden-interruption", "Journal", "uncertainEdit == sent, let version", "false, let version", "verificationBeforeKeyRetry"),
    ("memory-option", "State", "settled && choice != .deferred && choice != .verifyPublication", "false", "leaveDisputedMemory"),
    ("availability", "State", " && choice != .verifyPublication", "", "twoPublicationsBlockChoice"),
]
cases += second_round
third_round = [
    ("reload-review", "TextEditor", "await forgetOwn()\n        guard view.draftError", "await forget()\n        guard view.draftError", "reloadWithoutStoredCopy"),
    ("reload-unconfirmed", "TextEditor", "await forgetOwn()\n        guard view.draftError", "if stored == nil { await loadDraft() }\n        await forget()\n        guard view.draftError", "reloadRemovesUnconfirmedWrite"),
    ("reload-reason", "TextEditor", "if view.status == .changed { view.reloadError", "if false { view.reloadError", "refusedReloadSaysWhy"),
    ("exit-uncertain", "TextEditor", "            await inactive()\n            // The question said", "            await endVisit()\n            return .accepted\n            // The question said", "confirmedDiscardLeavesWithFailingDisk"),
    ("exit-involuntary", "TextEditor", "(disputed && !unsavedText) else", "(disputed && !unsavedText) || true else", "confirmedDiscardLeavesWithFailingDisk"),
    ("exit-copy", "TextEditor", "await forgetOwn()\n        }", "await forgetOwn()\n            if view.draftError != nil { return .accepted }\n        }", "confirmedDiscardLeavesUnremovableCopy"),
    ("exit-mismatch", "TextEditor", "await forgetOwn()\n        }", "await forgetOwn()\n            if visit.mismatch { return .accepted }\n        }", "confirmedDiscardLeavesAfterMismatch"),
    ("exit-input", "TextEditor", "!leaving && ", "", "leavingRefusesInput"),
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
    ("unconfirmed", "Journal", "if error == .storage { unconfirmed = Written(origin: held.origin, edit: edit) }", "", "unansweredWriteMayHaveReplacedTheCopy"),
    ("exit-look", "TextEditor", "await forgetOwn()\n        }", "await forget()\n        }", "leavingRemovesUnconfirmedWrite"),
    ("exit-nothing", "TextEditor", "await forgetOwn()\n        }", "await forget()\n        }", "leavingWithNothingStoredHasNoError"),
    ("reason-discard", "TextEditor", "view.saveError = nil\n        view.reloadError = nil", "view.saveError = nil", "discardClearsReloadError"),
    ("reason-choice", "Choices", "view.reloadError = nil", "", "choiceClearsReloadError"),
    ("own-record", "Possession", "draft.reference.origin == origin && ", "", "choiceAfterReloadDecidesUnseenCopy"),
    ("old-reading", "Journal", "if current || stored.map({ !same($0, edit) }) == true { await forget() }", "await forget()", "oldReadingDoesNotEraseDraft"),
    ("old-reading-short", "Journal", "if current || stored.map({ !same($0, edit) }) == true { await forget() }", "await forget()", "everyShortSequenceKeepsUnseenText"),
    ("old-replace", "Refresh", " && !keepsDraft", "", "oldReadingDoesNotEraseDraft"),
    ("old-notice", "Refresh", "if keepsDraft { view.recovered = true }", "", "oldReadingAfterRefusedCleanup"),
    ("own-notice", "Refresh", "!view.dirty && (mayBeStored || hasLocalInput && remotePrecedesEdit)", "mayBeStored", "unconfirmedDeletionIsNotDurable"),
    ("new-reading", "Refresh", "persist(current: true)", "persist()", "oldReadingDoesNotEraseDraft"),
    ("delete-truth", "Journal", "if error == .storage { await loadDraft() }", "", "unconfirmedDeletionIsNotDurable"),
    ("undo-unread", "Journal", " || view.saveError == .unknown || claim", " || claim", "undoSurvivesUnreadInventory"),
]
cases += possession
round_three = [
    ("hidden-screen", "Journal", "[stored, exchanged, unconfirmed?.edit].contains", "[stored, unconfirmed?.edit].contains", "returningKeyNeverErasesDraft"),
    ("swap-generated", "Journal", "[stored, exchanged, unconfirmed?.edit].contains", "[stored, unconfirmed?.edit].contains", "intermittentKeyKeepsUnseenText"),
    ("recovered-end", "Journal", "if !view.dirty, self.stored == nil, generation != nil { view.recovered = false }", "", "nothingRecoveredAfterMachineReturns"),
    ("ED1-pending", "State", "pending.contains { $0.original == path } ? .unconfirmedSave : ", "", "conflictSaysWhyNeitherActionWorks"),
    ("ED1-path", "State", ".unconfirmedSaveElsewhere(first.original)", "(first.original.isEmpty ? .checking : .unconfirmedSave)", "conflictNamesTheOtherPath"),
    ("ED1-draft", "State", "return draftError.map(Obstacle.draft)", "return nil", "onlyReloadWorksWithoutACopy"),
    ("ED2-undo", "TextEditor", "if !view.dirty && view.prompt == .conflict { view.prompt = nil }", "", "undoingAnswersTheConflict"),
    ("ED3-nothing", "Choices", "view.choiceOutcome = .nothingStored\n        }\n    }", "view.choiceOutcome = .unknown\n        }\n    }", "choiceTellsFourResultsApart"),
    ("ED3-left", "Choices", "view.choiceOutcome = .stored(remaining: copies.count - 1)", "view.choiceOutcome = .stored(remaining: 1)", "choiceTellsFourResultsApart"),
    ("ED3-unread", "Choices", "view.choiceOutcome = .storedUnchecked\n            failure", "view.choiceOutcome = .unknown\n            failure", "choiceTellsFourResultsApart"),
    ("ED3-unknown", "Choices", "view.choiceOutcome = .unknown\n            failure", "view.choiceOutcome = .nothingStored\n            failure", "choiceTellsFourResultsApart"),
    ("ED3-reread", "Journal", "if view.copies.isEmpty, chosen != nil { view.choiceOutcome = .storedUnchecked }", "", "failedReadingAfterLeftoversKeepsTheDecision"),
    ("ED4-seen", "Choices", "let seen = shown.map(\\.reference)", "let seen = ((try? await visit.drafts.copies(visit.scope, path: path)) ?? shown).map(\\.reference)", "deletingLeftoversUsesFreshReferences"),
    ("ED4-new", "Journal", "chosen.written.matches($0) || chosen.others.contains($0.reference) }", "!chosen.others.isEmpty || $0.edit == edit }", "newCopyIsNeverPartOfAnOldDecision"),
    ("ED4-typed", "TextEditor", "result.choiceOutcome = nil\n", "", "typingAfterLeftoversAsksAgain"),
    ("ED5-first", "Reading", "interrupt()\n        while", "while", "closingInterruptsTheFirstReading"),
    ("ED5-verify", "Reading", "interrupt()\n        while", "while", "closingInterruptsVerification"),
    ("ED6-reload", "Reading", "interrupt()\n        while", "while", "closingInterruptsReload"),
    ("ED6-status", "TextEditor", "if !view.closed { view.status = .changed }\n", "", "closingInterruptsReload"),
    ("ED6-local", "Reading", "while busy { await withCheckedContinuation { settled.append($0) } }", "", "closingWaitsForTheLocalExchange"),
    ("ED7-ask", "TextEditor", "if unsavedText { view.prompt = .leave } else { close() }", "view.prompt = .leave", "untouchedCopiesCloseWithoutQuestion"),
    ("ED8-silent", "TextEditor", "if unsavedText { view.prompt = .leave } else { close() }", "close()", "textBesideCopiesAsksBeforeLeaving"),
    ("ED8-generated", "TextEditor", "if unsavedText { view.prompt = .leave } else { close() }", "close()", "disputedSequencesKeepUnseenText"),
    ("ED8-stays", "TextEditor", "if try await !readCopies().isEmpty { return .stored }", "if try await !readCopies().isEmpty { return .none }", "textBesideCopiesAsksBeforeLeaving"),
    ("ED9-count", "State", "$0.reference != (chosen ?? continued)", "$0.reference != continued || true", "deletingLeftoversUsesFreshReferences"),
    ("ED9-text", "State", "editorText: unsaved && !shows", "editorText: dirty && !shows", "lossCountsWhatIsErased"),
    ("ED10-bind", "Choices", "bind(copy, choice, current)\n            present(copies)", "present(copies)", "repeatedChoiceNeverConflictsWithItsOwnUpload"),
    ("ED10-unknown", "Choices", "                tried = copy\n", "", "unknownChoiceKeepsItsOrigin"),
    ("ED11-own", "Refresh", "published = known.continuesPublication && ", "published = ", "realConflictSurvivesRepeatedChoice"),
    ("note6-left", "TextEditor", "inventory.unattributed.isEmpty ? .none : .unknown", "inventory.unattributed.isEmpty ? .stored : .unknown", "leavingSaysWhatStayed"),
    ("note7", "TextEditor", "copy.edit.text.utf8.elementsEqual(edit.text.utf8) { show(opening) }", "copy.edit.text.utf8.elementsEqual(edit.text.utf8) { }", "identicalUnseenCopyNeedsNoChoice"),
]
cases += round_three
round_four = [
    ("offer-undone", "TextEditor", "if !view.dirty && view.prompt == .conflict { view.prompt = nil }", "", "undoneSendHasNothingToOverwrite"),
    ("offer-generated", "TextEditor", "if !view.dirty && view.prompt == .conflict { view.prompt = nil }", "", "everyOfferedActionAnswers"),
    ("offer-unreadable", "State", "return ownUnreadable ? .unreadableCopies : nil", "return nil", "reloadIsNotOfferedOverAnUnreadableCopy"),
    ("offer-alias", "Journal", "if name == path { own = !inventory.own.isEmpty }", "own = own || !inventory.unreadable.isEmpty", "unreadableCopyOfAnotherPathDoesNotHoldReload"),
    ("loss1", "Journal", "[stored, exchanged, unconfirmed?.edit].contains", "[stored, unconfirmed?.edit].contains", "retypingKeepsUnseenText"),
    ("loss2", "Question", "&& copies == now.copies", "", "answerToAnOldQuestion"),
    ("loss3", "TextEditor", "guard !needsCopy || state.durable", "guard (!view.dirty && (!view.needsDraftRetry || !hasLocalInput)) || state.durable", "undoneTextAsksWhenItCannotBeKept"),
    ("loss3-generated", "TextEditor", "guard !needsCopy || state.durable", "guard (!view.dirty && (!view.needsDraftRetry || !hasLocalInput)) || state.durable", "sequencesAboutSendsKeepUnseenText"),
    ("slow-choice", "Choices", "        if refreshing {\n            await stopReading()", "        if refreshing {\n            return .changed", "slowCheckDoesNotHoldTheChoice"),
    ("slow-defer", "Choices", "        interrupt()\n        view.choice = .deferred", "        view.choice = refreshing ? view.choice : .deferred", "slowCheckDoesNotHoldTheChoice"),
    ("leaving-word", "TextEditor", "guard !view.closed, !copiesUnchecked else { return false }", "guard !view.closed else { return false }", "leavingSaysWhatHappensToTheCopy"),
    ("earlier-choice", "Choices", "if restoreOutcome(hidden: hidden) { return }", "", "failedRepetitionKeepsTheStoredChoice"),
    ("memory-held", "Reading", "let task = Task { [weak self] in", "let task = Task { [weak self, held = self] in\n                defer { withExtendedLifetime(held) {} }", "closedEditorLeavesMemoryBeforeTheAnswer"),
]
cases += round_four

round_five = [
    # A question answers for nothing but what it showed, once.
    ("old-answer", "Question", "return editor == now.editor && turn == now.turn && sameContent(now)", "return kind == now.kind", "answerToAnOldQuestion"),
    ("old-answer-leave", "Question", "return editor == now.editor && turn == now.turn && sameContent(now)", "return kind == now.kind", "lateAnswersKeepUnseenText"),
    ("old-answer-drawn", "Question", "return editor == now.editor && turn == now.turn && sameContent(now)", "return kind == now.kind", "sequencesAboutQuestionsKeepUnseenText"),
    ("choice-text", "Choices", "question.covers(state.question(choosing: choice)) else { return refuse(question) }\n        if", "state.question(choosing: choice)?.copies == question.copies else { return refuse(question) }\n        if", "confirmationDoesNotCoverLaterText"),
    ("leave-text", "TextEditor", "guard question.kind == .leave, question.covers(state.question) else", "guard question.kind == .leave else", "answerToLeaveDoesNotCoverLaterText"),
    ("same-text", "Question", "changes == now.changes && ", "", "answerToAnOldQuestion"),
    ("machine-read", "Question", "&& machine == now.machine", "", "answerToAnOldQuestion"),
    ("attempt", "Question", "attempts == now.attempts && ", "", "answerToAnOldQuestion"),
    ("once", "Question", "turn == now.turn && ", "", "answerToAnOldQuestion"),
    ("wait-choice", "Choices", "            guard question.covers(state.question(choosing: choice)) else { return refuse(question) }\n        }", "        }", "keystrokeDuringTheWaitKeepsItsText"),
    ("wait-leave", "TextEditor", "            guard question.covers(state.question) else { return .changed }\n        }", "        }", "keystrokeDuringTheWaitKeepsItsText"),
    ("overwrite-closes", "Save", "        await submit(.resolveConflict)", "        view.prompt = nil", "everyOfferedActionAnswers"),
    # Rare losses and false statements.
    ("undone-loss", "State", "editorText: unsaved && !shows", "editorText: dirty && unsaved && !shows", "disputeCountsUndoneTextAfterAnUnknownSend"),
    ("late-answer", "Refresh", "remotePrecedesEdit = late", "remotePrecedesEdit = false", "oldAnswerWithTheSameTextKeepsACopy"),
    ("late-line", "Refresh", "!late, edit?", "edit?", "oldAnswerWithTheSameTextKeepsACopy"),
    ("blind-repeat", "Choices", "                    view.choiceOutcome = before\n                    return", "", "failedReadingKeepsTheEarlierResult"),
    ("erased-earlier", "Choices", "view.erasedEarlier = false } else { view.erasedEarlier = true }", "view.erasedEarlier = false }", "failedReadingKeepsTheEarlierResult"),
    # A send removed the copy, and the editor must notice.
    ("consumed", "Journal", "        await noticeConsumed()\n", "", "unconfirmedSettlementStoresTheTextAgain"),
    ("consumed-leave", "Journal", "        await noticeConsumed()\n", "", "leavingDuringASendKeepsRetypedText"),
    ("consumed-mismatch", "Journal", "        await noticeConsumed()\n", "", "mismatchAfterASendKeepsTheText"),
    ("consumed-drawn", "Journal", "        await noticeConsumed()\n", "", "sequencesAboutSendsKeepUnseenText"),
    ("broken-promise", "TextEditor", "if !question.loss.editorText, unsavedText {", "if false {", "leavingDuringASendKeepsRetypedText"),
    ("unseen-promise", "TextEditor", "!view.pending.isEmpty && view.draftError == nil else", "!view.pending.isEmpty else", "aliasPendingDoesNotPromiseACopyAfterFailedLocalWrite"),
    ("forgotten-reading", "TextEditor", "            remote = machine\n            remotePrecedesEdit = landings != landed\n            view.status = .changed", "            view.status = .changed", "refusedReloadRemembersTheMachine"),
    ("unseen-copy", "Journal", "                guard copies != nil else { return }\n", "", "failedOptionalCopyReadDoesNotBlockSending"),
    ("unseen-answer", "TextEditor", "        guard !copiesUnchecked else { return true }\n", "", "deviceLockedAfterTheQuestionAsksAgain"),
    # Two protections now cover the same loss, so the drawn sequences need both gone.
    ("unseen-drawn", "TextEditor", "        guard !copiesUnchecked else { return true }\n        let stored = view.copies.filter(outlivesItsSend).map(\\.edit)\n            + [held?.edit].compactMap { $0 }.filter(outlivesItsSend)", "        let stored = view.copies.map(\\.edit) + [held?.edit].compactMap { $0 }", "sequencesAboutSendsKeepUnseenText"),
    ("unseen-checked", "TextEditor", "default: return draftReadFailed || draftReadsInProgress > 0", "default: return draftReadsInProgress > 0", "uncheckedDeviceIsNotAnEmptyOne"),
    ("unseen-kept", "TextEditor", "guard !view.closed, !copiesUnchecked else { return false }", "guard !view.closed else { return false }", "laterCopyNobodyCanSeeIsNotPromised"),
    ("unseen-durable", "TextEditor", "result.durable = !copiesUnchecked && edit != nil", "result.durable = edit != nil", "copyLeftUnseenIsCountedAgain"),
    ("seen-again", "Journal", "            draftReadFailed = false\n            if wasUnchecked { view.draftError = nil }", "            if wasUnchecked { view.draftError = nil }", "copyLeftUnseenIsCountedAgain"),
    ("hidden-copy", "Journal", "let copies = try? await readCopies()", "let copies = try? await visit.drafts.copies(visit.scope, path: path)", "missingContentKeyWarnsBeforeLeavingAndPreservesCopy"),
    ("replaced-copy", "Journal", "if replaced || !kept {", "if !kept {", "unansweredWriteIsRecognizedDuringASend"),
    ("replaced-hidden", "Journal", "if unconfirmed != nil { throw DraftError.unavailableNow }", "", "unansweredWriteMayHaveReplacedALaterCopy"),
    ("dispute-taken", "Journal", "if try await holds(copy.reference.origin) { continue }", "if true { continue }", "disputedCopyTakenByACheckIsNotCounted"),
    ("dispute-kept", "TextEditor", "guard !view.closed, !copiesUnchecked else { return false }", "guard !view.closed else { return false }", "disputedCopyTakenByACheckIsNotCounted"),
    ("settled-elsewhere", "Journal", "            remotePrecedesEdit = true\n            landings += 1", "            landings += 1", "undoneTextOutlivesASendSomeoneElseSettled"),
    ("promise-elsewhere", "Journal", "                try await inspect()\n            } else { return }", "                return\n            } else { return }", "settledSendOfAnotherPathLeavesNoPromise"),
    ("mismatch-landed", "Save", "                    remotePrecedesEdit = true\n", "", "mismatchAfterASendKeepsUndoneText"),
    ("hidden-leftover", "Journal", "view.copies.count - 1 + hidden)", "view.copies.count - 1)", "hiddenLeftoverStillCounts"),
    ("hidden-leftover-again", "Choices", "await hiddenLeftovers(earlier, beside: copies)", "0", "hiddenLeftoverStillCounts"),
    ("sent-text", "Question", "leavingKeepsRecords ? unsaved : needsCopy", "needsCopy", "leavingAStoredSendKeepsTheText"),
]
cases += round_five

leave_now = "if view.status != .saving { await save() }"
# A text typed during a reading is kept twice: it is not replaced by an answer
# of other content, nor by a late one. Without both, the reading wins.
kept_twice = """hasLocalInput && remotePrecedesEdit) && edit?.text.utf8.elementsEqual(machine.text.utf8) == false
        if keepsDraft { view.recovered = true }
        // This answer was asked for before a text typed during the reading, or
        // before a send of another opening ended. A different version may not
        // replace it, and an equal one keeps its edit, or nothing would tell it
        // from the Machine's.
        if mayReplace && !late &&"""
kept_never = kept_twice.replace("hasLocalInput && remotePrecedesEdit)", "false)").replace(" && !late", "")
round_six = [
    # An answer older than the text on screen.
    ("late-undone", "Refresh", kept_twice, kept_never, "undoneDuringAReadingIsNotReplaced"),
    ("late-undone-generated", "Refresh", kept_twice, kept_never, "lateAnswersKeepRetypedText"),
    ("late-equal", "Refresh", "mayReplace && !late &&", "mayReplace &&", "undoneDuringAnEqualReadingKeepsACopy"),
    ("late-equal-drawn", "Refresh", "mayReplace && !late &&", "mayReplace &&", "sequencesAboutAnswersKeepUnseenText"),
    ("late-save", "Save", "            editor.remotePrecedesEdit = news || editor.changes != known\n", "", "retypedDuringASaveKeepsACopy"),
    ("late-save-generated", "Save", "            editor.remotePrecedesEdit = news || editor.changes != known\n", "", "lateAnswersKeepRetypedText"),
    ("late-closing", "Save", "        if changes != known { remotePrecedesEdit = true }\n", "", "wordsTypedWhileTheSaveSettlesKeepACopy"),
    ("closing-loses", "Save", "if !view.dirty, await finishClosing(known: known) { return }", "if !view.dirty { return close() }", "retypedDuringSaveAndCloseAsksWhenItCannotBeKept"),
    ("closing-loses-generated", "Save", "if !view.dirty, await finishClosing(known: known) { return }", "if !view.dirty { return close() }", "lateAnswersKeepRetypedText"),
    ("closing-silent", "Save", "        if needsCopy { view.remainder = .stored }\n", "", "retypedDuringSaveAndCloseKeepsACopy"),
    ("closing-later", "Save", "        closeAfterSave = false\n        guard !needsCopy", "        guard !needsCopy", "retypedDuringSaveAndCloseAsksWhenItCannotBeKept"),
    ("closing-unsent", "Save", "        if view.dirty { return false }\n", "", "wordsTypedAtTheEndGoInAnotherSend"),
    # Leaving without sending, which the independent check used to accept.
    ("never-sent", "Save", leave_now, leave_now.replace("await save()", "close()"), "everyOfferedActionAnswers"),
    ("never-sent-generated", "Save", leave_now, leave_now.replace("await save()", "close()"), "lateAnswersKeepRetypedText"),
    # A question of another editor, or of an earlier opening.
    ("other-editor", "Question", "editor == now.editor && ", "", "questionBelongsToTheEditorThatAsked"),
    ("other-opening", "Question", "editor == now.editor && ", "", "questionBelongsToTheOpeningThatAsked"),
    ("other-choice", "Question", "editor == now.editor && ", "", "choiceBelongsToTheEditorThatAsked"),
    ("other-choice-state", "Choices", "question.editor == id, ", "", "choiceBelongsToTheEditorThatAsked"),
    # The send of another path.
    ("other-send", "Journal", "                    do { try await inspect() } catch { return }\n", "", "nextWriteNoticesTheOtherSend"),
    ("other-send-own", "Journal", "if !view.pending.isEmpty, !view.pending.contains(where: { $0.original == path }) {", "if !view.pending.isEmpty {", "ownSendStillWaitsForTheComparison"),
    ("other-send-told", "Save", "for editor in next { await editor.sendLanded() }", "", "saveReturnsWhenTheOtherSendEnds"),
    # What the screen reads.
    ("change-text", "Question", "return said ? .text : .other", "return .other", "changedAnswerSaysWhatChanged"),
    ("change-copies", "Question", "if copies != now.copies { return .copies }", "", "changedAnswerSaysWhatChanged"),
    ("change-other", "Question", "return said ? .text : .other", "return .text", "changedAnswerSaysWhatChanged"),
    ("unchecked-check", "Journal", "            draftReadFailed = true\n            throw error", "            throw error", "uncheckedDeviceIsNotAnEmptyOne"),
    ("unchecked-full", "TextEditor", "|| view.draftError == .unavailableNow\n", "|| view.draftError != nil\n", "uncheckedDeviceIsNotAnEmptyOne"),
    # What the independent check proved.
    ("taken-copy", "TextEditor", "[held?.edit].compactMap { $0 }.filter(outlivesItsSend)", "[held?.edit].compactMap { $0 }", "leavingDoesNotCountTheCopyTheSendWillTake"),
    ("taken-untouched", "TextEditor", "!isSent(stored) || stored.revision == edit?.revision", "!isSent(stored)", "leavingDoesNotCountTheCopyTheSendWillTake"),
    ("taken-earlier", "TextEditor", "\n            || view.pending.contains { $0.original == path && $0.revision == stored.revision }", "", "leavingDoesNotCountTheCopyOfAnEarlierSend"),
    ("taken-disputed", "TextEditor", "view.copies.filter(outlivesItsSend).map", "view.copies.map", "disputeDoesNotCountTheCopyTheCheckWillTake"),
    ("taken-same-words", "State", "unsaved && !shows(selected)", "unsaved", "disputeDoesNotCountTheCopyTheCheckWillTake"),
    ("landed-flag", "Save", "        remotePrecedesEdit = true\n        landings += 1", "        landings += 1", "newsWithoutAReadingKeepsUndoneText"),
    ("landed-count", "Save", "        landings += 1\n", "", "newsBeforeTheFirstWordOutlivesAnOlderReading"),
    ("beside-line-break", "Refresh", "machine.fileBytes, !claim.besideASend {", "machine.fileBytes {", "finalLineBreakWaitsForAnotherSend"),
    ("keeps-unreadable", "TextEditor", "stored == nil { return leavesUnreadableCopy && !sending }", "stored == nil { return true }", "inventoryDoesNotPromiseUnreadableCopyDuringSend"),
    ("keeps-unreadable-own", "TextEditor", "return leavesUnreadableCopy && !sending", "return leavesUnreadableCopy", "inventoryOnlyUnreadableCopyIsNotPromisedDuringOwnSave"),
    ("keeps-unreadable-idle", "TextEditor", "return leavesUnreadableCopy && !sending", "return false", "inventoryOnlyUnreadableCopyStaysWhenLeavingWithoutSend"),
    ("request-hidden", "TextEditor", "closeAfterSave && !view.closed\n", "false\n", "requestToCloseOutlivesTheFirstOfTwoSends"),
    ("request-between", "TextEditor", "closeAfterSave && !view.closed\n", "closeAfterSave && view.status == .saving\n", "wordsTypedAtTheEndGoInAnotherSend"),
    ("request-identity", "Save", "            if visit.mismatch { closeAfterSave = false }\n", "", "requestToCloseEndsWithTheIdentity"),
    ("landed-hidden", "Save", "        remotePrecedesEdit = true\n        landings += 1", "", "newsDuringALockOutlivesAnOlderReading"),
    # A send of another opening that the device hides.
    ("beside-copy", "Journal", " || claim.besideASend)", ")", "undoneTextOutlivesAHiddenSendStillOnItsWay"),
    ("beside-reading", "Refresh", "let mayReplace = !hasLocalInput || (!followsPublication && view.pending.isEmpty && !claim.besideASend)", "let mayReplace = !hasLocalInput || (!followsPublication && view.pending.isEmpty)", "undoneTextThatCannotBeKeptWaitsForAnotherSend"),
    ("beside-begin", "Save", "            claim.beginSend()\n", "", "undoneTextOutlivesAHiddenSendStillOnItsWay"),
    ("beside-end", "Visit", "registry.sends[key]?.remove(id)", "_ = id", "newsOfASendOutlivesAnOlderReading"),
    ("news-told", "Refresh", "typed || news && hasLocalInput", "typed", "newsDuringALockOutlivesAnOlderReading"),
    ("news-untouched", "Refresh", "news && hasLocalInput", "news", "untouchedTextFollowsAReadingOlderThanTheNews"),
    ("news-check", "Refresh", "remotePrecedesEdit = late || news", "remotePrecedesEdit = late", "newsBeforeTheFirstWordOutlivesAnOlderReading"),
    ("news-first", "TextEditor", "            remotePrecedesEdit = landings != landed\n            edit = machine", "            edit = machine", "newsBeforeTheFirstWordOutlivesAnOlderReading"),
    ("news-reload", "TextEditor", "\n        remotePrecedesEdit = landings != landed\n", "\n", "newsBeforeTheFirstWordOutlivesAnOlderReading"),
    ("news-reload-refused", "TextEditor", "            remotePrecedesEdit = landings != landed\n            view.status = .changed", "            view.status = .changed", "newsBeforeTheFirstWordOutlivesAnOlderReading"),
    ("news-dropped", "TextEditor", "remotePrecedesEdit ? nil : landings", "landings", "droppingTheRecoveredTextKeepsTheNews"),
    ("news-own", "Save", "news || editor.changes != known", "editor.changes != known", "newsDuringItsOwnSendOutlivesTheAnswer"),
    ("news-own-text", "Save", "news ? 0 : sent.revision", "sent.revision", "newsDuringItsOwnSendOutlivesTheAnswer"),
    ("keeps-sent", "TextEditor", "        if stored.map(isBeingSent) ?? true, sending { return false }\n", "", "keepsCopiesIsNotTheCopyBeingSent"),
    ("keeps-written-again", "TextEditor", "stored.map(isBeingSent)", "stored.map(isSent)", "leavingAStoredSendKeepsTheText"),
    ("keeps-disputed", "TextEditor", "return view.copies.contains { !($0.pending != nil && sending) }", "return true", "keepsCopiesDoesNotCountTheSentOneInADispute"),
    ("keeps-reopened", "TextEditor", "view.status == .saving || claim.besideASend }", "view.status == .saving }", "keepsCopiesIsNotTheCopyBeingSent"),
    ("postponed", "Question", "        if case .choice = kind, state.choice == .deferred { return .other }\n", "", "postponedChoiceIsAChange"),
    ("first-older", "TextEditor", "remotePrecedesEdit || claim.besideASend {", "claim.besideASend {", "copyOutlivesAFirstReadingOlderThanTheSend"),
    ("first-beside", "TextEditor", "remotePrecedesEdit || claim.besideASend {", "remotePrecedesEdit {", "copyOutlivesAFirstReadingOlderThanTheSend"),
    ("close-once-more-asks", "TextEditor", "(view.dirty && !verifying) {\n            view.prompt = .leave", "(view.dirty && !verifying) {\n            close()", "closingOnceMoreAfterSaveAndClose"),
    ("close-once-more", "TextEditor", "            await endVisit()\n            if !view.closed { view.prompt = .leave }", "            view.prompt = .leave", "closingOnceMoreAfterSaveAndClose"),
    ("news-device", "Journal", "            landings += 1\n", "", "newsFromTheDeviceOutlivesAnOlderReading"),
    ("late-nothing", "TextEditor", "        if reading != nil { remotePrecedesEdit = true }\n", "", "undoneDuringAReadingThatBringsNothingKeepsACopy"),
    ("late-nothing-generated", "TextEditor", "        if reading != nil { remotePrecedesEdit = true }\n", "", "lateAnswersKeepRetypedText"),
    ("look-again", "Journal", "} else if sendOpen, held == nil {", "} else if sendOpen, held == nil, view.closed {", "copyCountsAgainAfterALockedCheck"),
    ("look-again-base", "Journal", "if let opening = await loadDraft(), opening.draft == nil { adoptConsumed(attempt) }", "_ = attempt; await loadDraft()", "consumedCopyFoundAfterALockGivesItsBase"),
    ("ask-again-leave", "Save", "closeAfterSave ? .leave : intent", "closeAfterSave ? nil : intent", "anActionThatCouldNotSendAsksAgain"),
    ("ask-again-why", "Save", "closeAfterSave ? .leave : intent", "closeAfterSave ? nil : intent", "refusedSaveAndCloseSaysWhy"),
    ("ask-again-conflict", "Save", "intent == .resolveConflict ? .conflict : nil }", "nil }", "anActionThatCouldNotSendAsksAgain"),
    ("change-identity", "Question", "if mismatch != now.mismatch { return .other }", "", "changedIdentityIsAChange"),
    ("change-copies-first", "Question", "if copies != now.copies { return .copies }\n        if mismatch != now.mismatch { return .other }", "if mismatch != now.mismatch { return .other }\n        if copies != now.copies { return .copies }", "changedCopiesComeBeforeTheIdentity"),
]
cases += round_six


def check_targets():
    folder = packages / "Editor" / "Sources" / "Editor"
    sources = {}
    failures = 0
    for label, module, before, _, _ in cases:
        path = folder / (module + ".swift")
        if path not in sources:
            sources[path] = path.read_text() if path.is_file() else ""
        matches = sources[path].count(before)
        if matches != 1:
            print(f"{label}: {path.name} has {matches} matches, expected one")
            failures += 1
    print(f"{len(cases) - failures}/{len(cases)} mutation targets match exactly once")
    return bool(failures)


def run(args, cwd):
    return subprocess.run(args, cwd=cwd, timeout=240, text=True, stdout=subprocess.PIPE,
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
            # Only the tests these negatives name. The whole suite runs in CI.
            names = sorted({case[-1] for case in selected[number::2]})
            result = test(*[word for name in names for word in ("--filter", name)])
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
                if result.returncode and re.search(rf"Test {name}\([^)]*\) (with \d+ test cases )?failed", result.stdout) and "recorded an issue" in result.stdout:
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
    if sys.argv[1:] == ["--check-targets"]:
        sys.exit(check_targets())
    if sys.argv[1:] == ["--round2"]:
        cases = second_round
    elif sys.argv[1:] == ["--round3"]:
        cases = round_three
    elif sys.argv[1:] == ["--round4"]:
        cases = round_four
    elif sys.argv[1:] == ["--round5"]:
        cases = round_five
    elif sys.argv[1:] == ["--round6"]:
        cases = round_six
    elif sys.argv[1:]:
        requested = set(sys.argv[1:])
        cases = [case for case in cases if case[0] in requested]
        if len(cases) != len(requested):
            raise SystemExit("Unknown mutation")
    with ThreadPoolExecutor(max_workers=2) as pool:
        failures = sum(pool.map(lane, (0, 1)), [])
    print(len(cases) - len(failures), "detected, exceptions", failures)
    sys.exit(bool(failures))
