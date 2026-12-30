@testable import Drafts
import Editor
import Foundation
import Testing

@Test func statusAndNewerText() async throws {
    let lab = try await Lab()
    try await lab.seed()
    let editor = try await lab.open()
    #expect(await editor.state.status == .changed)
    #expect(await editor.state.canSave)
    let gate = Gate()
    await lab.machine.saving(gate: gate)
    async let saving: Void = editor.save()
    await gate.wait()
    #expect(await editor.state.status == .saving)
    #expect(await !editor.state.canSave)
    await editor.save()
    await editor.type("newer")
    await lab.clock.advance(1000)
    await gate.resume()
    await saving
    #expect(await editor.state.status == .changed)
    #expect(await !editor.state.recovered)
    #expect(try await lab.draft()?.edit.text == "newer")
    #expect(try await lab.draft()?.edit.base == version(secret + "\n", 2))
    await editor.save()
    #expect(await editor.state.status == .saved)
    #expect(await !editor.state.canSave)
    #expect(try await lab.draft() == nil)
    #expect(await lab.machine.saves.map(\.edit.text) == [secret, "newer"])
}

@Test func leaveOptions() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    #expect(await editor.state.status == .clean)
    await editor.type(secret)
    await editor.requestClose()
    #expect(await editor.state.prompt == .leave)
    #expect(await editor.state.canSaveAndClose)
    await editor.dismiss()
    await editor.discardAndClose()
    #expect(await editor.state.text == secret)
    #expect(await !editor.state.closed)
    await editor.inactive()
    await editor.requestClose()
    await editor.discardAndClose()
    #expect(await editor.state.closed)
    #expect(try await lab.draft() == nil)
    #expect(await lab.machine.saves.isEmpty)
}

@Test func saveAndCloseWaits() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("first")
    let gate = Gate()
    await lab.machine.saving(gate: gate)
    async let saving: Void = editor.save()
    await gate.wait()
    await editor.requestClose()
    #expect(await editor.state.prompt == .leave)
    #expect(await editor.state.canSaveAndClose)
    await editor.saveAndClose()
    await editor.type("second")
    #expect(await !editor.state.closed)
    await gate.resume()
    await saving
    #expect(await lab.machine.saves.map(\.edit.text) == ["first", "second"])
    #expect(await lab.machine.saves.last?.edit.base == version("first\n", 2))
    #expect(await editor.state.closed)
    #expect(try await lab.draft() == nil)
}

@Test func failedSaveAndClose() async throws {
    for failure in [SaveFailure.permission, .dropped, .failed, .conflict, .unknown, .identityMismatch] {
        let lab = try await Lab()
        let editor = try await lab.open()
        await editor.type(secret)
        await lab.machine.saving(failure)
        await editor.requestClose()
        await editor.saveAndClose()
        #expect(await !editor.state.closed)
        #expect(await editor.state.text == secret)
        #expect(try await lab.draft()?.edit.text == secret)
        #expect(await editor.state.saveError == failure)
        if failure == .unknown || failure == .identityMismatch {
            #expect(await !editor.state.canSave)
        } else if failure != .conflict {
            #expect(await editor.state.canSave)
            await lab.machine.saving()
            await editor.requestClose()
            await editor.saveAndClose()
            #expect(await editor.state.closed)
        }
    }
}

@Test func conflictKeepsOriginalBase() async throws {
    let lab = try await Lab()
    try await lab.seed()
    await lab.machine.reading(Data("remote".utf8), tag: 4)
    let editor = try await lab.open()
    await editor.type("remote")
    await editor.type("local")
    await lab.machine.saving(.conflict)
    await editor.save()
    #expect(await lab.machine.saves.first?.edit.base == version("original\n"))
    #expect(await editor.state.prompt == .conflict)
    await editor.dismiss()
    await editor.type("later")
    await editor.save()
    #expect(await editor.state.prompt == .conflict)
    #expect(await lab.machine.saves.count == 1)
    let gate = Gate()
    await lab.machine.reading(Data("latest".utf8), tag: 5, gate: gate)
    async let reloading: Void = editor.reload()
    await gate.wait()
    await editor.type("ignored")
    #expect(await editor.state.status == .reloading)
    #expect(await editor.state.text == "later")
    #expect(await !editor.state.canSave)
    await gate.resume()
    await reloading
    #expect(await editor.state.text == "latest")
    #expect(await editor.state.status == .clean)
    #expect(try await lab.draft() == nil)
}

@Test func visitMismatch() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("draft")
    await lab.machine.saving(.conflict)
    await editor.save()
    await lab.machine.reading(Data(), error: .dropped)
    await editor.reload()
    #expect(await editor.state.readError == .dropped)
    lab.visit.identityChanged()
    await editor.type(secret)
    #expect(await editor.state.identityMismatch)
    #expect(await editor.state.text == secret)
    #expect(await editor.state.readError == nil)
    #expect(await !editor.state.canSave)
    await editor.requestClose()
    #expect(await !editor.state.canSaveAndClose)
    await editor.dismiss()
    await editor.save()
    #expect(await lab.machine.saves.count == 1)
    await editor.endVisit()
    let next = try await lab.open()
    #expect(await next.state.identityMismatch)
    #expect(await lab.machine.reads.count == 2)
}

@Test func mismatchWhileSaving() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("first")
    let gate = Gate()
    await lab.machine.saving(.unknown, gate: gate)
    async let save: Void = editor.save()
    await gate.wait()
    await editor.requestClose()
    await editor.saveAndClose()
    lab.visit.identityChanged()
    await editor.type("after")
    await gate.resume()
    await save
    #expect(await editor.state.identityMismatch)
    #expect(await !editor.state.closed)
    #expect(await editor.state.pending.count == 1)
    #expect(await editor.state.text == "after")
    #expect(try await lab.draft()?.edit.text == "after")
    #expect(await !editor.state.canSaveAndClose)
}

@Test func delegateConflictDecision() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("first")
    await editor.resolveConflict()
    #expect(await lab.machine.saves.isEmpty)
    await lab.machine.saving(.conflict)
    await editor.save()
    await editor.dismiss()
    await editor.type("newest")
    await editor.save()
    #expect(await lab.machine.saves.count == 1)
    await lab.machine.saving()
    await editor.resolveConflict()
    #expect(await lab.machine.saves.map(\.intent) == [.save, .resolveConflict])
    #expect(await lab.machine.saves.last?.edit.text == "newest")
    #expect(await editor.state.status == .saved)
}

@Test(arguments: [false, true]) func newBlockBeforeSave(stored: Bool) async throws {
    let lab = try await Lab()
    let editor = try await lab.open(alias, target: path)
    await editor.type(secret)
    if stored { await editor.inactive() }
    let own = Set(lab.disk.snapshot().keys)
    let opened = try await lab.store.load(lab.scope, path: path)
    let edit = Edit(text: "other", crlf: false, finalNewline: false, base: version("base"), revision: 1)
    try await lab.store.store(edit, generation: opened.generation)
    lab.disk.records.withLock {
        let id = $0.keys.first { !own.contains($0) }!
        let last = $0[id]!.count - 1
        $0[id]![last] ^= 1
    }
    await editor.save()
    #expect(await lab.machine.saves.isEmpty)
    #expect(await !editor.state.canSave)
    #expect(await editor.state.unreadable.count == 1)
}

@Test func plainSaveAfterFailedClose() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("new")
    await lab.machine.saving(.permission)
    await editor.requestClose()
    await editor.saveAndClose()
    #expect(await !editor.state.closed)
    await lab.machine.saving()
    await editor.save()
    #expect(await editor.state.status == .saved)
    #expect(await !editor.state.closed)
    #expect(try await lab.draft() == nil)
}

@Test func mismatchOnSuccessfulResponse() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    let gate = Gate()
    await lab.machine.saving(response: gate)
    await editor.type("sent")
    async let save: Void = editor.save()
    await gate.wait()
    lab.visit.identityChanged()
    await gate.resume()
    await save
    let state = await editor.state
    #expect(state.identityMismatch && state.saveError == .identityMismatch)
    #expect(state.status != .saved && !state.canSave)
    #expect(state.text == "sent")
}
