@testable import Editor
import Foundation
import Testing
@testable import Drafts

@Test func reloadCannotRaceVerification() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("first")
    await lab.machine.saving(.conflict)
    await editor.save()
    try #require(await editor.state.prompt == .conflict)
    let retry = Gate(), reload = Gate()
    await lab.machine.reading(Data("third\n".utf8), tag: 4, gate: retry)
    async let checking: Void = editor.retryDraft()
    await retry.wait()
    await lab.machine.reading(Data("third\n".utf8), tag: 4, gate: reload)
    let reloading = Task {
        await editor.reload()
        await reload.returned()
    }
    await reload.wait()
    await retry.resume()
    await checking
    await editor.type("typed after comparison")
    await editor.inactive()
    #expect(try await lab.draft()?.edit.text == "typed after comparison")
    await reload.resume()
    await reloading.value
    #expect(await lab.machine.reads.count == 2)
    #expect(await editor.state.text == "typed after comparison")
    #expect(try await lab.draft()?.edit.text == "typed after comparison")
}

@Test func equalWithoutAttemptAdoptsFormat() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("one\ntwo")
    await editor.inactive()
    await lab.machine.reading(Data("one\r\ntwo".utf8), tag: 4)
    await editor.retryDraft()
    #expect(await editor.state.status == .clean)
    await editor.replace(4..<7, with: "new")
    await editor.save()
    let sent = try #require(await lab.machine.saves.first?.edit)
    #expect(sent.base == version("one\r\ntwo", 4))
    #expect(sent.fileBytes == Data("one\r\nnew".utf8))
}

extension DelayedDiskTests {
    @Test func inactiveDuringRetryRead() async throws {
        for fail in [false, true] {
            let lab = try await Lab()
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
            await editor.type("later")
            await editor.inactive()
            lab.disk.fail.withLock { $0 = fail }
            release.signal()
            await retry
            #expect(await editor.state.text == "later")
            #expect(await editor.state.durable == !fail)
            #expect(await editor.state.draftError == (fail ? .storage : nil))
            #expect(try await lab.draft()?.edit.text == (fail ? nil : "later"))
        }
    }
}

@Test func savedAbandonDoesNotCreateDraft() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("uploaded")
    await editor.save()
    try #require(await editor.state.status == .saved)
    await lab.machine.reading(Data(), error: .dropped)
    await editor.abandon()
    #expect(try await lab.draft() == nil)
    #expect(await !editor.state.durable)
}

@Test func publishedTerminalLineIsClean() async throws {
    let lab = try await Lab()
    await lab.machine.reading(Data("first".utf8))
    let editor = try await lab.open()
    await editor.type("last\n")
    await lab.machine.saving(.unknown)
    await editor.save()
    let attempt = try #require(await editor.state.pending.first)
    try await lab.store.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: .published(version("last\n", 2))))
    await lab.machine.reading(Data("last\n".utf8), tag: 2)
    await editor.retryDraft()
    #expect(await editor.state.status == .clean)
    #expect(try await lab.draft() == nil)
    await editor.replace(0..<4, with: "next")
    await lab.machine.saving()
    await editor.save()
    #expect(await lab.machine.saves.last?.edit.fileBytes == Data("next\n".utf8))
}

@Test func pendingOwnUploadOnlyOffersVerification() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    await editor.type("later")
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    for _ in 0..<2 {
        await editor.retryDraft()
        #expect(await editor.state.prompt == nil)
        #expect(await editor.state.needsDraftRetry)
        #expect(await !editor.state.canSave)
    }
}

@Test func failedDiscardKeepsVerification() async throws {
    let lab = try await Lab()
    let first = try await lab.open()
    await first.type("sent")
    await lab.machine.saving(.unknown)
    await first.save()
    await first.type("later")
    await first.endVisit()
    let editor = try await lab.open()
    let ref = try #require(await editor.state.pending.first)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(version("sent\n", 2))))
    await lab.machine.reading(Data(), error: .dropped)
    await editor.retryDraft()
    lab.disk.fail.withLock { $0 = true }
    await editor.requestDiscardRecovered()
    await editor.confirmDiscardRecovered()
    #expect(await editor.state.draftError == .storage)
    #expect(await editor.state.needsDraftRetry)
    #expect(await editor.state.text == "later")
    lab.disk.fail.withLock { $0 = false }
    await editor.requestDiscardRecovered()
    await editor.confirmDiscardRecovered()
    #expect(await editor.state.readError == .dropped)
    #expect(await !editor.state.needsDraftRetry)
}

private func inaccessibleAttempt(_ lab: Lab) async throws -> TextEditor {
    let editor = try await lab.open()
    await editor.type("sent")
    let response = Gate()
    await lab.machine.compareActualBytes()
    await lab.machine.saving(.unknown, response: response)
    async let saving: Void = editor.save()
    await response.wait()
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    await response.resume()
    await saving
    try #require(await editor.state.pending.isEmpty)
    try #require(await editor.state.saveError == .unknown)
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    return editor
}

@Test func verificationBeforeKeyRetry() async throws {
    for abandon in [false, true] {
        let lab = try await Lab()
        let editor = try await inaccessibleAttempt(lab)
        await editor.type("later")
        let ref = try #require(try await lab.visit.inventory().pending.first)
        let result: SaveEvidence.Result = abandon ? .rejected : .published(Version(size: 5, seconds: 2, sha256: ref.sentHash))
        try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: result))
        await lab.machine.reading(Data(), error: .dropped)
        await editor.check(abandoning: abandon)
        #expect(await !editor.state.canSave)
        if !abandon { #expect(try await lab.draft()?.edit.base.sha256 == ref.sentHash) }
        await lab.machine.reading(Data("sent\n".utf8), tag: 2)
        await editor.retryDraft()
        #expect(await editor.state.text == "later")
        #expect(await editor.state.prompt == (abandon ? .conflict : nil))
        #expect(try await lab.draft()?.edit.base == (abandon ? version("original\n") : Version(size: 5, seconds: 2, sha256: ref.sentHash)))
    }
}

@Test func unknownJournalFollowsRebasedParent() async throws {
    let lab = try await Lab()
    let editor = try await inaccessibleAttempt(lab)
    await editor.type("later")
    await editor.inactive()
    let ref = try #require(try await lab.visit.inventory().pending.first)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(Version(size: 5, seconds: 2, sha256: ref.sentHash))))
    await editor.type("latest")
    await lab.clock.advance(1000)
    #expect(await editor.edit?.base == Version(size: 5, seconds: 2, sha256: ref.sentHash))
    let memory = await editor.edit
    #expect(try await lab.draft()?.edit == memory)
}

@Test func missingFileOffersCopyOnly() async throws {
    let lab = try await Lab()
    try await lab.seed()
    let snapshot = lab.disk.snapshot()
    await lab.machine.reading(Data(), error: .missing)
    let editor = try await lab.open()
    #expect(await editor.state.readError == .missing)
    #expect(await editor.state.copyOnly.map(\.edit.text) == [secret])
    await editor.type("blocked")
    #expect(await editor.state.text == nil)
    #expect(await !editor.state.canSave)
    #expect(lab.disk.snapshot() == snapshot)
    await lab.machine.reading(Data("original\n".utf8))
    await editor.retryRead()
    #expect(await editor.state.copyOnly.isEmpty)
    #expect(await editor.state.text == secret)
}

@Test func leaveDisputedMemory() async throws {
    let lab = try await Lab()
    try await lab.seed()
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    let editor = try await lab.open()
    await editor.type("other")
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    await editor.retryDraft()
    #expect(await editor.state.canChoose)
    await editor.requestClose()
    #expect(await editor.state.prompt == .leave)
    await editor.discardAndClose()
    #expect(await editor.state.closed)
    #expect(try await lab.draft()?.edit.text == secret)
}

private func conflict(_ lab: Lab, _ editor: TextEditor) async throws {
    await lab.machine.reading(Data("third\n".utf8), tag: 4)
    await editor.retryDraft()
    try #require(await editor.state.prompt == .conflict)
}

@Test func reloadWithoutStoredCopy() async throws {
    for recovered in [false, true] {
        let lab = try await Lab()
        let editor = try await lab.open()
        lab.disk.fail.withLock { $0 = true }
        await editor.type("mine")
        await editor.inactive()
        try await conflict(lab, editor)
        try #require(await editor.state.draftError == .storage)
        if recovered { lab.disk.fail.withLock { $0 = false } }
        await editor.reload()
        #expect(await editor.state.text == "third")
        #expect(await editor.state.status == .clean)
        #expect(await editor.state.draftError == nil)
        #expect(await editor.state.reloadError == nil)
        lab.disk.fail.withLock { $0 = false }
        await editor.type("next")
        await editor.save()
        #expect(await lab.machine.saves.last?.edit.base == version("third\n", 4))
    }
}

@Test func refusedReloadSaysWhy() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    try await conflict(lab, editor)
    let before = lab.disk.snapshot()
    lab.disk.refuseDelete.withLock { $0 = true }
    await editor.reload()
    #expect(await editor.state.reloadError == .storage)
    #expect(await editor.state.text == "mine")
    #expect(lab.disk.snapshot() == before)
    lab.disk.refuseDelete.withLock { $0 = false }
    await editor.retryDraft()
    #expect(await editor.state.reloadError == nil)
    await editor.reload()
    #expect(await editor.state.text == "third")
    #expect(try await lab.draft() == nil)
}

// The write reached the disk and only its confirmation failed.
@Test func reloadRemovesUnconfirmedWrite() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    try await conflict(lab, editor)
    lab.disk.failAfterWrite.withLock { $0 = true }
    await editor.type("newer")
    await editor.inactive()
    try #require(await editor.state.draftError == .storage)
    try #require(try await lab.draft()?.edit.text == "newer")
    await editor.reload()
    #expect(await editor.state.text == "third")
    #expect(try await lab.draft() == nil)
}

private func uncertain(_ lab: Lab) async throws -> TextEditor {
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    try #require(await editor.state.pending.count == 1)
    return editor
}

@Test func confirmedDiscardLeavesWithFailingDisk() async throws {
    let lab = try await Lab()
    let editor = try await uncertain(lab)
    let before = lab.disk.snapshot()
    lab.disk.fail.withLock { $0 = true }
    await editor.type("later")
    await editor.endVisit()
    #expect(await !editor.state.closed) // Nobody agreed to lose this text.
    await editor.requestClose()
    await editor.dismiss()
    #expect(await editor.state.text == "later")
    await editor.requestClose()
    await editor.discardAndClose()
    #expect(await editor.state.closed)
    #expect(await editor.state.draftError == .storage)
    #expect(lab.disk.snapshot() == before)
    lab.disk.fail.withLock { $0 = false }
    let next = try await lab.open()
    #expect(await next.state.text == "sent")
    #expect(await next.state.pending.count == 1)
}

@Test func confirmedDiscardLeavesUnremovableCopy() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    lab.disk.refuseDelete.withLock { $0 = true }
    await editor.requestClose()
    await editor.discardAndClose()
    #expect(await editor.state.closed)
    #expect(await editor.state.draftError == .storage)
    #expect(try await lab.draft()?.edit.text == "mine")
}

@Test func confirmedDiscardLeavesAfterMismatch() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    let response = Gate()
    await lab.machine.saving(response: response)
    await editor.type("sent")
    async let saving: Void = editor.save()
    await response.wait()
    await editor.type("later")
    lab.visit.identityChanged()
    await response.resume()
    await saving
    #expect(await editor.state.text == "later")
    await editor.requestClose()
    await editor.discardAndClose()
    #expect(await editor.state.closed)
}

extension DelayedDiskTests {
    @Test func leavingRefusesInput() async throws {
        let lab = try await Lab()
        let editor = try await uncertain(lab)
        // Leaving still has something to write only if asking could not store it.
        lab.disk.fail.withLock { $0 = true }
        await editor.type("later")
        await editor.requestClose()
        lab.disk.fail.withLock { $0 = false }
        let writing = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        lab.disk.onWrite.withLock { callback in
            callback = {
                writing.continuation.yield()
                if release.wait(timeout: .now() + 5) != .success { Issue.record("Write did not resume") }
            }
        }
        async let leaving: Void = editor.discardAndClose()
        for await _ in writing.stream { break }
        await editor.type("not confirmed")
        #expect(await editor.state.text == "later")
        release.signal()
        await leaving
        #expect(await editor.state.closed)
        #expect(try await lab.draft()?.edit.text == "later")
    }
}

@Test func undoDuringUncertainSaveIsKept() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    let response = Gate()
    await lab.machine.saving(.unknown, response: response)
    await editor.type("sent")
    async let saving: Void = editor.save()
    await response.wait()
    await editor.type("original")
    await response.resume()
    await saving
    #expect(await editor.state.durable)
    #expect(await editor.state.draftError == nil)
    #expect(try await lab.draft()?.edit.text == "original")
    #expect(try await lab.visit.inventory().pending.count == 1)
}

@Test func undoWithoutKeyKeepsRevision() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    for text in ["one", "two", "three", "four"] { await editor.type(text) }
    await editor.inactive()
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    await editor.type("original")
    await editor.retryDraft()
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    await editor.type("again")
    await editor.retryDraft()
    #expect(await editor.state.draftError == nil)
    #expect(await editor.state.canSave)
    #expect(try await lab.draft()?.edit.text == "again")
}
