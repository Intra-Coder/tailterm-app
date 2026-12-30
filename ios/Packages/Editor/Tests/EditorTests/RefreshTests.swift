@testable import Drafts
import Editor
import Foundation
import Testing

@Test func journalDuringRead() async throws {
    for failure in [ReadFailure.dropped, nil] {
        let lab = try await Lab()
        let editor = try await lab.open()
        await editor.type("old")
        await editor.inactive()
        await editor.type("before")
        let gate = Gate()
        await lab.machine.reading(Data("original\n".utf8), error: failure, gate: gate)
        async let refresh: Void = editor.retryDraft()
        await gate.wait()
        #expect(try await lab.draft()?.edit.text == "before")
        await editor.type("during")
        await lab.clock.advance(999)
        #expect(try await lab.draft()?.edit.text == "before")
        await lab.clock.advance(1)
        #expect(try await lab.draft()?.edit.text == "during")
        await editor.type("inactive")
        await editor.inactive()
        #expect(try await lab.draft()?.edit.text == "inactive")
        await editor.type("exit")
        await editor.endVisit()
        #expect(await editor.state.closed)
        #expect(try await lab.draft()?.edit.text == "exit")
        await gate.resume()
        await refresh
        #expect(await editor.state.text == nil)
        #expect(await editor.state.readError == nil)
        #expect(try await lab.draft()?.edit.text == "exit")
    }
}

@Test func latestOnReadReturn() async throws {
    for failure in [ReadFailure.dropped, nil] {
        let lab = try await Lab()
        let editor = try await lab.open()
        await editor.type("old")
        await editor.inactive()
        await editor.type("old and new")
        let gate = Gate()
        await lab.machine.reading(Data("original\n".utf8), error: failure, gate: gate)
        async let refresh: Void = editor.retryDraft()
        await gate.wait()
        await editor.type("latest")
        await gate.resume()
        await refresh
        let state = await editor.state
        #expect(state.readError == failure)
        #expect(state.draftError == nil)
        #expect(state.copies.isEmpty)
        #expect(state.durable && state.canSave)
        #expect(try await lab.draft()?.edit.text == "latest")
    }
}

@Test func retryOwnCopy() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("old")
    await editor.inactive()
    await editor.type("old and new")
    await editor.retryDraft()
    #expect(await editor.state.copies.isEmpty)
    #expect(await editor.state.canSave)
    #expect(try await lab.draft()?.edit.text == "old and new")
}

@Test func recoveryAfterDiscard() async throws {
    let lab = try await Lab()
    try await lab.seed()
    lab.disk.keys.withLock { $0.content[1] = .lost }
    let editor = try await lab.open()
    await editor.type("memory")
    await lab.clock.advance(1000)
    #expect(await editor.state.draftError == .lost)
    let consent = try await lab.store.requestDiscard { _ in true }
    try await lab.store.discardUnreadable(consent)
    lab.disk.keys.withLock {
        $0.content[2] = .available(Data(repeating: 5, count: 32))
        $0.activeContent = 2
    }
    await editor.retryDraft()
    #expect(await editor.state.prompt == nil)
    #expect(await editor.state.durable)
    #expect(await editor.state.canSave)
    #expect(try await lab.draft()?.edit.text == "memory")
}

@Test func refreshWriteFailure() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    let gate = Gate()
    await lab.machine.reading(Data(), error: .dropped, gate: gate)
    async let refresh: Void = editor.retryDraft()
    await gate.wait()
    lab.disk.fail.withLock { $0 = true }
    await editor.type("memory")
    await lab.clock.advance(1000)
    #expect(await editor.state.draftError == .storage)
    await gate.resume()
    await refresh
    let state = await editor.state
    #expect(state.text == "memory")
    #expect(state.readError == .dropped)
    #expect(!state.durable && state.draftError == .storage)
    lab.disk.fail.withLock { $0 = false }
    await editor.inactive()
    #expect(try await lab.draft()?.edit.text == "memory")
}
