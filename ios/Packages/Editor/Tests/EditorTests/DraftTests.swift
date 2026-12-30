import Drafts
import Editor
import Foundation
import Testing

@Test func oneSecondAndExit() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("a")
    await lab.clock.advance(999)
    await editor.type("ab")
    #expect(lab.disk.snapshot().isEmpty)
    await lab.clock.advance(1)
    #expect(try await lab.draft()?.edit.text == "ab")
    await editor.type("abc")
    await lab.clock.advance(999)
    #expect(lab.disk.writes.withLock { $0 } == 1)
    await editor.inactive()
    #expect(try await lab.draft()?.edit.text == "abc")
    await editor.type("abcd")
    await editor.endVisit()
    #expect(try await lab.draft()?.edit.text == "abcd")
    let reopened = try await lab.open()
    await reopened.type("new")
    await reopened.inactive()
    await lab.clock.advance(1000)
    #expect(try await lab.draft()?.edit.text == "new")
    #expect(lab.disk.writes.withLock { $0 } == 4)
}

extension DelayedDiskTests {
    @Test func slowAndFailedDisk() async throws {
        let lab = try await Lab()
        let editor = try await lab.open()
        let started = AsyncStream.makeStream(of: Void.self)
        let latch = DispatchSemaphore(value: 0)
        lab.disk.onWrite.withLock { callback in
            callback = {
                started.continuation.yield()
                if latch.wait(timeout: .now() + 5) != .success { Issue.record("Typing waited for disk") }
            }
        }
        await editor.type("first")
        async let writing: Void = lab.clock.advance(1000)
        for await _ in started.stream { break }
        await editor.type("later")
        latch.signal()
        await writing
        lab.disk.onWrite.withLock { $0 = nil }
        lab.disk.fail.withLock { $0 = true }
        await editor.endVisit()
        #expect(await !editor.state.closed)
        #expect(await editor.state.draftError == .storage)
        #expect(await editor.state.text == "later")
        lab.disk.fail.withLock { $0 = false }
        await editor.inactive()
        #expect(try await lab.draft()?.edit.text == "later")
        #expect(await editor.state.draftError == nil)
    }
}

@Test func recoveryAndConsent() async throws {
    let lab = try await Lab()
    try await lab.seed()
    for error in [ReadFailure.missing, .invalidUTF8, .tooLarge(2_000_000)] {
        await lab.machine.reading(Data(), error: error)
        let failed = try await lab.open()
        #expect(await failed.state.text == nil)
        await failed.requestClose()
        #expect(try await lab.draft()?.edit.text == secret)
    }
    await lab.machine.reading(Data("remote\r\n".utf8), tag: 4)
    let editor = try await lab.open()
    #expect(await editor.state.recovered)
    #expect(await editor.state.text == secret)
    await editor.confirmDiscardRecovered()
    #expect(await editor.state.text == secret)
    await editor.requestDiscardRecovered()
    #expect(await editor.state.prompt == .discardRecovered)
    await editor.dismiss()
    #expect(try await lab.draft()?.edit.text == secret)
    await editor.requestDiscardRecovered()
    await editor.confirmDiscardRecovered()
    #expect(await editor.state.text == "remote")
    #expect(await editor.state.status == .clean)
    #expect(try await lab.draft() == nil)
    await editor.type("next")
    await editor.inactive()
    #expect(try await lab.draft()?.edit.base == version("remote\r\n", 4))
}

@Test func equalAndUndo() async throws {
    let lab = try await Lab()
    try await lab.seed()
    await lab.machine.reading(Data(secret.utf8))
    let editor = try await lab.open()
    #expect(await !editor.state.recovered)
    #expect(try await lab.draft() == nil)
    await editor.type("other")
    await editor.inactive()
    await editor.type(secret)
    await editor.inactive()
    #expect(await editor.state.status == .clean)
    #expect(try await lab.draft() == nil)
    await editor.type("é")
    await editor.endVisit()
    await lab.machine.reading(Data("e\u{301}".utf8))
    let different = try await lab.open()
    #expect(await different.state.recovered)
    await different.type("e\u{301}")
    await different.inactive()
    #expect(await !different.state.recovered)
    #expect(try await lab.draft() == nil)
}

@Test func staleOpening() async throws {
    let lab = try await Lab()
    let old = try await lab.open()
    await old.type("first")
    await lab.machine.saving(.dropped)
    await old.save()
    let request = try #require(await lab.machine.saves.first)
    await old.endVisit()
    let next = try await lab.open()
    await next.type("new")
    await next.inactive()
    let stale = Edit(text: "old", crlf: false, finalNewline: false, base: request.edit.base, revision: 99)
    await #expect(throws: DraftError.stale) {
        try await lab.store.store(stale, generation: request.generation)
    }
    await #expect(throws: DraftError.stale) {
        try await lab.store.discard(#require(try await lab.draft()).reference.origin, revision: 2, generation: request.generation)
    }
    #expect(try await lab.draft()?.edit.text == "new")
}

extension DelayedDiskTests {
    @Test func typingDuringRetryRead() async throws {
        let lab = try await Lab()
        try await lab.seed("stored")
        await lab.machine.reading(Data(), error: .dropped)
        let editor = try await lab.open()
        await lab.machine.reading(Data("remote".utf8))
        let reading = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        lab.disk.onRead.withLock { callback in
            callback = {
                reading.continuation.yield()
                if release.wait(timeout: .now() + 5) != .success { Issue.record("Read did not resume") }
            }
        }
        async let retry: Void = editor.retryRead()
        for await _ in reading.stream { break }
        await editor.replace(6..<6, with: "!")
        #expect(await editor.state.text == "remote!")
        release.signal()
        await retry
        #expect(await editor.state.text == "remote!")
        #expect(await editor.state.copies.map(\.edit.text) == ["stored"])
        #expect(await !editor.state.canSave)
        #expect(try await lab.draft()?.edit.text == "stored")
    }
}
