import Editor
import Foundation
import Testing
@testable import Drafts

private func twoCopies(_ lab: Lab, same: Bool = false, firstPending: Bool = false,
                       secondPending: Bool = false) async throws -> TextEditor {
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
    try await put("first", pending: firstPending)
    lab.disk.keys.withLock {
        $0.index[1] = .unavailableNow
        $0.index[2] = .available(Data(repeating: 7, count: 32))
        $0.activeIndex = 2
    }
    try await put(same ? "first" : "second", pending: secondPending)
    lab.disk.keys.withLock { $0.index[1] = .available(indexKey) }
    return try await lab.open()
}

@Test func chooseWithPublication() async throws {
    let lab = try await Lab()
    let editor = try await twoCopies(lab, firstPending: true)
    let choices = await editor.state.copies
    let selected = try #require(choices.first { $0.edit.text == "second" })
    let original = try #require(choices.compactMap(\.pending).first)
    await editor.answer(.stored(selected.reference))
    let state = await editor.state
    #expect(state.text == "second" && state.durable)
    #expect(state.pending.map(\.id) == [original.id])
    #expect(state.copies.isEmpty && !state.canSave)
    #expect(lab.disk.snapshot().count == 1)
    await editor.type("continued")
    await editor.inactive()
    #expect(try await lab.draft()?.edit.text == "continued")
    #expect(try await lab.draft()?.pending?.id == original.id)
}

@Test func deferAndRevalidate() async throws {
    let lab = try await Lab()
    let editor = try await twoCopies(lab)
    await editor.type("still editing")
    let memory = await editor.state.memory
    await editor.deferChoice()
    await editor.type("ignored")
    #expect(await editor.state.text == "original")
    #expect(await editor.state.memory == memory)
    #expect(await !editor.state.canSave)
    await editor.resumeChoice()
    #expect(await editor.state.text == "still editing")
    let shown = await editor.state.copies
    let selected = try #require(shown.first)
    let id = selected.reference.record
    let original = try #require(lab.disk.snapshot()[id])
    lab.disk.records.withLock { $0[id] = nil }
    await editor.answer(.stored(selected.reference))
    #expect(await editor.state.choice == .changed)
    #expect(await editor.state.text == "still editing")
    #expect(await editor.state.copies.count == 1)
    #expect(lab.disk.snapshot().count == 1)
    lab.disk.records.withLock { $0[id] = original }
}

@Test func identicalCopies() async throws {
    let lab = try await Lab()
    let editor = try await twoCopies(lab, same: true)
    #expect(await editor.state.copies.isEmpty)
    #expect(await editor.state.text == "first")
    #expect(await editor.state.recovered)
    #expect(await editor.state.canSave)
    #expect(lab.disk.snapshot().count == 1)
}

@Test func continueActualCopy() async throws {
    let lab = try await Lab()
    try await lab.seed("old")
    lab.disk.keys.withLock {
        $0.index[1] = .unavailableNow
        $0.index[2] = .available(Data(repeating: 7, count: 32))
        $0.activeIndex = 2
    }
    await lab.machine.reading(Data("machine\r\n".utf8), tag: 4)
    let editor = try await lab.open()
    await editor.type("new")
    await editor.inactive()
    lab.disk.keys.withLock { $0.index[1] = .available(indexKey) }
    await editor.type("new updated")
    await editor.retryDraft()
    #expect(await editor.state.copies.count == 2)
    await editor.answer(.memory)
    #expect(await editor.state.text == "new updated")
    #expect(await editor.state.durable)
    #expect(await editor.state.canSave)
    #expect(lab.disk.snapshot().count == 1)
    #expect(try await lab.draft()?.edit.base == version("machine\r\n", 4))
    #expect(try await lab.draft()?.edit.crlf == true)
}

@Test func restoreStoredChoice() async throws {
    let lab = try await Lab()
    try await lab.seed("old")
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    await lab.machine.reading(Data("new machine\n".utf8), tag: 4)
    let editor = try await lab.open()
    await editor.type("memory")
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    await editor.retryDraft()
    let selected = try #require(await editor.state.copies.first)
    await editor.answer(.stored(selected.reference))
    #expect(await editor.state.text == "old")
    #expect(await editor.state.durable)
    #expect(await editor.state.prompt == .conflict)
    await editor.save()
    #expect(await lab.machine.saves.isEmpty)
}

@Test func twoPublicationsBlockChoice() async throws {
    let lab = try await Lab()
    let editor = try await twoCopies(lab, same: true, firstPending: true, secondPending: true)
    let before = lab.disk.snapshot()
    let selected = try #require(await editor.state.copies.first)
    await editor.answer(.stored(selected.reference))
    #expect(await editor.state.text == "original")
    #expect(await editor.state.choice == .verifyPublication)
    #expect(await !editor.state.canChoose)
    #expect(await editor.state.pending.count == 2)
    #expect(lab.disk.snapshot() == before)
}

@Test func failedChoicePreservesMemory() async throws {
    let lab = try await Lab()
    let editor = try await twoCopies(lab)
    await editor.type("remaining")
    let selected = try #require(await editor.state.copies.first)
    let before = lab.disk.snapshot()
    lab.disk.fail.withLock { $0 = true }
    await editor.answer(.stored(selected.reference))
    #expect(await editor.state.choice == .failed)
    #expect(await editor.state.draftError == .storage)
    #expect(await editor.state.memory?.text == "remaining")
    #expect(lab.disk.snapshot() == before)
    lab.disk.fail.withLock { $0 = false }
    await editor.answer(.stored(selected.reference))
    #expect(await editor.state.durable)
    #expect(await editor.state.text == selected.edit.text)
}

private func choiceWithInput(_ lab: Lab, two: Bool) async throws -> TextEditor {
    if two {
        let editor = try await twoCopies(lab)
        await editor.type("memory")
        return editor
    }
    try await lab.seed("first")
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    let editor = try await lab.open()
    await editor.type("memory")
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    await editor.retryDraft()
    return editor
}

private func typeDuringChoice(_ lab: Lab, _ editor: TextEditor, stored: Bool) async throws {
    let selected = try #require(await editor.state.copies.first { $0.edit.text == "first" })
    let reading = AsyncStream.makeStream(of: Void.self)
    let release = DispatchSemaphore(value: 0)
    lab.disk.onRead.withLock { hook in
        hook = {
            reading.continuation.yield()
            if release.wait(timeout: .now() + 5) != .success { Issue.record("Choice did not resume") }
        }
    }
    let choice: TextEditor.Choice = stored ? .stored(selected.reference) : .memory
    async let confirm: Void = editor.answer(choice)
    for await _ in reading.stream { break }
    #expect(await editor.state.confirmingStoredCopy == stored)
    await editor.replace(6..<6, with: "!")
    #expect(await editor.state.text == (stored ? "memory" : "memory!"))
    release.signal()
    await confirm
    #expect(await !editor.state.confirmingStoredCopy)
}

extension DelayedDiskTests {
    @Test func storedChoiceRejectsConcurrentInput() async throws {
        for two in [false, true] {
            let lab = try await Lab()
            let editor = try await choiceWithInput(lab, two: two)
            try await typeDuringChoice(lab, editor, stored: true)
            await lab.clock.advance(1000)
            #expect(await editor.state.text == "first")
            #expect(await editor.state.durable)
            #expect(try await lab.draft()?.edit.text == "first")
            await editor.replace(5..<5, with: "?")
            await editor.inactive()
            #expect(try await lab.draft()?.edit.text == "first?")
        }
    }

    @Test func storedChoiceFailureUnlocksInput() async throws {
        let lab = try await Lab()
        let editor = try await choiceWithInput(lab, two: true)
        let snapshot = lab.disk.snapshot()
        lab.disk.fail.withLock { $0 = true }
        try await typeDuringChoice(lab, editor, stored: true)
        #expect(await editor.state.choice == .failed)
        #expect(await editor.state.memory?.text == "memory")
        #expect(await editor.state.copies.count == 2)
        #expect(lab.disk.snapshot() == snapshot)
        lab.disk.fail.withLock { $0 = false }
        await editor.replace(6..<6, with: "?")
        #expect(await editor.state.text == "memory?")
    }

    @Test func memoryChoiceKeepsConcurrentInput() async throws {
        let lab = try await Lab()
        let editor = try await choiceWithInput(lab, two: false)
        try await typeDuringChoice(lab, editor, stored: false)
        #expect(await editor.state.text == "memory!")
        #expect(await editor.state.durable)
        #expect(try await lab.draft()?.edit.text == "memory!")
    }

    @Test func storedChoiceStaysReadOnlyThroughInventory() async throws {
        for two in [false, true] {
            let lab = try await Lab()
            let editor = try await choiceWithInput(lab, two: two)
            let selected = try #require(await editor.state.copies.first { $0.edit.text == "first" })
            let held = AsyncStream.makeStream(of: Void.self)
            let release = DispatchSemaphore(value: 0)
            let inventory: @Sendable () -> Void = {
                held.continuation.yield()
                if release.wait(timeout: .now() + 5) != .success { Issue.record("Inventory did not resume") }
            }
            // Reconcile scans before its own load. Both choices inspect the
            // resulting inventory after the confirmed text has reached the screen.
            let load: @Sendable () -> Void = { lab.disk.onRead.withLock { $0 = inventory } }
            lab.disk.onRead.withLock { hook in
                hook = { lab.disk.onRead.withLock { $0 = load } }
            }
            let choosing = Task {
                await editor.answer(.stored(selected.reference))
                held.continuation.finish()
            }
            for await _ in held.stream { break }
            #expect(await editor.state.text == "first")
            #expect(await editor.state.confirmingStoredCopy)
            await editor.replace(5..<5, with: "!")
            release.signal()
            await choosing.value
            #expect(await !editor.state.confirmingStoredCopy)
            #expect(await editor.state.text == "first")
            #expect(try await lab.draft()?.edit.text == "first")
        }
    }
}

@Test func independentOverSinglePublication() async throws {
    let lab = try await Lab()
    let first = try await lab.open()
    await first.type("sent")
    await lab.machine.saving(.unknown)
    await first.save()
    await first.endVisit()
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    await lab.machine.reading(Data("different\r\n".utf8), tag: 4)
    let editor = try await lab.open()
    await editor.type("memory")
    await lab.clock.advance(1000)
    #expect(await editor.state.draftError == .unavailableNow)
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    await editor.retryDraft()
    try #require(await editor.state.copies.count == 1)
    await editor.answer(.memory)
    try #require(await editor.state.durable)
    let ref = try #require(await editor.state.pending.first)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(version("sent\n", 2))))
    #expect(try await lab.draft()?.edit.base == version("different\r\n", 4))
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    await editor.retryDraft()
    #expect(await editor.state.prompt == .conflict)
    await editor.save()
    #expect(await lab.machine.saves.count == 1)
    #expect(try await lab.draft()?.edit.base == version("different\r\n", 4))
}

@Test func choosingUnrelatedCopyKeepsConflict() async throws {
    for settleFirst in [false, true] {
        let lab = try await Lab()
        let editor = try await twoCopies(lab, firstPending: true)
        func finish() async throws {
            let ref = try #require(try await lab.visit.inventory().pending.first)
            try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(version("first\n", 3))))
        }
        if settleFirst {
            try await finish()
            await lab.machine.reading(Data(), error: .dropped)
            await editor.retryDraft()
        }
        let second = try #require(await editor.state.copies.first { $0.edit.text == "second" })
        await editor.answer(.stored(second.reference))
        if !settleFirst { try await finish() }
        await lab.machine.reading(Data("first\n".utf8), tag: 3)
        await editor.retryDraft()
        await editor.save()
        #expect(await editor.state.prompt == .conflict)
        #expect(await lab.machine.saves.isEmpty)
        #expect(try await lab.draft()?.edit.base == second.edit.base)
    }
}

@Test func disputedMemoryKeepsFormat() async throws {
    let lab = try await Lab()
    let editor = try await twoCopies(lab)
    await editor.type("matching")
    let before = try #require(await editor.state.memory)
    await lab.machine.reading(Data("matching\r\n".utf8), tag: 5)
    await editor.retryDraft()
    #expect(await editor.state.memory == before)
    #expect(await editor.state.copies.count == 2)
}

@Test func retryMemoryAfterFailedUnlink() async throws {
    let lab = try await Lab()
    let editor = try await twoCopies(lab, firstPending: true)
    await editor.type("independent")
    lab.disk.refuseDelete.withLock { $0 = true }
    for _ in 0..<3 {
        await editor.answer(.memory)
        #expect(await editor.state.choice == .failed)
        #expect(await editor.state.text == "independent")
        #expect(await editor.state.copies.count == 3)
        #expect(await editor.state.pending.count == 1)
    }
    lab.disk.refuseDelete.withLock { $0 = false }
    await editor.answer(.memory)
    #expect(await editor.state.durable)
    #expect(try await lab.draft()?.edit.text == "independent")
    #expect(lab.disk.snapshot().count == 1)
}

@Test func continueAfterBaseChanges() async throws {
    let lab = try await Lab()
    try await lab.seed("old")
    lab.disk.keys.withLock {
        $0.index[1] = .unavailableNow
        $0.index[2] = .available(Data(repeating: 7, count: 32))
        $0.activeIndex = 2
    }
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    await editor.type("later")
    await editor.inactive()
    await editor.type("latest")
    lab.disk.keys.withLock { $0.index[1] = .available(indexKey) }
    let ref = try #require(await editor.state.pending.first)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(version("sent\n", 2))))
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    await editor.retryDraft()
    try #require(await editor.state.copies.count == 2)
    await editor.answer(.memory)
    #expect(try await lab.draft()?.edit.base == version("sent\n", 2))
    #expect(try await lab.draft()?.edit.text == "latest")
    await editor.retryDraft()
    #expect(await editor.state.prompt == nil)
    #expect(await editor.state.canSave)
}

/// A leftover hidden by a missing key is still on the device. Erasing again
/// must not say that none is left.
@Test func hiddenLeftoverStillCounts() async throws {
    var lab = try await Lab()
    try await lab.seed("a")
    lab.disk.rotateIndex(to: 2, key: 7)
    lab = lab.restart()
    try await lab.seed("b")
    lab.disk.restoreIndexes()
    lab = lab.restart()
    let editor = try await lab.open()
    lab.disk.refuseDelete.withLock { $0 = true }
    let b = try #require(await editor.state.copies.first { $0.edit.text == "b" })
    await editor.answer(.stored(b.reference))
    try #require(await editor.state.choiceOutcome == .stored(remaining: 1))
    lab.disk.keys.withLock { $0.index[1] = .unavailableNow }
    await editor.answer(.memory)
    let state = await editor.state
    #expect(state.copies.map(\.edit.text) == ["b"])
    #expect(state.choiceOutcome == .stored(remaining: 1))
    // With the key back, the same leftover is offered again and can go.
    lab.disk.restoreIndexes()
    lab.disk.refuseDelete.withLock { $0 = false }
    await editor.retryDraft()
    #expect(await editor.state.choiceOutcome == .stored(remaining: 1))
    await editor.answer(.memory)
    #expect(await editor.state.choiceOutcome == nil)
    #expect(try await lab.store.copies(lab.scope, path: path).map(\.edit.text) == ["b"])
}

@Test func disputedExitPreservesAttempt() async throws {
    for edited in [false, true] {
        let lab = try await Lab()
        let editor = try await twoCopies(lab, firstPending: true)
        let before = lab.disk.snapshot()
        await editor.retryDraft()
        if edited { await editor.type("memory only") }
        await editor.requestClose()
        // Only text that is nowhere else deserves the question.
        #expect(await editor.state.prompt == (edited ? .leave : nil))
        if edited { await editor.discardAndClose() }
        #expect(await editor.state.closed)
        #expect(lab.disk.snapshot() == before)
        #expect(try await lab.visit.inventory().pending.count == 1)
    }
}
