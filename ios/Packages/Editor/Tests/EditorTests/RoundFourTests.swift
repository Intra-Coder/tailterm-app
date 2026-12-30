@testable import Editor
import Foundation
import Testing
@testable import Drafts

private func contentKey(_ lab: Lab, available: Bool) {
    lab.disk.keys.withLock { $0.content[1] = available ? .available(EditorTests.contentKey) : .unavailableNow }
}

// MARK: Offers and actions share one rule

@Test func undoneSendHasNothingToOverwrite() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("sent")
    let gate = Gate()
    await lab.machine.saving(.conflict, gate: gate)
    async let saving: Void = editor.save()
    await gate.wait()
    await editor.type("original")
    await gate.resume()
    await saving
    let state = await editor.state
    #expect(!state.dirty && state.saveError == .conflict)
    #expect(state.prompt == nil && state.conflictActions == nil)
    // The conflict is real again as soon as there is something to send.
    await editor.type("later")
    await editor.save()
    #expect(await editor.state.conflictActions == .init(reload: nil, overwrite: nil))
}

@Test func reloadIsNotOfferedOverAnUnreadableCopy() async throws {
    for damaged in [false, true] {
        let lab = try await Lab()
        let editor = try await conflicted(lab)
        await editor.inactive()
        if damaged {
            lab.disk.records.withLock { records in
                for id in records.keys { records[id]![records[id]!.count - 1] ^= 1 }
            }
        } else { contentKey(lab, available: false) }
        await editor.retryDraft()
        #expect(await editor.state.conflictActions == .init(reload: .unreadableCopies, overwrite: .unreadableCopies))
        #expect(await !editor.state.canDiscardRecovered)
        let before = lab.disk.snapshot()
        await editor.reload()
        #expect(await editor.state.text == "mine")
        #expect(lab.disk.snapshot() == before)
    }
}

@Test func unreadableCopyOfAnotherPathDoesNotHoldReload() async throws {
    let lab = try await Lab()
    let first = try await lab.open(alias, target: path)
    await first.type("sent")
    await lab.machine.saving(.unknown)
    await first.save()
    await first.endVisit()
    contentKey(lab, available: false)
    let editor = try await lab.open()
    lab.disk.keys.withLock { $0.index[1] = .available(indexKey) }
    await editor.type("mine")
    await lab.machine.reading(Data("third\n".utf8), tag: 7)
    await editor.retryDraft()
    #expect(await editor.state.conflictActions?.overwrite == .unreadableCopies)
    #expect(await editor.state.conflictActions?.reload == nil)
    await editor.reload()
    #expect(await editor.state.text == "third")
}

// MARK: Three ways a text could vanish

@Test func oldConfirmationCannotEraseAnUnseenCopy() async throws {
    for twice in [false, true] {
        let lab = try await Lab()
        let editor = try await disputed(lab, ["a", "b"])
        await editor.type("memory")
        let shown = try #require(await editor.state.question(choosing: .memory))
        lab.disk.rotateIndex(to: 5, key: 4)
        let older = lab.restart().store
        let open = try await older.load(lab.scope, path: path)
        try await older.store(Edit(text: "never seen", crlf: false, finalNewline: true, base: version("original\n"),
                                   revision: 1), generation: open.generation)
        lab.disk.restoreIndexes()
        let before = lab.disk.snapshot()
        // The set is read again behind the open question, or by its first answer.
        if !twice { await editor.retryDraft() }
        for _ in 0..<(twice ? 2 : 1) { #expect(await editor.choose(shown) == .changed) }
        #expect(await editor.state.choice == .changed)
        #expect(await editor.state.choiceOutcome == .nothingStored)
        #expect(await editor.state.copies.count == 3)
        #expect(lab.disk.snapshot() == before)
    }
}

@Test func undoneTextAsksWhenItCannotBeKept() async throws {
    for locked in [false, true] {
        let lab = try await Lab()
        let editor = try await lab.open()
        await editor.type("sent")
        await lab.machine.saving(.unknown)
        await editor.save()
        if locked { lab.disk.locked.withLock { $0 = true } } else { lab.disk.fail.withLock { $0 = true } }
        await editor.type("original")
        await editor.endVisit()
        #expect(await !editor.state.closed)
        await editor.requestClose()
        #expect(await editor.state.prompt == .leave)
        #expect(await editor.state.text == "original")
        await editor.dismiss()
        lab.disk.fail.withLock { $0 = false }
        lab.disk.locked.withLock { $0 = false }
        // Kept on the device, it needs no question.
        if !locked {
            await editor.requestClose()
            #expect(await editor.state.closed)
            #expect(try await lab.draft()?.edit.text == "original")
        }
    }
}

// MARK: Notes

@Test func hiddenChoiceIsStoredUnchecked() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b"])
    let disk = lab.disk
    disk.onWrite.withLock { $0 = { disk.keys.withLock { for number in $0.index.keys { $0.index[number] = .unavailableNow } } } }
    await editor.answer(.stored(try await copy("b", in: editor)))
    disk.onWrite.withLock { $0 = nil }
    let state = await editor.state
    #expect(state.choiceOutcome == .storedUnchecked && state.copies.isEmpty)
    // Typing the erased copy again is new text.
    await editor.type("a")
    await editor.requestClose()
    #expect(await editor.state.prompt == .leave)
}

@Test func slowCheckDoesNotHoldTheChoice() async throws {
    for step in ["choose", "defer", "cancel"] {
        let lab = try await Lab()
        let editor = try await disputed(lab, ["a", "b"])
        let gate = Gate()
        await lab.machine.hold(gate)
        let checking = Task { await editor.retryDraft() }
        await gate.wait()
        let offer = await editor.state
        #expect(offer.canChoose && offer.canDefer && offer.canCancelReading)
        let acting = Task {
            switch step {
            case "choose": await editor.answer(.stored(try await copy("b", in: editor)))
            case "defer": await editor.deferChoice()
            default: await editor.cancelReading()
            }
        }
        var answered = false
        for _ in 0..<300 where !answered {
            let state = await editor.state
            answered = step == "choose" ? state.durable : step == "defer" ? state.choice == .deferred : !state.refreshing
            if !answered { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(answered, "\(step)")
        await gate.resume()
        try await acting.value
        await checking.value
    }
}

@Test func leavingSaysWhatHappensToTheCopy() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    #expect(await !editor.state.leavingKeepsCopies)
    await editor.inactive()
    // Discarding erases this copy.
    #expect(await !editor.state.leavingKeepsCopies)
    contentKey(lab, available: false)
    await editor.retryDraft()
    let unchecked = await editor.state
    #expect(unchecked.copiesUnchecked && !unchecked.leavingKeepsCopies)
    await editor.requestClose()
    await editor.discardAndClose()
    #expect(lab.disk.snapshot().count == 1)
    contentKey(lab, available: true)

    let next = try await lab.open()
    await next.type("sent")
    await lab.machine.saving(.unknown)
    await next.save()
    #expect(await next.state.leavingKeepsCopies)
}

@Test func leavingAfterTheCopiesAreGoneSaysSo() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b"])
    await editor.type("memory")
    lab.disk.records.withLock { $0 = [:] }
    await editor.answer(.memory)
    #expect(await editor.state.copies.isEmpty)
    #expect(await editor.state.choiceOutcome == .nothingStored)
    #expect(await !editor.state.leavingKeepsCopies)
    await editor.requestClose()
    await editor.discardAndClose()
    #expect(await editor.state.remainder == EditorState.Remainder.none)
}

@Test func failedRepetitionKeepsTheStoredChoice() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b", "c"])
    lab.disk.deletesLeft.withLock { $0 = 1 }
    await editor.answer(.stored(try await copy("b", in: editor)))
    #expect(await editor.state.choiceOutcome == .stored(remaining: 1))
    lab.disk.fail.withLock { $0 = true }
    await editor.answer(.memory)
    // One copy is already gone. Never say that nothing was erased.
    #expect(await editor.state.choiceOutcome == .stored(remaining: 1))
    #expect(await editor.state.chosen != nil)
}

@Test func continuedCopyExplainsTheNumber() async throws {
    let lab = try await Lab()
    try await lab.seed("old")
    lab.disk.rotateIndex(to: 2, key: 7)
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    lab.disk.restoreIndexes()
    await editor.type("mine and more")
    await editor.retryDraft()
    let state = await editor.state
    #expect(state.copies.count == 2)
    #expect(state.continued == state.copies.first { $0.edit.text == "mine" }?.reference)
    #expect(state.loss(choosing: .memory).copies == state.copies.filter { $0.reference != state.continued }.count)
}

/// Answers only when told to, whatever happens to the task.
private actor DeafReader: TextReader {
    private var waiting: CheckedContinuation<Void, Never>?
    var started = false
    func read(_ path: Data, into buffer: inout TextBuffer) async throws(ReadFailure) -> Version {
        started = true
        await withCheckedContinuation { waiting = $0 }
        throw .dropped
    }
    func answer() { waiting?.resume(); waiting = nil }
}

@Test func closedEditorLeavesMemoryBeforeTheAnswer() async throws {
    let lab = try await Lab()
    let reader = DeafReader()
    let visit = EditorVisit(scope: lab.scope, drafts: lab.store, reader: reader, saver: lab.machine, clock: lab.clock)
    weak var kept: TextEditor?
    do {
        guard case .opened(let editor) = visit.begin(path: path, destination: path, listedSize: nil, scene: UUID())
        else { throw DraftError.stale }
        kept = editor
        let loading = Task { await editor.load() }
        while await !reader.started { await Task.yield() }
        await editor.requestClose()
        await loading.value
    }
    for _ in 0..<100 where kept != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(kept == nil)
    await reader.answer()
}

@Test func readingAskedBeforeAnEditDoesNotEraseIt() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    let gate = Gate()
    await lab.machine.reading(Data("mine\n".utf8), tag: 5, gate: gate)
    let checking = Task { await editor.retryDraft() }
    await gate.wait()
    await editor.type("mine")
    await editor.inactive()
    await gate.resume()
    await checking.value
    #expect(try await lab.draft()?.edit.text == "mine")
    // The next reading knew about it.
    await editor.retryDraft()
    #expect(try await lab.draft() == nil)
}
