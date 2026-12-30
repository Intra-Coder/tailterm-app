@testable import Editor
import Foundation
import Testing
@testable import Drafts

/// The rows of the table of questions in the contract.
enum Row: String, CaseIterable, Sendable {
    case leave, saveAndClose, discardRecovered, reload, overwrite, stored, memory, leftovers, abandon
}

/// The columns: what makes an answer worthless.
enum Column: String, CaseIterable, Sendable { case text, sameText, copies, machine, attempt, repeated, dismissed }

private struct Cell: Sendable, CustomTestStringConvertible {
    let row: Row
    let column: Column
    var testDescription: String { "\(row) \(column)" }
    static let all = Row.allCases.flatMap { row in Column.allCases.map { Cell(row: row, column: $0) } }
        // Only the editor's own prompts are dismissed through it.
        .filter { $0.column != .dismissed || ![.stored, .memory, .leftovers, .abandon].contains($0.row) }
}

private func contentKey(_ lab: Lab, available: Bool) {
    lab.disk.keys.withLock { $0.content[1] = available ? .available(EditorTests.contentKey) : .unavailableNow }
}

/// A copy from an older visit comes within reach.
private func hide(_ text: String, in lab: Lab, number: UInt64) async throws {
    let keys = lab.disk.keys.withLock { $0 }
    lab.disk.rotateIndex(to: number, key: UInt8(9 - number))
    let older = lab.restart().store
    let open = try await older.load(lab.scope, path: path)
    try await older.store(Edit(text: text, crlf: false, finalNewline: true, base: version("original\n"), revision: 1),
                          generation: open.generation)
    lab.disk.keys.withLock {
        $0 = keys
        $0.index[number] = .unavailableNow
    }
}

private func question(for row: Row, in editor: TextEditor) async -> Question? {
    let state = await editor.state
    return switch row {
    case .stored: state.copies.first.flatMap { state.question(choosing: .stored($0.reference)) }
    case .memory, .leftovers: state.question(choosing: .memory)
    case .abandon: state.abandonQuestion
    default: state.question
    }
}

private func ask(_ row: Row, again editor: TextEditor) async throws {
    switch row {
    case .leave, .saveAndClose: await editor.requestClose()
    case .discardRecovered: await editor.requestDiscardRecovered()
    case .reload, .overwrite: await editor.save()
    case .stored, .memory, .leftovers: break
    case .abandon: return // Abandoned already. There is nothing left to ask.
    }
    #expect(await question(for: row, in: editor) != nil)
}

private func answer(_ question: Question, as row: Row, in editor: TextEditor) async -> Answer {
    switch row {
    case .leave: await editor.discardAndClose(question)
    case .saveAndClose: await editor.saveAndClose(question)
    case .discardRecovered: await editor.confirmDiscardRecovered(question)
    case .reload: await editor.reload(question)
    case .overwrite: await editor.resolveConflict(question)
    case .stored, .memory, .leftovers: await editor.choose(question)
    case .abandon: await editor.abandonVerification(question)
    }
}

private func opened(_ row: Row, _ lab: Lab) async throws -> TextEditor {
    let editor: TextEditor
    switch row {
    case .leave, .saveAndClose:
        editor = try await lab.open()
        await editor.type("mine")
        await editor.requestClose()
    case .discardRecovered:
        try await lab.seed("mine")
        editor = try await lab.open()
        await editor.requestDiscardRecovered()
    case .reload, .overwrite:
        editor = try await lab.open()
        await editor.type("mine")
        await lab.machine.reading(Data("third\n".utf8), tag: 7)
        await editor.retryDraft()
    case .stored, .memory, .leftovers:
        editor = try await disputed(lab, ["a", "b", "c"])
        await editor.type("mine")
        guard row == .leftovers else { break }
        lab.disk.deletesLeft.withLock { $0 = 1 }
        await editor.answer(.memory)
        lab.disk.deletesLeft.withLock { $0 = nil }
    case .abandon:
        editor = try await lab.open()
        await editor.type("mine")
        await lab.machine.saving(.unknown)
        await editor.save()
        await lab.machine.saving()
    }
    return editor
}

private func texts(_ lab: Lab) async throws -> [String] {
    lab.disk.restoreIndexes()
    return try await lab.store.copies(lab.scope, path: path).map(\.edit.text).sorted()
}

@Test(arguments: Cell.all) private func answerToAnOldQuestion(_ cell: Cell) async throws {
    let lab = try await Lab()
    let editor = try await opened(cell.row, lab)
    let old = try #require(await question(for: cell.row, in: editor))
    var typed = "mine"
    switch cell.column {
    case .text:
        typed = "newer"
        await editor.type(typed)
    case .sameText:
        await editor.type("newer")
        await editor.type(typed)
    case .copies:
        try await hide("never seen", in: lab, number: 5)
        lab.disk.restoreIndexes()
        await editor.retryDraft()
    case .machine:
        await lab.machine.reading(Data("fourth\n".utf8), tag: 9)
        await editor.retryDraft()
    case .attempt:
        if cell.row == .abandon {
            // The attempt it named is settled.
            let attempt = try #require(await editor.state.pending.first)
            try await lab.store.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: .rejected))
            await editor.retryDraft()
            break
        }
        let elsewhere = lab.restart().store
        let open = try await elsewhere.load(lab.scope, path: alias)
        let edit = Edit(text: "sent elsewhere", crlf: false, finalNewline: true, base: version("original\n"), revision: 1)
        let ref = try await elsewhere.beginSave(edit, destination: path, host: key, sentHash: Data(repeating: 6, count: 32),
                                                generation: open.generation)
        try await elsewhere.markPublishing(ref, generation: open.generation)
        await editor.retryDraft()
    case .repeated:
        // The disk refuses, so whatever the question named is still there.
        lab.disk.fail.withLock { $0 = true }
        await lab.machine.reading(Data("third\n".utf8), tag: 7, error: .dropped)
        _ = await answer(old, as: cell.row, in: editor)
        lab.disk.fail.withLock { $0 = false }
        guard await !editor.state.closed else {
            #expect(await answer(old, as: cell.row, in: editor) == .changed)
            return
        }
        await lab.machine.reading(Data("third\n".utf8), tag: 7)
        // The same thing asked again is another question.
        await editor.inactive()
        try await ask(cell.row, again: editor)
    case .dismissed:
        await editor.dismiss()
        #expect(await answer(old, as: cell.row, in: editor) == .changed)
        try await ask(cell.row, again: editor)
    }
    let before = try await texts(lab), machine = await lab.machine.text, saves = await lab.machine.saves.count
    #expect(await answer(old, as: cell.row, in: editor) == .changed)
    let state = await editor.state
    #expect(!state.closed && (state.memory?.text ?? state.text) == typed)
    #expect(try await texts(lab) == before)
    #expect(await lab.machine.text == machine)
    #expect(await lab.machine.saves.count == saves)
}

@Test(arguments: Row.allCases) func answerToTheOpenQuestion(_ row: Row) async throws {
    let lab = try await Lab()
    let editor = try await opened(row, lab)
    let now = try #require(await question(for: row, in: editor))
    let copies = await editor.state.copies.map(\.edit.text)
    #expect(await answer(now, as: row, in: editor) == .accepted)
    let state = await editor.state, left = try await texts(lab)
    switch row {
    case .leave:
        #expect(now.loss == .init(copies: 0, editorText: true) && state.closed && left.isEmpty)
        #expect(state.remainder == EditorState.Remainder.none)
    case .saveAndClose:
        #expect(await lab.machine.text == "mine")
        #expect(state.closed && left.isEmpty)
    case .discardRecovered: #expect(now.loss.editorText && state.text == "original" && left.isEmpty)
    case .reload: #expect(now.loss.editorText && state.text == "third" && left.isEmpty)
    case .overwrite: #expect(await lab.machine.saves.last?.intent == .resolveConflict)
    case .stored: #expect(now.loss == .init(copies: 2, editorText: true) && left == [copies[0]] && state.text == copies[0])
    case .memory: #expect(now.loss == .init(copies: 3, editorText: false) && left == ["mine"])
    case .leftovers: #expect(now.loss == .init(copies: copies.count - 1, editorText: false) && left == ["mine"])
    case .abandon: #expect(now.loss == .init(copies: 0, editorText: false) && left == ["mine"])
    }
}

// MARK: The two ways a text vanished, and the keystroke in between

@Test func answerToLeaveDoesNotCoverLaterText() async throws {
    for stored in [false, true] {
        let lab = try await Lab()
        let editor = try await lab.open()
        await editor.type("A")
        await editor.requestClose()
        let asked = try #require(await editor.state.question)
        await editor.type("B")
        if stored { await editor.inactive() }
        #expect(await editor.state.prompt == nil)
        #expect(await editor.discardAndClose(asked) == .changed)
        #expect(await editor.state.text == "B")
        #expect(try await lab.draft()?.edit.text == (stored ? "B" : nil))
    }
}

@Test func confirmationDoesNotCoverLaterText() async throws {
    for failing in [false, true] {
        let lab = try await Lab()
        let editor = try await disputed(lab, ["a", "b"])
        let asked = try #require(await editor.state.question(choosing: .stored(try await copy("b", in: editor))))
        #expect(!asked.loss.editorText)
        if failing {
            lab.disk.fail.withLock { $0 = true }
            await editor.choose(asked)
            lab.disk.fail.withLock { $0 = false }
        }
        await editor.type("new")
        #expect(await editor.choose(asked) == .changed)
        #expect(await editor.state.text == "new")
        #expect(try await texts(lab) == ["a", "b"])
        #expect(await editor.state.question(choosing: .stored(try await copy("b", in: editor)))?.loss.editorText == true)
    }
}

extension DelayedDiskTests {
    /// The answer waits for a local step of the check. A key pressed meanwhile counts.
    @Test func keystrokeDuringTheWaitKeepsItsText() async throws {
        for leaving in [false, true] {
            let lab = try await Lab()
            let editor = leaving ? try await lab.open() : try await disputed(lab, ["a", "b"])
            if leaving {
                await editor.type("A")
                await editor.requestClose()
            }
            let gate = Gate()
            await lab.machine.hold(gate)
            let checking = Task { await editor.retryDraft() }
            await gate.wait()
            let choice = TextEditor.Choice.stored(leaving ? DraftCopyRef(record: UUID(), fingerprint: Data()) : try await copy("b", in: editor))
            let state = await editor.state
            let asked = try #require(leaving ? state.question : state.question(choosing: choice))
            let inside = AsyncStream.makeStream(of: Void.self), release = DispatchSemaphore(value: 0)
            lab.disk.onRead.withLock { $0 = {
                inside.continuation.yield()
                if release.wait(timeout: .now() + 5) != .success { Issue.record("The local step did not resume") }
            } }
            _ = await editor.enqueueLocal { editor in _ = try? await editor.visit.drafts.copies(editor.visit.scope, path: path) }
            let answering = Task { leaving ? await editor.discardAndClose(asked) : await editor.choose(asked) }
            for await _ in inside.stream { break }
            while await editor.reading != nil { await Task.yield() }
            await editor.type("pressed")
            release.signal()
            #expect(await answering.value == .changed)
            await gate.resume()
            await checking.value
            #expect(await editor.state.text == "pressed")
            #expect(await !editor.state.closed)
        }
    }
}

// MARK: Rare losses and false statements

@Test func shortestLossByRetyping() async throws {
    let person = try await Person(seed: true)
    for step in [Step.reopen, .typeBack, .keyLost, .matchedRead, .changed, .keyBack, .retry] { try await person.take(step) }
    try await person.finish()
    #expect(await person.faults == [])
}

@Test func disputeCountsUndoneTextAfterAnUnknownSend() async throws {
    let lab = try await Lab()
    try await lab.seed("a")
    lab.disk.rotateIndex(to: 2, key: 7)
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    lab.disk.restoreIndexes()
    await editor.retryDraft()
    await editor.type("original")
    let copies = await editor.state.copies
    let first = try #require(copies.first)
    #expect(copies.count == 2)
    #expect(await editor.state.loss(choosing: .stored(first.reference)).editorText)
    await editor.requestClose()
    #expect(await editor.state.question?.loss.editorText == true)
}

@Test func oldAnswerWithTheSameTextKeepsACopy() async throws {
    // The second text differs on screen and is the same file.
    for (first, typed) in [("original\n", "P"), ("original", "P\n")] {
        let lab = try await Lab()
        await lab.machine.reading(Data(first.utf8))
        let editor = try await lab.open()
        await lab.machine.reading(Data("P\n".utf8), tag: 5)
        let gate = Gate()
        await lab.machine.holdAnswer(gate)
        let checking = Task { await editor.retryDraft() }
        await gate.wait()
        await lab.machine.reading(Data("M\n".utf8), tag: 6)
        await editor.type(typed)
        await gate.resume()
        await checking.value
        #expect(try await lab.draft()?.edit.fileBytes == Data("P\n".utf8))
        await editor.endVisit()
        #expect(await editor.state.closed)
        #expect(try await lab.restart().draft()?.edit.fileBytes == Data("P\n".utf8))
    }
}

@Test func failedReadingKeepsTheEarlierResult() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b", "c"])
    lab.disk.deletesLeft.withLock { $0 = 1 }
    await editor.answer(.stored(try await copy("b", in: editor)))
    lab.disk.failRead.withLock { $0 = true }
    await editor.answer(.memory)
    var state = await editor.state
    #expect(state.choiceOutcome == .stored(remaining: 1) && state.chosen != nil && state.erasedEarlier)
    // A copy nobody saw makes it a new choice, after one was erased.
    lab.disk.failRead.withLock { $0 = false }
    lab.disk.deletesLeft.withLock { $0 = nil }
    try await hide("d", in: lab, number: 6)
    lab.disk.restoreIndexes()
    await editor.answer(.memory)
    state = await editor.state
    #expect(state.choice == .changed && state.erasedEarlier && state.copies.count == 3)
    await editor.answer(.stored(try #require(state.copies.first).reference))
    #expect(await !editor.state.erasedEarlier)
}

@Test func leavingAStoredSendKeepsTheText() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    let gate = Gate()
    await lab.machine.saving(response: gate)
    let saving = Task { await editor.save() }
    await gate.wait()
    await editor.requestClose()
    let state = await editor.state
    #expect(state.durable && state.leavingKeepsCopies && !state.leavingLosesText)
    let question = try #require(state.question)
    #expect(!question.loss.editorText)
    // The send consumed the copy. Whatever happens to the file, the text stays.
    await lab.machine.reading(Data("third\n".utf8), tag: 9)
    #expect(await editor.discardAndClose(question) == .accepted)
    #expect(await editor.state.remainder == .stored)
    #expect(try await lab.draft()?.edit.text == "mine")
    await gate.resume()
    await saving.value
}

@Test func choiceWithoutLossNeedsNoAlert() async throws {
    let lab = try await Lab()
    try await lab.seed("only")
    contentKey(lab, available: false)
    let editor = try await lab.open()
    await editor.type("mine")
    contentKey(lab, available: true)
    await editor.retryDraft()
    let reference = try #require(await editor.state.copies.first).reference
    #expect(await editor.state.question(choosing: .memory)?.loss == .init(copies: 1, editorText: false))
    #expect(await editor.state.question(choosing: .stored(reference))?.loss == .init(copies: 0, editorText: true))
    await editor.type("only")
    let free = try #require(await editor.state.question(choosing: .stored(reference)))
    #expect(free.loss == .init(copies: 0, editorText: false))
    #expect(await editor.choose(free) == .accepted)
    #expect(try await texts(lab) == ["only"])
}

// MARK: The copy a send consumed

@Test(arguments: [false, true]) func leavingDuringASendKeepsRetypedText(failing: Bool) async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(response: gate)
    let saving = Task { await editor.save() }
    await gate.wait()
    await editor.type("other")
    await editor.type("mine")
    await lab.machine.reading(Data("third\n".utf8), tag: 9)
    await editor.requestClose()
    let asked = try #require(await editor.state.question)
    #expect(await editor.state.durable && !asked.loss.editorText)
    if failing {
        // The copy goes and cannot be written again. The person hears about it.
        lab.disk.records.withLock { $0 = [:] }
        lab.disk.fail.withLock { $0 = true }
        #expect(await editor.discardAndClose(asked) == .changed)
        #expect(await editor.state.text == "mine")
        #expect(await editor.state.question?.loss.editorText == true)
    } else {
        #expect(await editor.discardAndClose(asked) == .accepted)
        #expect(try await lab.draft()?.edit.text == "mine")
    }
    await gate.resume()
    await saving.value
}

@Test func unconfirmedSettlementStoresTheTextAgain() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    lab.disk.failAfterDelete.withLock { $0 = true }
    await editor.save()
    #expect(await editor.state.saveError == .unknown)
    #expect(await editor.state.durable)
    #expect(try await lab.draft()?.edit.text == "mine")
    lab.disk.failAfterDelete.withLock { $0 = false }
    await lab.machine.reading(Data("third\n".utf8), tag: 9)
    await editor.endVisit()
    #expect(await editor.state.closed)
    #expect(try await lab.draft()?.edit.text == "mine")
}

@Test func mismatchAfterASendKeepsTheText() async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(response: gate)
    let saving = Task { await editor.save() }
    await gate.wait()
    lab.visit.identityChanged()
    await gate.resume()
    await saving.value
    #expect(await editor.state.durable)
    #expect(try await lab.draft()?.edit.text == "mine")
}

/// The send landed, but its answer came from a session that is no longer this
/// Machine. Text undone during it, or after it, exists nowhere else.
@Test(arguments: [false, true], [false, true])
func mismatchAfterASendKeepsUndoneText(late: Bool, asking: Bool) async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(response: gate)
    let saving = Task { await editor.save() }
    await gate.wait()
    if !late { await editor.type("original") }
    lab.visit.identityChanged()
    await gate.resume()
    await saving.value
    if late { await editor.type("original") }
    if asking { await editor.requestClose() } else { await editor.endVisit() }
    #expect(await editor.state.closed)
    #expect(try await lab.draft()?.edit.text == "original")
}

@Test func leavingNeverPromisesACopyItCannotSee() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(.unknown)
    await editor.save()
    let attempt = try #require(await editor.state.pending.first)
    let sent = Version(size: 5, seconds: 2, sha256: attempt.sentHash)
    try await lab.store.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: .published(sent)))
    lab.disk.locked.withLock { $0 = true }
    await editor.retryDraft()
    await editor.type("more")
    await editor.requestClose()
    let question = try #require(await editor.state.question)
    #expect(!question.keepsCopies && question.loss.editorText)
}

@Test func refusedReloadRemembersTheMachine() async throws {
    let lab = try await Lab()
    let editor = try await conflicted(lab)
    await editor.inactive()
    contentKey(lab, available: false)
    await lab.machine.reading(Data("fourth\n".utf8), tag: 8)
    await editor.reload()
    #expect(await editor.state.reloadError != nil)
    // The Machine no longer has this text, and the editor read that.
    await editor.type("third")
    await editor.requestClose()
    #expect(await editor.state.prompt == .leave)
}

// MARK: The device cannot tell whether the copy is there

@Test(arguments: [false, true]) func leavingDuringASendSaysWhatItCannotSee(locked: Bool) async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(response: gate)
    let saving = Task { await editor.save() }
    await gate.wait()
    // The send already took the copy. Nobody can look, and someone replaces the file.
    await editor.type("other")
    await editor.type("mine")
    await lab.machine.reading(Data("third\n".utf8), tag: 9)
    if locked { lab.disk.locked.withLock { $0 = true } } else { lab.disk.failRead.withLock { $0 = true } }
    await editor.requestClose()
    let asked = try #require(await editor.state.question)
    #expect(asked.loss.editorText && !asked.keepsCopies)
    #expect(await !editor.state.durable)
    #expect(await editor.state.draftError == (locked ? .unavailableNow : .storage))
    // Once the device answers, the text is stored again and the question says so.
    await editor.dismiss()
    lab.disk.locked.withLock { $0 = false }
    lab.disk.failRead.withLock { $0 = false }
    await editor.requestClose()
    #expect(await editor.state.durable)
    #expect(await editor.state.draftError == nil)
    #expect(await editor.state.question?.loss.editorText == false)
    #expect(try await lab.draft()?.edit.text == "mine")
    await gate.resume()
    await saving.value
}

@Test func deviceLockedAfterTheQuestionAsksAgain() async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(response: gate)
    let saving = Task { await editor.save() }
    await gate.wait()
    await editor.requestClose()
    let asked = try #require(await editor.state.question)
    #expect(!asked.loss.editorText)
    lab.disk.locked.withLock { $0 = true }
    #expect(await editor.discardAndClose(asked) == .changed)
    #expect(await editor.state.text == "mine")
    #expect(await editor.state.question?.loss.editorText == true)
    await gate.resume()
    await saving.value
}

@Test func missingContentKeyWarnsBeforeLeavingAndPreservesCopy() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(.unknown)
    await editor.save()
    contentKey(lab, available: false)
    await editor.requestClose()
    let asked = try #require(await editor.state.question)
    #expect(!asked.keepsCopies && asked.loss.editorText)
    #expect(LeavingRow.fitting(await editor.state) == [.unchecked])
    #expect(await editor.discardAndClose(asked) == .accepted)
    contentKey(lab, available: true)
    #expect(try await lab.draft()?.edit.text == "mine")
}

@Test func copyLeftUnseenIsCountedAgain() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(.unknown)
    await editor.save()
    lab.disk.locked.withLock { $0 = true }
    await editor.inactive()
    #expect(await !editor.state.durable)
    #expect(await editor.state.draftError == .unavailableNow)
    lab.disk.locked.withLock { $0 = false }
    await editor.inactive()
    #expect(await editor.state.durable)
    #expect(await editor.state.draftError == nil)
}

/// The later text reached the device without an answer, over the remembered one.
@Test(arguments: [false, true]) func unansweredWriteMayHaveReplacedTheCopy(hidden: Bool) async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(.unknown)
    await editor.save()
    lab.disk.failAfterWrite.withLock { $0 = true }
    await editor.type("later")
    await editor.inactive()
    lab.disk.failAfterWrite.withLock { $0 = false }
    await editor.type("mine")
    if hidden { contentKey(lab, available: false) }
    await editor.requestClose()
    #expect(await editor.state.question?.loss.editorText == hidden)
    #expect(await editor.state.durable == !hidden)
    contentKey(lab, available: true)
    #expect(try await lab.draft()?.edit.text == (hidden ? "later" : "mine"))
}

@Test func unansweredWriteIsRecognizedDuringASend() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(.unknown)
    await editor.save()
    lab.disk.failAfterWrite.withLock { $0 = true }
    await editor.type("later")
    await editor.inactive()
    #expect(await !editor.state.durable)
    lab.disk.failAfterWrite.withLock { $0 = false }
    await editor.inactive()
    #expect(await editor.state.durable)
    #expect(await editor.state.draftError == nil)
}

/// The dispute shows one copy of an older send, and the check of that send takes it.
@Test(arguments: [false, true]) func disputedCopyTakenByACheckIsNotCounted(locked: Bool) async throws {
    let lab = try await Lab()
    let earlier = try await lab.open()
    await earlier.type("mine")
    await lab.machine.saving(.unknown)
    await earlier.save()
    await earlier.endVisit()
    let keys = lab.disk.keys.withLock { $0 }
    lab.disk.keys.withLock { $0.index[1] = .unavailableNow }
    let editor = try await lab.open()
    lab.disk.keys.withLock { $0 = keys }
    await editor.type("another")
    await editor.retryDraft()
    try #require(await editor.state.copies.count == 1)
    let attempt = try #require(await editor.state.copies.first?.pending)
    let sent = Version(size: 5, seconds: 2, sha256: attempt.sentHash)
    try await lab.store.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: .published(sent)))
    await lab.machine.reading(Data("third\n".utf8), tag: 9)
    await editor.type("mine")
    if locked { lab.disk.locked.withLock { $0 = true } }
    await editor.requestClose()
    let state = await editor.state
    #expect(!state.closed && state.prompt == .leave)
    #expect(state.question?.loss.editorText == true && state.question?.keepsCopies == false)
    if !locked { #expect(try await lab.draft()?.edit.text == "mine") }
}

// MARK: A send of the same file through another path

/// The first editor leaves with its send on the way. The second one opens the other path.
private func besideAnUpload(_ lab: Lab, _ gate: Gate) async throws -> (TextEditor, Task<Void, Never>) {
    let first = try await lab.open(alias, target: path)
    await first.type("mine")
    await lab.machine.saving(gate: gate)
    let saving = Task { await first.save() }
    await gate.wait()
    await first.endVisit()
    try #require(await first.state.closed)
    let editor = try await lab.open()
    await editor.retryDraft()
    try #require(await editor.state.pending.count == 1)
    return (editor, saving)
}

@Test func settledSendOfAnotherPathLeavesNoPromise() async throws {
    let lab = try await Lab(), gate = Gate()
    let (editor, saving) = try await besideAnUpload(lab, gate)
    await gate.resume()
    await saving.value
    await editor.inactive()
    let state = await editor.state
    #expect(state.pending.isEmpty && !state.leavingKeepsCopies)
}

@Test(arguments: [false, true]) func undoneTextOutlivesTheSendOfAnotherPath(closing: Bool) async throws {
    let lab = try await Lab(), gate = Gate()
    let (editor, saving) = try await besideAnUpload(lab, gate)
    await editor.type("later")
    await editor.inactive()
    await gate.resume()
    await saving.value
    // The Machine has "mine" now. This text exists nowhere else.
    lab.disk.fail.withLock { $0 = true }
    await editor.type("original")
    await editor.inactive()
    lab.disk.fail.withLock { $0 = false }
    if closing { await editor.requestClose() } else { await editor.retryDraft() }
    let state = await editor.state
    #expect(state.closed || state.text == "original")
    #expect(try await lab.draft()?.edit.text == "original")
}

/// Reopened, the check knows of a send that a missing key now hides. It may
/// still land, so text equal to the last reading is not safe yet.
@Test func undoneTextWaitsForAHiddenSend() async throws {
    let lab = try await Lab()
    let first = try await lab.open()
    await first.type("mine")
    await lab.machine.saving(.unknown)
    await first.save()
    await first.endVisit()
    let editor = try await lab.open()
    try #require(await editor.state.pending.count == 1)
    contentKey(lab, available: false)
    await editor.retryDraft()
    let checked = await editor.state
    #expect(checked.needsDraftRetry && checked.pending.isEmpty)
    await editor.type("later")
    await editor.type("original")
    await editor.requestClose()
    #expect(await editor.state.prompt == .leave)
    #expect(await editor.state.question?.loss.editorText == true)
}
