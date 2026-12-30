@testable import Editor
import Foundation
import Testing
@testable import Drafts

private func hideKey(_ lab: Lab, _ hidden: Bool) {
    lab.disk.keys.withLock { $0.content[1] = hidden ? .unavailableNow : .available(contentKey) }
}

/// A stored draft, an opening that could not read it and a Machine that changed.
private func unseen(_ lab: Lab) async throws -> TextEditor {
    try await lab.seed("private")
    hideKey(lab, true)
    let editor = try await lab.open()
    try #require(await editor.state.text == "original")
    await editor.type("mine")
    await lab.machine.reading(Data("third\n".utf8), tag: 4)
    await editor.retryDraft()
    try #require(await editor.state.prompt == .conflict)
    try #require(await editor.state.copies.isEmpty)
    hideKey(lab, false)
    // The key is back, but the copy itself was not offered yet.
    try await editor.inspect()
    return editor
}

private func offered(_ editor: TextEditor) async {
    #expect(await editor.state.text == "mine")
    #expect(await editor.state.copies.map(\.edit.text) == ["private"])
    #expect(await editor.state.canChoose)
    #expect(await editor.state.reloadError == .reconciliationRequired)
}

@Test func reloadOffersUnseenCopy() async throws {
    for refuse in [false, true] {
        let lab = try await Lab()
        let editor = try await unseen(lab)
        let before = lab.disk.snapshot()
        lab.disk.refuseDelete.withLock { $0 = refuse }
        await editor.reload()
        await offered(editor)
        #expect(lab.disk.snapshot() == before)
        // Leaving discards the text on screen, never the copy in dispute.
        lab.disk.refuseDelete.withLock { $0 = false }
        await editor.requestClose()
        await editor.discardAndClose()
        #expect(await editor.state.closed)
        #expect(lab.disk.snapshot() == before)
        let next = try await lab.open()
        #expect(await next.state.text == "private")
    }
}

@Test func typingKeepsUnseenCopy() async throws {
    let lab = try await Lab()
    let editor = try await unseen(lab)
    lab.disk.refuseDelete.withLock { $0 = true }
    await editor.reload()
    lab.disk.refuseDelete.withLock { $0 = false }
    await editor.type("mine again")
    await lab.clock.advance(1000)
    await editor.inactive()
    #expect(try await lab.draft()?.edit.text == "private")
    #expect(await !editor.state.durable)
}

@Test func leavingKeepsUnseenCopy() async throws {
    let lab = try await Lab()
    let editor = try await unseen(lab)
    await editor.dismiss()
    await editor.requestClose()
    await editor.discardAndClose()
    #expect(await editor.state.closed)
    #expect(try await lab.draft()?.edit.text == "private")
}

@Test func choiceAfterReloadDecidesUnseenCopy() async throws {
    for stored in [false, true] {
        let lab = try await Lab()
        let editor = try await unseen(lab)
        await editor.reload()
        let copy = try #require(await editor.state.copies.first)
        #expect(!Written(origin: DraftOrigin(record: UUID()), edit: copy.edit).matches(copy))
        await editor.answer(stored ? .stored(copy.reference) : .memory)
        #expect(await editor.state.reloadError == nil)
        #expect(await editor.state.copies.isEmpty)
        #expect(await editor.state.text == (stored ? "private" : "mine"))
        #expect(try await lab.draft()?.edit.text == (stored ? "private" : "mine"))
        // Now the person has seen it. Reload may remove it.
        try #require(await editor.state.prompt == .conflict)
        await editor.reload()
        #expect(await editor.state.text == "third")
        #expect(try await lab.draft() == nil)
    }
}

@Test func choiceClearsReloadError() async throws {
    let lab = try await Lab()
    try await lab.seed()
    lab.disk.keys.withLock {
        $0.index[1] = .unavailableNow
        $0.index[2] = .available(Data(repeating: 7, count: 32))
        $0.activeIndex = 2
    }
    let editor = try await lab.open()
    await editor.type("new")
    await editor.inactive()
    await lab.machine.reading(Data("third\n".utf8), tag: 4)
    await editor.retryDraft()
    lab.disk.fail.withLock { $0 = true }
    await editor.type("newer")
    await editor.inactive()
    lab.disk.fail.withLock { $0 = false }
    try #require(await editor.state.prompt == .conflict)
    lab.disk.keys.withLock { $0.index[1] = .available(indexKey) }
    await editor.reload()
    #expect(await editor.state.reloadError == .reconciliationRequired)
    #expect(await Set(editor.state.copies.map(\.edit.text)) == ["new", secret])
    await editor.answer(.memory)
    #expect(await editor.state.copies.isEmpty)
    #expect(await editor.state.reloadError == nil)
    #expect(try await lab.draft()?.edit.text == "newer")
}

@Test func discardClearsReloadError() async throws {
    let lab = try await Lab()
    try await lab.seed("recovered")
    await lab.machine.reading(Data("third\n".utf8), tag: 4)
    let editor = try await lab.open()
    await editor.save()
    try #require(await editor.state.prompt == .conflict)
    lab.disk.refuseDelete.withLock { $0 = true }
    await editor.reload()
    try #require(await editor.state.reloadError == .storage)
    lab.disk.refuseDelete.withLock { $0 = false }
    await editor.requestDiscardRecovered()
    await editor.confirmDiscardRecovered()
    #expect(await editor.state.status == .clean)
    #expect(await editor.state.text == "third")
    #expect(await editor.state.reloadError == nil)
}

// The first write reached the disk and only its confirmation failed.
@Test func leavingRemovesUnconfirmedWrite() async throws {
    for first in [true, false] {
        let lab = try await Lab()
        let editor = try await lab.open()
        if !first {
            await editor.type("confirmed")
            await editor.inactive()
        }
        lab.disk.failAfterWrite.withLock { $0 = true }
        await editor.type("mine")
        await editor.inactive()
        lab.disk.failAfterWrite.withLock { $0 = false }
        try #require(await editor.state.draftError == .storage)
        try #require(try await lab.draft()?.edit.text == "mine")
        await editor.requestClose()
        await editor.discardAndClose()
        #expect(await editor.state.closed)
        #expect(await editor.state.draftError == nil)
        #expect(try await lab.draft() == nil)
    }
}

@Test func leavingWithNothingStoredHasNoError() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    lab.disk.fail.withLock { $0 = true }
    await editor.type("mine")
    await editor.inactive()
    await editor.requestClose()
    await editor.discardAndClose()
    #expect(await editor.state.closed)
    #expect(await editor.state.draftError == nil)
    #expect(lab.disk.snapshot().isEmpty)
}

/// Fails one inventory at the chosen instant, unlike Memory, which always reads.
private final class FlakyDisk: DraftDisk, Sendable {
    let memory: Memory
    let failOnce = Flag()
    init(_ memory: Memory) { self.memory = memory }
    func snapshot() throws -> [UUID: Data] {
        if failOnce.take() { throw DraftError.storage }
        return memory.snapshot()
    }
    func write(_ data: Data, id: UUID, new: Bool) throws { try memory.write(data, id: id, new: new) }
    func remove(_ id: UUID) throws { try memory.remove(id) }
}

@Test func undoSurvivesUnreadInventory() async throws {
    for hidden in [false, true] {
        let lab = try await Lab()
        let disk = FlakyDisk(lab.disk), memory = lab.disk
        let store = DraftStore(disk: disk, installation: UUID(), keys: { memory.keys.withLock { $0 } })
        let machine = MachineDouble(store)
        let visit = EditorVisit(scope: lab.scope, drafts: store, reader: machine, saver: machine, clock: lab.clock)
        guard case .opened(let editor) = await visit.open(path: path, destination: path, listedSize: nil, scene: UUID())
        else { throw DraftError.stale }
        let response = Gate()
        await machine.saving(.unknown, response: response)
        await editor.type("sent")
        async let saving: Void = editor.save()
        await response.wait()
        await editor.type("original")
        if hidden { hideKey(lab, true) } else { disk.failOnce.set() }
        await response.resume()
        await saving
        if hidden {
            hideKey(lab, false)
            await editor.inactive()
        }
        #expect(await editor.state.text == "original")
        #expect(await editor.state.durable)
        let copies = try await store.copies(lab.scope, path: path)
        #expect(copies.map(\.edit.text) == ["original"])
        #expect(copies.first?.pending?.publishing == true)
    }
}

// Salvar could not conclude locally, so the attempt stays without an unknown result.
@Test func undoSurvivesFailedConclusion() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    let gate = Gate(), refused = Flag()
    await lab.machine.saving(.dropped, gate: gate)
    await editor.type("sent")
    async let saving: Void = editor.save()
    await gate.wait()
    await editor.type("original")
    refused.set()
    let disk = lab.disk
    disk.onWrite.withLock { $0 = { let fail = refused.take(); disk.fail.withLock { $0 = fail } } }
    await gate.resume()
    await saving
    disk.onWrite.withLock { $0 = nil }
    #expect(await editor.state.saveError == .failed)
    #expect(await editor.state.pending.count == 1)
    #expect(await editor.state.durable)
    #expect(try await lab.draft()?.edit.text == "original")
}

// Leaving a dispute removes nothing, not even this edition's own copy.
@Test func leavingDisputeKeepsEveryRecord() async throws {
    let lab = try await Lab()
    try await lab.seed()
    func hideSeed(_ hidden: Bool) {
        lab.disk.keys.withLock {
            $0.index[1] = hidden ? .unavailableNow : .available(indexKey)
            $0.index[2] = .available(Data(repeating: 7, count: 32))
            $0.activeIndex = 2
        }
    }
    hideSeed(true)
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    hideSeed(false)
    await editor.retryDraft()
    try #require(await editor.state.copies.count == 2)
    let before = lab.disk.snapshot()
    hideSeed(true)
    await editor.requestClose()
    await editor.discardAndClose()
    #expect(await editor.state.closed)
    #expect(lab.disk.snapshot() == before)
}

// The hidden draft equals what the Machine had at opening, not what it has now.
@Test func oldReadingDoesNotEraseDraft() async throws {
    for step in ["changed", "dropped", "background", "same"] {
        let lab = try await Lab()
        try await lab.seed("private")
        hideKey(lab, true)
        await lab.machine.reading(Data("private\n".utf8), tag: 3)
        let editor = try await lab.open()
        hideKey(lab, false)
        let gate = Gate()
        if step != "same" { await lab.machine.reading(Data("third\n".utf8), tag: 4, error: step == "dropped" ? .dropped : nil, gate: gate) }
        async let retry: Void = editor.retryDraft()
        if step != "same" {
            await gate.wait()
            if step == "background" { await editor.inactive() }
            #expect(try await lab.draft()?.edit.text == "private")
            await gate.resume()
        }
        await retry
        if step == "same" {
            // A current reading proves the draft redundant.
            #expect(try await lab.draft() == nil)
            continue
        }
        #expect(await editor.state.text == "private")
        #expect(await editor.state.durable)
        #expect(try await lab.draft()?.edit.text == "private")
        if step == "dropped" {
            await editor.endVisit()
            #expect(await editor.state.closed)
        } else {
            #expect(await editor.state.recovered)
            #expect(await editor.state.prompt == .conflict)
            await editor.reload()
            #expect(await editor.state.text == "third")
            #expect(try await lab.draft() == nil)
        }
    }
}

// The opening could not remove the equal draft. That reading is old by now.
@Test func oldReadingAfterRefusedCleanup() async throws {
    let lab = try await Lab()
    try await lab.seed("private")
    await lab.machine.reading(Data("private\n".utf8), tag: 3)
    lab.disk.refuseDelete.withLock { $0 = true }
    let editor = try await lab.open()
    lab.disk.refuseDelete.withLock { $0 = false }
    await editor.inactive()
    try #require(try await lab.draft()?.edit.text == "private")
    await lab.machine.reading(Data("third\n".utf8), tag: 4)
    await editor.retryDraft()
    #expect(await editor.state.text == "private")
    #expect(await editor.state.recovered)
    #expect(await editor.state.prompt == .conflict)
    #expect(try await lab.draft()?.edit.text == "private")
}

// The deletion reached the disk and only its confirmation failed.
@Test func unconfirmedDeletionIsNotDurable() async throws {
    for landed in [true, false] {
        let lab = try await Lab()
        let editor = try await lab.open()
        await editor.type("mine")
        await editor.inactive()
        await lab.machine.reading(Data("third\n".utf8), tag: 4)
        await editor.retryDraft()
        try #require(await editor.state.prompt == .conflict)
        #expect(await !editor.state.recovered) // Its own edit, not a recovered one.
        lab.disk.failAfterDelete.withLock { $0 = landed }
        lab.disk.refuseDelete.withLock { $0 = !landed }
        await editor.reload()
        lab.disk.failAfterDelete.withLock { $0 = false }
        lab.disk.refuseDelete.withLock { $0 = false }
        #expect(await editor.state.text == "mine")
        #expect(await editor.state.reloadError == .storage)
        #expect(await editor.state.durable == !landed)
        #expect(lab.disk.snapshot().count == (landed ? 0 : 1))
        // Leaving without a decision stores the text again.
        await editor.endVisit()
        #expect(await editor.state.closed)
        #expect(try await lab.draft()?.edit.text == "mine")
    }
}

// The draft was recognized, hidden again, and the Machine moved on meanwhile.
@Test func returningKeyNeverErasesDraft() async throws {
    for step in ["dropped", "refused"] {
        let lab = try await Lab()
        try await lab.seed("private")
        hideKey(lab, true)
        await lab.machine.reading(Data("private\n".utf8), tag: 3)
        let editor = try await lab.open()
        hideKey(lab, false)
        if step == "dropped" { await lab.machine.dropping(true) }
        lab.disk.refuseDelete.withLock { $0 = step == "refused" }
        await editor.retryDraft()
        lab.disk.refuseDelete.withLock { $0 = false }
        hideKey(lab, true)
        await lab.machine.reading(Data("third\n".utf8), tag: 4)
        await editor.retryDraft()
        // The screen does not follow the Machine away from the hidden draft.
        #expect(await editor.state.text == "private")
        #expect(await editor.state.recovered)
        hideKey(lab, false)
        await editor.retryDraft()
        #expect(await editor.state.text == "private")
        #expect(await editor.state.durable)
        #expect(await editor.state.prompt == .conflict)
        #expect(try await lab.draft()?.edit.text == "private")
    }
}

// The Machine went back to the recovered text, so the draft left with a fresh reading.
@Test func nothingRecoveredAfterMachineReturns() async throws {
    let lab = try await Lab()
    try await lab.seed("private")
    let editor = try await lab.open()
    try #require(await editor.state.recovered)
    await lab.machine.reading(Data("private\n".utf8), tag: 3)
    await editor.retryDraft()
    #expect(try await lab.draft() == nil)
    #expect(await !editor.state.recovered)
    await editor.type("next")
    #expect(await !editor.state.recovered)
}

@Test func lockedDeviceIsNotADiskFailure() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    lab.disk.locked.withLock { $0 = true }
    await editor.retryDraft()
    #expect(await editor.state.draftError == .unavailableNow)
}
