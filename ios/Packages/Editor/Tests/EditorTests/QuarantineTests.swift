import Editor
import Foundation
import Testing
@testable import Drafts

@Test func pendingAcrossAliases() async throws {
    let lab = try await Lab()
    let editor = try await lab.open(alias, target: path)
    await editor.type(secret)
    await lab.machine.saving(.unknown)
    await editor.save()
    await editor.type("after")
    await editor.endVisit()
    lab.disk.keys.withLock {
        $0.activeIndex = 2
        $0.index[2] = .available(Data(repeating: 7, count: 32))
    }
    let inventory = try await lab.visit.inventory()
    #expect(inventory.pending.map(\.original) == [alias])
    #expect(try await lab.draft(alias)?.edit.text == "after")
    for name in [path, alias, other] {
        let open = try await lab.open(name, target: path)
        #expect(await open.state.pending.count == 1)
        await open.type("changed")
        #expect(await !open.state.canSave)
        await open.save()
        await open.endVisit()
    }
    #expect(await lab.machine.saves.count == 1)
    #expect(try await lab.visit.inventory().pending.count == 1)
}

@Test func unknownThenTwoCopies() async throws {
    let lab = try await Lab()
    try await lab.seed()
    let original = lab.disk.snapshot()
    lab.disk.keys.withLock {
        $0.index[1] = .unavailableNow
        $0.index[2] = .available(Data(repeating: 7, count: 32))
        $0.activeIndex = 2
    }
    let editor = try await lab.open()
    #expect(await editor.state.warnUnknown)
    await editor.type("new")
    #expect(await editor.state.canSave)
    await editor.endVisit()
    #expect(lab.disk.snapshot().count == 2)
    for (id, bytes) in original { #expect(lab.disk.snapshot()[id] == bytes) }
    let next = try await lab.open(other)
    #expect(await !next.state.warnUnknown)
    lab.disk.keys.withLock { $0.index[1] = .available(indexKey) }
    await lab.machine.reading(Data("remote\r\n".utf8), tag: 6)
    let snapshot = lab.disk.snapshot()
    do {
        let duplicate = try await lab.open()
        #expect(await duplicate.state.draftError == .reconciliationRequired)
        #expect(await Set(duplicate.state.copies.map(\.edit.text)) == [secret, "new"])
        #expect(await duplicate.state.text == "remote")
        await duplicate.type("in memory")
        let current = try #require(await duplicate.state.memory)
        #expect(current.base == version("remote\r\n", 6))
        #expect(current.crlf)
        #expect(current.text == "in memory")
        let shown = await duplicate.state.copies
        for copy in shown + shown.reversed() {
            #expect([secret, "new"].contains(copy.edit.text))
            let inspected = await duplicate.state
            #expect(inspected.memory == current)
            #expect(inspected.text == "in memory" && inspected.dirty)
            #expect(!inspected.durable && !inspected.canSave)
            #expect(lab.disk.snapshot() == snapshot)
        }
        await duplicate.choose(.memory)
        await duplicate.inactive()
        #expect(await duplicate.state.durable)
        #expect(await duplicate.state.copies.isEmpty)
        #expect(try await lab.draft()?.edit.base == current.base)
        #expect(try await lab.draft()?.edit.crlf == true)
        #expect(lab.disk.snapshot().count == 1)
    }
    let app = lab.restart()
    let reopened = try await app.open()
    #expect(await reopened.state.text == "in memory")
    #expect(await reopened.state.recovered)
    await reopened.save()
    #expect(await reopened.state.prompt == .conflict)
    #expect(await app.machine.saves.isEmpty)
}

@Test func lossAndRecovery() async throws {
    let lab = try await Lab()
    try await lab.seed()
    let original = lab.disk.snapshot()
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    let editor = try await lab.open()
    #expect(await editor.state.draftError == .unavailableNow)
    #expect(await !editor.state.canDiscardUnreadable)
    await editor.type("still here")
    await editor.inactive()
    #expect(await !editor.state.canSave)
    #expect(lab.disk.snapshot() == original)
    lab.disk.keys.withLock { $0.content[1] = .lost }
    await editor.retryDraft()
    #expect(await editor.state.canDiscardUnreadable)
    #expect(await editor.state.text == "still here")
    let consent = try await lab.store.requestDiscard { $0.count == 1 }
    try await lab.store.discardUnreadable(consent)
    lab.disk.keys.withLock {
        $0.content[2] = .available(Data(repeating: 5, count: 32))
        $0.activeContent = 2
    }
    await lab.machine.reading(Data("changed remotely".utf8), tag: 5)
    await editor.retryDraft()
    #expect(await editor.state.text == "still here")
    #expect(await editor.state.prompt == .conflict)
    #expect(await lab.machine.reads.count >= 2)
    await editor.dismiss()
    await editor.save()
    #expect(await lab.machine.saves.isEmpty)
    await editor.inactive()
    #expect(try await lab.draft()?.edit.text == "still here")
}

@Test func damagedDestinationOnly() async throws {
    let lab = try await Lab()
    try await lab.seed()
    lab.disk.records.withLock {
        let id = $0.keys.first!
        let last = $0[id]!.count - 1
        $0[id]![last] ^= 1
    }
    let blocked = try await lab.open(alias, target: path)
    await blocked.type("draft")
    #expect(await blocked.state.unreadable.map(\.reason) == [.damaged])
    #expect(await !blocked.state.canSave)
    await blocked.requestClose()
    #expect(await !blocked.state.canSaveAndClose)
    let free = try await lab.open(other)
    await free.type("ok")
    #expect(await free.state.canSave)
    await free.save()
    #expect(await free.state.status == .saved)
}

@Test func privateDiagnostics() async throws {
    let lab = try await Lab()
    await lab.machine.reading(Data(), error: .permission)
    let failed = try await lab.open()
    checkPrivacy(await failed.state)
    await failed.requestClose()
    await lab.machine.reading(Data(secret.utf8))
    let open = try await lab.open()
    await open.type(secret + "!")
    await lab.machine.saving(.failed)
    await open.save()
    checkPrivacy(await open.state)
    checkPrivacy(open)
    checkPrivacy(lab.visit)
    checkPrivacy(await lab.machine.saves)
    await open.endVisit()
    lab.disk.keys.withLock { $0.content[1] = .lost }
    let blocked = try await lab.open()
    checkPrivacy(await blocked.state)
    let consent = try await lab.store.requestDiscard { copies in checkPrivacy(copies); return true }
    lab.disk.fail.withLock { $0 = true }
    do {
        try await lab.store.discardUnreadable(consent)
        Issue.record("Discard succeeded")
    } catch { checkPrivacy(error) }
}

private func checkPrivacy<T>(_ value: T) {
    var output = "\(value) \(String(reflecting: value))"
    dump(value, to: &output)
    #expect(!output.contains("SENTINEL"))
}

@Test func restoreWhileEditing() async throws {
    let lab = try await Lab()
    try await lab.seed()
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    let editor = try await lab.open()
    await editor.type("memory")
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    await editor.retryDraft()
    #expect(await editor.state.text == "memory")
    #expect(await editor.state.copies.map(\.edit.text) == [secret])
    #expect(await !editor.state.canSave)
    await editor.inactive()
    #expect(try await lab.draft()?.edit.text == secret)
    let memory = try #require(await editor.state.memory)
    let disk = try #require(await editor.state.copies.first)
    await editor.choose(.memory)
    await editor.inactive()
    let persisted = try #require(try await lab.draft())
    #expect(persisted.edit.revision > max(memory.revision, disk.edit.revision))
    #expect(persisted.edit.base == memory.base)
    #expect(try await lab.draft()?.edit.text == "memory")
}
