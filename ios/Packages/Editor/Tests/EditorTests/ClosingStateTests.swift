@testable import Editor
import Foundation
import Testing
@testable import Drafts

/// Two copies in dispute where only the first carries a pending publication.
private func disputeWithOnePending(_ lab: Lab) async throws -> TextEditor {
    func put(_ value: String, pending: Bool) async throws {
        let open = try await lab.store.load(lab.scope, path: path)
        let edit = Edit(text: value, crlf: false, finalNewline: true, base: version("original\n"), revision: 3)
        try await lab.store.store(edit, generation: open.generation)
        if pending {
            let ref = try await lab.store.beginSave(edit, destination: path, host: key,
                sentHash: version("sent", 3).sha256, generation: open.generation)
            try await lab.store.markPublishing(ref, generation: open.generation)
        }
    }
    try await put("first", pending: true)
    lab.disk.rotateIndex(to: 2, key: 7)
    try await put("second", pending: false)
    lab.disk.restoreIndexes()
    return try await lab.open()
}

@Test func forcedExitReportsTheDraftWrittenAtClose() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.inactive()
    #expect(await !editor.state.dirty)

    // Input after the first flush still belongs to this opening.
    await editor.type("texto final")
    #expect(await !editor.state.durable)
    await editor.endVisit()

    let closed = await editor.state
    #expect(closed.closed && closed.remainder == .stored)
    #expect(try await lab.draft()?.edit.text == "texto final")
}

@Test func forcedExitUsesTheSaveResultIfItArrivesAfterTheFirstFlush() async throws {
    let lab = try await Lab()
    let gate = Gate()
    let editor = try await lab.open()
    await editor.type("texto publicado")
    await lab.machine.saving(gate: gate)
    let save = Task {
        await editor.save()
        await gate.returned()
    }
    await gate.wait()
    await editor.inactive()
    let before = await editor.state
    #expect(before.dirty && before.durable)

    await gate.resume()
    await save.value
    #expect(await editor.state.status == .saved)
    await editor.endVisit()

    let closed = await editor.state
    #expect(closed.closed && closed.remainder == nil)
    #expect(try await lab.draft() == nil)
}

@Test(arguments: [false, true])
func forcedExitDistinguishesTheSendingCopyFromALaterEdit(_ newEdit: Bool) async throws {
    let lab = try await Lab()
    let gate = Gate()
    let editor = try await lab.open()
    await editor.type("texto em envio")
    await lab.machine.saving(gate: gate)
    let save = Task {
        await editor.save()
        await gate.returned()
    }
    await gate.wait()
    if newEdit { await editor.type("texto posterior") }
    await editor.endVisit()

    let closed = await editor.state
    #expect(closed.closed)
    #expect(closed.remainder == (newEdit ? .stored : .unknown))
    #expect(try await lab.draft()?.edit.text == (newEdit ? "texto posterior" : "texto em envio"))
    await gate.resume()
    await save.value
    #expect(try await lab.draft()?.edit.text == (newEdit ? "texto posterior" : nil))
}

// MARK: Confirmed discard closes

@Test func discardAndCloseClosesWhenDeleteFails() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    lab.disk.refuseDelete.withLock { $0 = true }
    await editor.requestClose()
    let asked = try #require(await editor.state.question)
    #expect(asked.loss.editorText && !asked.keepsCopies)
    #expect(await editor.discardAndClose(asked) == .accepted)
    let state = await editor.state
    #expect(state.closed)
    #expect(state.draftError == .storage)
    #expect(state.remainder == .stored)
    #expect(try await lab.draft()?.edit.text == "mine")
}

@Test(arguments: ["recovered", "stillFailing", "unreadable", "nothingStored"])
func discardAndCloseClosesWithOldDraftError(_ scenario: String) async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    if scenario != "nothingStored" {
        await editor.type("first")
        await editor.inactive()
    }
    lab.disk.fail.withLock { $0 = true }
    await editor.type("second")
    await editor.inactive()
    try #require(await editor.state.draftError == .storage)
    switch scenario {
    case "recovered", "nothingStored":
        lab.disk.fail.withLock { $0 = false }
    case "unreadable":
        lab.disk.fail.withLock { $0 = false }
        lab.disk.failRead.withLock { $0 = true }
    case "stillFailing":
        break
    default: break
    }
    await editor.requestClose()
    let asked = try #require(await editor.state.question)
    #expect(asked.loss.editorText)
    #expect(await editor.discardAndClose(asked) == .accepted)
    let state = await editor.state
    #expect(state.closed)
    switch scenario {
    case "recovered", "nothingStored":
        #expect(state.draftError == nil)
        #expect(state.remainder == EditorState.Remainder.none)
        #expect(try await lab.draft() == nil)
    case "stillFailing":
        #expect(state.draftError == .storage)
        #expect(state.remainder == .stored)
        #expect(try await lab.draft()?.edit.text == "first")
    case "unreadable":
        #expect(state.draftError == .storage)
        #expect(state.remainder == .unknown)
    default: break
    }
}

@Test func discardAndCloseWithUncertainSendClosesOnConfirmedLoss() async throws {
    // Confirmed loss with a failing disk closes and preserves the pending attempt.
    do {
        let lab = try await Lab()
        let editor = try await lab.open()
        await editor.type("sent")
        await lab.machine.saving(.unknown)
        await editor.save()
        try #require(await editor.state.pending.count == 1)
        lab.disk.fail.withLock { $0 = true }
        await editor.type("later")
        await editor.inactive()
        await editor.requestClose()
        let asked = try #require(await editor.state.question)
        #expect(asked.loss.editorText && asked.keepsCopies)
        #expect(await editor.discardAndClose(asked) == .accepted)
        let state = await editor.state
        #expect(state.closed && state.draftError == .storage && state.remainder == .stored)
        lab.disk.fail.withLock { $0 = false }
        #expect(try await lab.draft()?.edit.text == "sent")
        #expect(try await lab.visit.inventory().pending.count == 1)
    }

    // When the question promised the text stays and the device locks before the
    // answer, discardAndClose returns changed and asks again with loss.editorText.
    // Confirming that second question closes.
    do {
        let lab = try await Lab()
        let editor = try await lab.open()
        await editor.type("sent")
        await lab.machine.saving(.unknown)
        await editor.save()
        await editor.requestClose()
        let promised = try #require(await editor.state.question)
        #expect(!promised.loss.editorText && promised.keepsCopies)
        lab.disk.locked.withLock { $0 = true }
        #expect(await editor.discardAndClose(promised) == .changed)
        #expect(await !editor.state.closed)
        let reasked = try #require(await editor.state.question)
        #expect(reasked.loss.editorText && !reasked.keepsCopies)
        #expect(await editor.discardAndClose(reasked) == .accepted)
        #expect(await editor.state.closed)
        #expect(await editor.state.remainder == .unknown)
    }

    // Send still in flight without an answer and a failing disk: confirmed loss closes.
    do {
        let lab = try await Lab(), gate = Gate()
        let editor = try await lab.open()
        await editor.type("sent")
        await lab.machine.saving(gate: gate)
        let saving = Task {
            await editor.save()
            await gate.returned()
        }
        await gate.wait()
        try #require(await lab.machine.saves.count == 1)
        lab.disk.fail.withLock { $0 = true }
        await editor.type("later")
        await editor.requestClose()
        let asked = try #require(await editor.state.question)
        #expect(asked.loss.editorText)
        #expect(await editor.discardAndClose(asked) == .accepted)
        #expect(await editor.state.closed)
        lab.disk.fail.withLock { $0 = false }
        await gate.resume()
        await saving.value
    }
}

// MARK: Unchecked device never promises stored text or copies

/// A stored choice with leftovers stops promising durability or kept copies while
/// the last device check failed, asks before leaving, and recovers after a good read.
@Test(arguments: [true, false], [true, false])
func storedChoiceWithLeftoversIsNotDurableAfterFailedCheck(withPending: Bool, locked: Bool) async throws {
    let lab = try await Lab()
    let editor = withPending ? try await disputeWithOnePending(lab) : try await disputed(lab, ["first", "second"])
    let second = try await copy("second", in: editor)
    lab.disk.refuseDelete.withLock { $0 = true }
    await editor.answer(.stored(second))
    lab.disk.refuseDelete.withLock { $0 = false }
    try #require(await editor.state.choiceOutcome == .stored(remaining: 1))
    try #require(await editor.state.durable)
    try #require(await editor.state.leavingKeepsCopies)

    if locked { lab.disk.locked.withLock { $0 = true } } else { lab.disk.failRead.withLock { $0 = true } }
    let expectedError: DraftError = locked ? .unavailableNow : .storage

    if withPending {
        await editor.inactive()
        let afterInactive = await editor.state
        #expect(afterInactive.draftError == expectedError)
        #expect(afterInactive.copiesUnchecked)
        #expect(!afterInactive.durable)
        #expect(!afterInactive.leavingKeepsCopies)
        #expect(afterInactive.leavingLosesText)
    }

    await editor.retryDraft()
    let afterRetry = await editor.state
    #expect(afterRetry.draftError == expectedError)
    #expect(afterRetry.copiesUnchecked)
    #expect(afterRetry.choiceOutcome == .storedUnchecked)
    #expect(!afterRetry.durable)
    #expect(!afterRetry.leavingKeepsCopies)

    await editor.requestClose()
    let asking = await editor.state
    #expect(!asking.closed)
    #expect(asking.prompt == .leave)
    if let asked = asking.question {
        #expect(asked.loss.editorText && !asked.keepsCopies)
        #expect(LeavingRow.fitting(asking) == [.unchecked])
    } else {
        Issue.record("Expected leave question while device check failed")
    }
    guard !asking.closed else { return }

    // Once the device reads again, durability and kept copies reflect what was read.
    await editor.dismiss()
    lab.disk.locked.withLock { $0 = false }
    lab.disk.failRead.withLock { $0 = false }
    await editor.retryDraft()
    let recovered = await editor.state
    #expect(recovered.draftError == .reconciliationRequired)
    #expect(!recovered.copiesUnchecked)
    #expect(recovered.choiceOutcome == .stored(remaining: 1))
    #expect(recovered.durable)
    #expect(recovered.leavingKeepsCopies)
    #expect(!recovered.leavingLosesText)
    await editor.requestClose()
    #expect(await editor.state.closed)
    #expect(try await lab.store.copies(lab.scope, path: path).count == 2)
}

/// A choice whose final read failed (.storedUnchecked) does not promise durability
/// or kept copies until a subsequent read succeeds.
@Test(arguments: [false, true])
func storedUncheckedChoiceDoesNotPromiseDurabilityOrCopies(stored: Bool) async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, stored ? ["a", "b", "c", "d"] : ["a", "b", "c"])
    await editor.type("memory")
    lab.disk.failReadAtCount.withLock { $0 = 1 }
    await editor.answer(stored ? .stored(try await copy("b", in: editor)) : .memory)

    let unchecked = await editor.state
    try #require(unchecked.choiceOutcome == .storedUnchecked)
    #expect(unchecked.copiesUnchecked)
    #expect(!unchecked.durable)
    #expect(!unchecked.leavingKeepsCopies)

    await editor.requestClose()
    let asking = await editor.state
    #expect(!asking.closed)
    #expect(asking.prompt == .leave)
    if let asked = asking.question {
        #expect(asked.loss.editorText && !asked.keepsCopies)
        #expect(LeavingRow.fitting(asking) == [.unchecked])
    } else {
        Issue.record("Expected leave question for .storedUnchecked")
    }
    guard !asking.closed else { return }

    // After a good read, the stored choice is confirmed again.
    await editor.dismiss()
    lab.disk.failReadAtCount.withLock { $0 = nil }
    lab.disk.failRead.withLock { $0 = false }
    await editor.retryDraft()
    let recovered = await editor.state
    #expect(recovered.draftError == nil)
    #expect(!recovered.copiesUnchecked)
    #expect(recovered.choiceOutcome == nil)
    #expect(recovered.durable)
    #expect(try await lab.draft()?.edit.text == (stored ? "b" : "memory"))
}

/// A failed check after a pending send already consumed its copy must not promise
/// durability or kept copies, must ask before leaving, and must recover once readable.
@Test(arguments: [true, false])
func consumedPendingCopyWithFailedCheckAsksBeforeLeaving(locked: Bool) async throws {
    let expectedError: DraftError = locked ? .unavailableNow : .storage

    // Single copy with an unconfirmed send: finishSave consumes the copy, then the
    // check fails while the device cannot be read.
    do {
        let lab = try await Lab()
        let editor = try await lab.open()
        await editor.type("sent")
        await lab.machine.saving(.unknown)
        await editor.save()
        let attempt = try #require(await editor.state.pending.first)
        let published = Version(size: 5, seconds: 2, sha256: attempt.sentHash)
        try await lab.store.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: .published(published)))
        try #require(lab.disk.snapshot().isEmpty)
        await lab.machine.reading(Data("third\n".utf8), tag: 9)

        if locked { lab.disk.locked.withLock { $0 = true } } else { lab.disk.failRead.withLock { $0 = true } }
        await editor.retryDraft()
        let afterRetry = await editor.state
        #expect(afterRetry.draftError == expectedError)
        #expect(afterRetry.copiesUnchecked)
        #expect(!afterRetry.durable)
        #expect(!afterRetry.leavingKeepsCopies)

        await editor.requestClose()
        let asking = await editor.state
        #expect(!asking.closed && asking.prompt == .leave)
        let asked = try #require(asking.question)
        #expect(asked.loss.editorText && !asked.keepsCopies)
        #expect(LeavingRow.fitting(asking) == [.unchecked])

        await editor.dismiss()
        lab.disk.locked.withLock { $0 = false }
        lab.disk.failRead.withLock { $0 = false }
        await editor.retryDraft()
        let recovered = await editor.state
        #expect(recovered.draftError == nil)
        #expect(!recovered.copiesUnchecked)
        #expect(recovered.durable)
        #expect(recovered.prompt == .conflict)
        #expect(try await lab.draft()?.edit.text == "sent")
    }

    // Dispute with a non-pending copy beside a pending one: the pending copy is
    // consumed while the other index key is unavailable, then the device fails to read.
    do {
        let lab = try await Lab()
        let editor = try await disputeWithOnePending(lab)
        let pending = try #require(await editor.state.pending.first)
        let published = Version(size: 6, seconds: 3, sha256: pending.sentHash)
        lab.disk.keys.withLock { $0.index[2] = .unavailableNow }
        try await lab.store.finishSave(pending, evidence: SaveEvidence(attempt: pending, result: .published(published)))
        lab.disk.restoreIndexes()
        try #require(try await lab.store.copies(lab.scope, path: path).map(\.edit.text) == ["second"])

        await editor.type("memory")
        if locked { lab.disk.locked.withLock { $0 = true } } else { lab.disk.failRead.withLock { $0 = true } }
        await editor.requestClose()
        let asking = await editor.state
        #expect(!asking.closed && asking.prompt == .leave)
        #expect(asking.draftError == expectedError)
        #expect(asking.copiesUnchecked)
        #expect(!asking.durable)
        let asked = try #require(asking.question)
        #expect(asked.loss.editorText && !asked.keepsCopies)
        #expect(!asking.leavingKeepsCopies)
        #expect(LeavingRow.fitting(asking) == [.unchecked])

        await editor.dismiss()
        lab.disk.locked.withLock { $0 = false }
        lab.disk.failRead.withLock { $0 = false }
        await editor.retryDraft()
        let recovered = await editor.state
        #expect(recovered.draftError == nil)
        #expect(!recovered.copiesUnchecked)
        #expect(recovered.copies.map(\.edit.text) == ["second"])
        #expect(recovered.leavingKeepsCopies)
        await editor.requestClose()
        let confirmed = await editor.state
        #expect(confirmed.prompt == .leave)
        #expect(confirmed.question?.keepsCopies == true)
        #expect(LeavingRow.fitting(confirmed) == [.keepsCopies])
    }
}

/// An unknown choice outcome must not promise that copies stay on the device.
/// After a subsequent good read, leaving reflects the actual copies found.
@Test(arguments: [false, true])
func unknownChoiceOutcomeDoesNotPromiseCopies(stored: Bool) async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, stored ? ["a", "b", "c", "d"] : ["a", "b", "c"])
    await editor.type("memory")
    lab.disk.failAfterWrite.withLock { $0 = true }
    lab.disk.failReadAtCount.withLock { $0 = 4 }
    await editor.answer(stored ? .stored(try await copy("b", in: editor)) : .memory)

    let afterChoice = await editor.state
    try #require(afterChoice.choiceOutcome == .unknown)
    try #require(afterChoice.copies.isEmpty)
    #expect(afterChoice.copiesUnchecked)
    #expect(!afterChoice.durable)
    #expect(!afterChoice.leavingKeepsCopies)

    await editor.requestClose()
    let asking = await editor.state
    let asked = try #require(asking.question)
    #expect(asking.prompt == .leave)
    #expect(asking.leavingLosesText && asked.loss.editorText)
    #expect(!asking.leavingKeepsCopies && !asked.keepsCopies)
    #expect(LeavingRow.fitting(asking) == [.unchecked])

    // Once the device reads again, leaving reflects the real set of copies.
    await editor.dismiss()
    lab.disk.failAfterWrite.withLock { $0 = false }
    lab.disk.failReadAtCount.withLock { $0 = nil }
    lab.disk.failRead.withLock { $0 = false }
    await editor.retryDraft()
    let recovered = await editor.state
    #expect(recovered.draftError == .reconciliationRequired)
    #expect(!recovered.copiesUnchecked)
    #expect(recovered.choiceOutcome == nil)
    #expect(!recovered.copies.isEmpty)
    #expect(recovered.leavingKeepsCopies)
    await editor.requestClose()
    if stored {
        let afterRecovery = await editor.state
        #expect(afterRecovery.prompt == .leave)
        #expect(afterRecovery.question?.keepsCopies == true)
        #expect(LeavingRow.fitting(afterRecovery) == [.keepsCopies])
    } else {
        // The unconfirmed write of "memory" landed on disk, so nothing is lost.
        #expect(await editor.state.closed)
    }
}

/// In a dispute with copies without a pending send, a failed check or failed
/// choice re-read must not promise that copies stay, and a good read restores it.
@Test(arguments: [true, false])
func uncheckedDisputeWithoutPendingSendDoesNotPromiseCopies(locked: Bool) async throws {
    let expectedError: DraftError = locked ? .unavailableNow : .storage

    // Dispute with a non-pending copy beside a pending publication: requestClose()
    // fails to read the device.
    do {
        let lab = try await Lab()
        let editor = try await disputeWithOnePending(lab)
        await editor.type("memory")
        if locked { lab.disk.locked.withLock { $0 = true } } else { lab.disk.failRead.withLock { $0 = true } }
        await editor.requestClose()
        let asking = await editor.state
        let asked = try #require(asking.question)
        #expect(asking.copies.contains { $0.pending == nil })
        #expect(asking.copiesUnchecked)
        #expect(asking.draftError == expectedError)
        #expect(asking.leavingLosesText && asked.loss.editorText)
        #expect(!asking.leavingKeepsCopies && !asked.keepsCopies)
        #expect(LeavingRow.fitting(asking) == [.unchecked])

        await editor.dismiss()
        lab.disk.locked.withLock { $0 = false }
        lab.disk.failRead.withLock { $0 = false }
        await editor.retryDraft()
        let recovered = await editor.state
        #expect(recovered.draftError == .reconciliationRequired)
        #expect(!recovered.copiesUnchecked)
        #expect(recovered.leavingKeepsCopies)
        await editor.requestClose()
        let afterRecovery = await editor.state
        #expect(afterRecovery.prompt == .leave)
        #expect(afterRecovery.question?.keepsCopies == true)
        #expect(LeavingRow.fitting(afterRecovery) == [.keepsCopies])
    }

    // Dispute where no copy has a pending send: a failed choice cannot re-read
    // the device, so leaving must not promise the stale copies until a good read.
    do {
        let lab = try await Lab()
        let editor = try await disputed(lab, ["a", "b"])
        await editor.type("memory")
        if locked { lab.disk.locked.withLock { $0 = true } } else { lab.disk.failRead.withLock { $0 = true } }
        await editor.answer(.memory)
        await editor.requestClose()
        let asking = await editor.state
        let asked = try #require(asking.question)
        #expect(asking.pending.isEmpty)
        #expect(asking.draftError == expectedError)
        #expect(asking.copiesUnchecked)
        #expect(asking.leavingLosesText && asked.loss.editorText)
        #expect(!asking.leavingKeepsCopies && !asked.keepsCopies)
        #expect(LeavingRow.fitting(asking) == [.unchecked])

        await editor.dismiss()
        lab.disk.locked.withLock { $0 = false }
        lab.disk.failRead.withLock { $0 = false }
        await editor.retryDraft()
        let recovered = await editor.state
        #expect(recovered.draftError == .reconciliationRequired)
        #expect(!recovered.copiesUnchecked)
        #expect(recovered.leavingKeepsCopies)
        await editor.requestClose()
        let afterRecovery = await editor.state
        #expect(afterRecovery.prompt == .leave)
        #expect(afterRecovery.question?.keepsCopies == true)
        #expect(LeavingRow.fitting(afterRecovery) == [.keepsCopies])
        #expect(try await lab.store.copies(lab.scope, path: path).map(\.edit.text).sorted() == ["a", "b"])
    }
}
