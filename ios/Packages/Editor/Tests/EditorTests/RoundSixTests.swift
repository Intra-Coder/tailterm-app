@testable import Editor
import Foundation
import Testing
@testable import Drafts

private func contentKey(_ lab: Lab, available: Bool) {
    lab.disk.keys.withLock { $0.content[1] = available ? .available(EditorTests.contentKey) : .unavailableNow }
}

// MARK: An answer older than the text on screen

/// Typed and taken back while the Machine was being read. The answer brings
/// another version, and nobody asked whether this text could go.
@Test(arguments: ["healthy", "full", "locked"]) func undoneDuringAReadingIsNotReplaced(device: String) async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await lab.machine.reading(Data("third\n".utf8), tag: 7, gate: gate)
    let checking = Task { await editor.retryDraft() }
    await gate.wait()
    lab.disk.fail.withLock { $0 = device == "full" }
    lab.disk.locked.withLock { $0 = device == "locked" }
    await editor.type("typed")
    await editor.type("original")
    await editor.queued?.value
    await gate.resume()
    await checking.value
    let state = await editor.state
    #expect(state.text == "original")
    #expect(state.prompt == .conflict && state.question?.loss.editorText == true)
    lab.disk.locked.withLock { $0 = false }
    #expect(try await lab.draft()?.edit.text == (device == "healthy" ? "original" : nil))
}

/// The answer brings the same words, but the file changed right after it was read.
@Test(arguments: [false, true], [false, true])
func undoneDuringAnEqualReadingKeepsACopy(closing: Bool, refused: Bool) async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await lab.machine.holdAnswer(gate)
    let checking = Task { await editor.retryDraft() }
    await gate.wait()
    await lab.machine.reading(Data("third\n".utf8), tag: 7)
    // Refused, the copy can only be written once the answer is here.
    lab.disk.fail.withLock { $0 = refused }
    await editor.type("typed")
    await editor.type("original")
    await editor.queued?.value
    lab.disk.fail.withLock { $0 = false }
    await gate.resume()
    await checking.value
    if closing {
        await editor.requestClose()
        #expect(await editor.state.closed)
    } else {
        await editor.retryDraft()
        #expect(await editor.state.text == "original")
        #expect(await editor.state.prompt == .conflict)
    }
    #expect(try await lab.draft()?.edit.text == "original")
}

/// Save and close. The send lands, someone replaces the file and the person
/// comes back to the words that were sent, all before the answer.
@Test(.timeLimit(.minutes(1))) func retypedDuringSaveAndCloseKeepsACopy() async throws {
    for stored in [false, true] {
        let lab = try await Lab(), gate = Gate()
        let editor = try await lab.open()
        await editor.type("mine")
        await editor.requestClose()
        let asked = try #require(await editor.state.question)
        await lab.machine.saving(response: gate)
        let saving = Task {
            let answer = await editor.saveAndClose(asked)
            await gate.returned()
            return answer
        }
        await gate.wait()
        // Without a send this ends here, not in a wait for it.
        try #require(await lab.machine.saves.count == 1)
        await lab.machine.reading(Data("third\n".utf8), tag: 7)
        await editor.type("other")
        if stored { await editor.inactive() }
        await editor.type("mine")
        await gate.resume()
        #expect(await saving.value == .accepted)
        // Nothing is left to send. The visit ends and says that a copy stayed.
        #expect(await editor.state.closed)
        #expect(await editor.state.remainder == .stored)
        #expect(try await lab.draft()?.edit.text == "mine")
        let next = try await lab.open()
        #expect(await next.state.text == "mine")
        #expect(await next.state.recovered)
        await next.save()
        #expect(await next.state.prompt == .conflict)
    }
}

@Test(.timeLimit(.minutes(1))) func retypedDuringSaveAndCloseAsksWhenItCannotBeKept() async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.requestClose()
    let asked = try #require(await editor.state.question)
    await lab.machine.saving(response: gate)
    let saving = Task {
        let answer = await editor.saveAndClose(asked)
        await gate.returned()
        return answer
    }
    await gate.wait()
    // Without a send this ends here, not in a wait for it.
    try #require(await lab.machine.saves.count == 1)
    await lab.machine.reading(Data("third\n".utf8), tag: 7)
    await editor.type("other")
    await editor.type("mine")
    lab.disk.fail.withLock { $0 = true }
    await gate.resume()
    #expect(await saving.value == .accepted)
    let state = await editor.state
    #expect(!state.closed && state.text == "mine" && state.draftError == .storage)
    #expect(state.prompt == .leave && state.question?.loss.editorText == true)
    // The request to close ended there, answered or not. A later Save does not close.
    lab.disk.fail.withLock { $0 = false }
    await editor.type("mine and more")
    await editor.retryDraft()
    await editor.resolveConflict()
    #expect(await !editor.state.closed)
}

/// The words went and came back after the answer, while the device settled.
/// The answer is still older than they are.
@Test func wordsTypedWhileTheSaveSettlesKeepACopy() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.typeThenFinishClosing()
    #expect(await editor.state.closed)
    #expect(await editor.state.remainder == .stored)
    #expect(try await lab.draft()?.edit.text == "original")
}

@Test func wordsTypedAtTheEndGoInAnotherSend() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    #expect(await !editor.typeThenFinishClosing(typingMore: true))
    #expect(await !editor.state.closed)
    #expect(await editor.state.text == "newer")
    #expect(await editor.closeAfterSave)
    // No send is on its way here, and the request goes on.
    let state = await editor.state
    #expect(state.closingAfterSave && state.status != .saving)
}

private extension TextEditor {
    /// The instant between the end of a send and closing.
    @discardableResult
    func typeThenFinishClosing(typingMore: Bool = false) async -> Bool {
        let known = changes
        closeAfterSave = true
        replace(0..<8, with: "typed")
        replace(0..<5, with: "original")
        if typingMore { _ = enqueueLocal { $0.replace(0..<8, with: "newer") } }
        return await finishClosing(known: known)
    }
}

/// The same without closing. The copy waits for a reading asked afterwards.
@Test func retypedDuringASaveKeepsACopy() async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(response: gate)
    let saving = Task { await editor.save() }
    await gate.wait()
    await lab.machine.reading(Data("third\n".utf8), tag: 7)
    await editor.type("other")
    await editor.type("mine")
    await gate.resume()
    await saving.value
    #expect(try await lab.draft()?.edit.text == "mine")
    await editor.retryDraft()
    #expect(await editor.state.text == "mine")
    #expect(await editor.state.prompt == .conflict)
}

// MARK: A question belongs to one editor and one opening

@Test func questionBelongsToTheEditorThatAsked() async throws {
    let lab = try await Lab(), twin = try await Lab()
    let editor = try await lab.open(), other = try await twin.open()
    for one in [editor, other] {
        await one.type("mine")
        await one.requestClose()
    }
    let asked = try #require(await editor.state.question)
    #expect(await other.discardAndClose(asked) == .changed)
    #expect(await other.saveAndClose(asked) == .changed)
    #expect(await other.state.text == "mine")
    #expect(await twin.machine.saves.isEmpty)
    #expect(await editor.discardAndClose(asked) == .accepted)
}

@Test func questionBelongsToTheOpeningThatAsked() async throws {
    let lab = try await Lab()
    let first = try await lab.open()
    await first.type("mine")
    await first.requestClose()
    let asked = try #require(await first.state.question)
    await first.discardAndClose()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.requestClose()
    #expect(await editor.discardAndClose(asked) == .changed)
    #expect(await editor.state.text == "mine")
}

/// The same disk seen by two editors, so even the references are equal.
@Test func choiceBelongsToTheEditorThatAsked() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b"])
    let asked = try #require(await editor.state.question(choosing: .memory))
    await editor.endVisit()
    let next = try await lab.open()
    try #require(await next.state.question(choosing: .memory) != nil)
    let before = await next.state
    #expect(await next.choose(asked) == .changed)
    let after = await next.state
    // An answer meant for another editor says nothing about this one.
    #expect(after.choice == before.choice && after.choiceOutcome == before.choiceOutcome)
    #expect(after.copies.count == 2)
}

// MARK: The send of another path ends

/// The first editor left with its send on the way. The second one has a copy of its own.
@Test(arguments: [false, true]) func saveReturnsWhenTheOtherSendEnds(refused: Bool) async throws {
    let lab = try await Lab(), gate = Gate()
    let first = try await lab.open(alias, target: path)
    await first.type("theirs")
    await lab.machine.saving(refused ? .dropped : nil, gate: gate)
    let saving = Task { await first.save() }
    await gate.wait()
    await first.endVisit()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    try #require(await editor.state.durable)
    try #require(await editor.state.pending.count == 1)
    #expect(await !editor.state.canSave)
    let reads = await lab.machine.reads.count
    await gate.resume()
    await saving.value
    let state = await editor.state
    #expect(state.pending.isEmpty && state.canSave)
    #expect(await lab.machine.reads.count == reads)
    // The file changed after the last reading, unless the send was refused.
    await editor.type("original")
    await editor.inactive()
    #expect(try await lab.draft()?.edit.text == "original")
}

/// Settled by someone the editor does not know. The next write notices.
@Test func nextWriteNoticesTheOtherSend() async throws {
    let lab = try await Lab()
    let first = try await lab.open(alias, target: path)
    await first.type("theirs")
    await lab.machine.saving(.unknown)
    await first.save()
    await first.endVisit()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    let attempt = try #require(await editor.state.pending.first)
    try await lab.store.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: .rejected))
    #expect(await !editor.state.canSave)
    await editor.inactive()
    #expect(await editor.state.canSave)
}

/// Its own send is different. Only a comparison with the Machine releases it.
@Test func ownSendStillWaitsForTheComparison() async throws {
    let lab = try await Lab()
    let first = try await lab.open()
    await first.type("mine")
    await lab.machine.saving(.unknown)
    await first.save()
    await first.endVisit()
    let editor = try await lab.open()
    let attempt = try #require(await editor.state.pending.first)
    try await lab.store.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: .rejected))
    await editor.inactive()
    #expect(await editor.state.pending.count == 1)
    #expect(await !editor.state.canSave)
}

// MARK: What the screen needs to know

/// The index key changes with the editor open. Save fails without stopping
/// anything, and trying again is a check followed by Save.
@Test func saveWorksAgainAfterTheIndexChanges() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    lab.disk.rotateIndex(to: 2, key: 7)
    await editor.save()
    var state = await editor.state
    #expect(state.saveError == .failed && state.durable && state.text == "mine")
    #expect(state.pending.isEmpty)
    await editor.retryDraft()
    state = await editor.state
    #expect(state.saveError == nil && state.canSave)
    await editor.save()
    #expect(await editor.state.status == .saved)
    #expect(await lab.machine.text == "mine")
}

/// The key of the only leftover goes with the alert open. The two numbers tell
/// that it is still on the device, and that there is nothing to erase now.
@Test func hiddenLeftoverLeavesNothingToErase() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b"])
    lab.disk.refuseDelete.withLock { $0 = true }
    await editor.answer(.stored(try await copy("b", in: editor)))
    lab.disk.refuseDelete.withLock { $0 = false }
    try #require(await editor.state.choiceOutcome == .stored(remaining: 1))
    let asked = try #require(await editor.state.question(choosing: .memory))
    #expect(asked.loss.copies == 1)
    lab.disk.keys.withLock { $0.index[1] = .unavailableNow }
    await editor.choose(asked)
    #expect(await editor.state.choiceOutcome == .stored(remaining: 1))
    #expect(await editor.state.loss(choosing: .memory).copies == 0)
    // Looking again with the key back offers it again.
    lab.disk.restoreIndexes()
    await editor.retryDraft()
    #expect(await editor.state.choiceOutcome == .stored(remaining: 1))
    #expect(await editor.state.loss(choosing: .memory).copies == 1)
}

@Test func changedAnswerSaysWhatChanged() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b", "c"])
    let reference = try await copy("b", in: editor)
    func asked() async throws -> Question { try #require(await editor.state.question(choosing: .stored(reference))) }
    var question = try await asked()
    #expect(await question.change(in: editor.state) == nil)
    await editor.type("newer")
    #expect(await editor.choose(question) == .changed)
    #expect(await question.change(in: editor.state) == .text)
    // The same words again are still a change, and still only of the text.
    question = try await asked()
    await editor.type("another")
    await editor.type("newer")
    #expect(await editor.choose(question) == .changed)
    #expect(await question.change(in: editor.state) == .text)
    question = try await asked()
    await lab.machine.reading(Data("third\n".utf8), tag: 7)
    await editor.retryDraft()
    #expect(await editor.choose(question) == .changed)
    #expect(await question.change(in: editor.state) == .other)
    // More than the text changed.
    question = try await asked()
    await editor.type("last")
    await lab.machine.reading(Data("fourth\n".utf8), tag: 8)
    await editor.retryDraft()
    #expect(await editor.choose(question) == .changed)
    #expect(await question.change(in: editor.state) == .other)
    // A copy went, and only the answer finds out.
    question = try await asked()
    lab.disk.keys.withLock { $0.index[3] = .unavailableNow }
    #expect(await editor.choose(question) == .changed)
    #expect(await question.change(in: editor.state) == .copies)
    // Refused by the disk, then tapped again. Nothing changed, so nothing to say.
    lab.disk.restoreIndexes()
    await editor.retryDraft()
    question = try #require(await editor.state.question(choosing: .memory))
    lab.disk.fail.withLock { $0 = true }
    #expect(await editor.choose(question) == .accepted)
    #expect(await editor.choose(question) == .changed)
    #expect(await question.change(in: editor.state) == nil)
    let elsewhere = try await Lab().open()
    #expect(await question.change(in: elsewhere.state) == .other)
}

@Test func uncheckedDeviceIsNotAnEmptyOne() async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    #expect(await !editor.state.copiesUnchecked)
    // A full disk can still be read.
    lab.disk.fail.withLock { $0 = true }
    await editor.inactive()
    #expect(await editor.state.draftError == .storage)
    #expect(await !editor.state.copiesUnchecked)
    lab.disk.fail.withLock { $0 = false }
    await editor.inactive()
    await lab.machine.saving(response: gate)
    let saving = Task { await editor.save() }
    await gate.wait()
    for (locked, unread) in [(true, false), (false, true), (false, false)] {
        lab.disk.locked.withLock { $0 = locked }
        lab.disk.failRead.withLock { $0 = unread }
        await editor.requestClose()
        let state = await editor.state
        #expect(state.copiesUnchecked == (locked || unread))
        #expect(state.question?.loss.editorText == (locked || unread))
        await editor.dismiss()
    }
    await gate.resume()
    await saving.value
    // Without a send, the check itself finds the device locked.
    await editor.type("more")
    await editor.inactive()
    lab.disk.failRead.withLock { $0 = true }
    await editor.retryDraft()
    await editor.requestClose()
    #expect(await editor.state.copiesUnchecked)
}

// MARK: Defects that no test noticed

/// The answer was lost with the device locked, so no reference to the send is
/// left. Undone text is still a later edit until the check can finish.
@Test func undoneTextWaitsForALockedCheck() async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.landing(true)
    await lab.machine.saving(.unknown, response: gate)
    let saving = Task { await editor.save() }
    await gate.wait()
    lab.disk.locked.withLock { $0 = true }
    await gate.resume()
    await saving.value
    try #require(await editor.state.pending.isEmpty)
    await editor.type("original")
    await editor.retryDraft()
    let state = await editor.state
    #expect(state.text == "original" && state.needsDraftRetry)
    #expect(state.prompt == .conflict)
    lab.disk.locked.withLock { $0 = false }
    await editor.inactive()
    #expect(await editor.state.text == "original")
}

/// Another path has an older send that a missing key hid while this one saved.
/// After the save nothing here is of the person's, so the editor follows the Machine.
@Test func savedTextIsNoLongerLocalInput() async throws {
    let lab = try await Lab()
    let first = try await lab.open(alias, target: path)
    await first.type("theirs")
    await lab.machine.saving(.unknown)
    await first.save()
    await first.endVisit()
    lab.disk.rotateIndex(to: 2, key: 7)
    await lab.machine.saving()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.save()
    try #require(await editor.state.status == .saved)
    lab.disk.restoreIndexes()
    await editor.retryDraft()
    try #require(await editor.state.pending.count == 1)
    #expect(try await lab.draft() == nil)
    await lab.machine.reading(Data("third\n".utf8), tag: 7)
    await editor.retryDraft()
    #expect(await editor.state.text == "third")
    #expect(await editor.state.prompt == nil)
}

/// The Machine's answer and the end of the visit come together. The answer is
/// already on its way to the check when the editor closes.
@Test func answerAtTheEndOfTheVisitChangesNothing() async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await lab.machine.hold(gate)
    let checking = Task { await editor.retryDraft() }
    await gate.wait()
    await editor.closeAsTheAnswerArrives(.failure(.dropped))
    await checking.value
    #expect(await editor.state.closed)
    #expect(await editor.state.readError == nil)
    await gate.resume()
}

private extension TextEditor {
    /// One turn of the actor, as when both were waiting for it.
    func closeAsTheAnswerArrives(_ answer: Result<Edit, ReadFailure>) {
        guard let current = reading else { return }
        answered(current.id, answer)
        close()
    }
}

/// Whatever the state, the table of Fechar has one row for it, and only one.
/// The sequences check the same in every question to leave that they reach.
@Test func everyQuestionToLeaveHasOneRow() async throws {
    let lab = try await Lab(), editor = try await lab.open()
    await lab.machine.saving(.unknown)
    await editor.type("mine")
    await editor.save()
    let attempt = try #require(await editor.state.pending.first)
    for status in [EditorState.Status.clean, .changed, .saving, .saved, .reloading] {
        for bits in 0..<64 {
            var state = EditorState()
            state.status = status
            state.prompt = .leave
            state.needsCopy = bits & 1 != 0
            state.leavingKeepsCopies = bits & 2 != 0
            state.copiesUnchecked = bits & 4 != 0
            state.identityMismatch = bits & 8 != 0
            state.durable = bits & 16 != 0
            if bits & 32 != 0 { state.pending = [attempt] }
            #expect(LeavingRow.fitting(state).count == 1)
        }
    }
}
