import Editor
import Foundation
import Testing
@testable import Drafts

private let sent = version("sent\n", 2)
private let later = version("later\n", 3)

private func reopened(_ lab: Lab, later: Bool, abandoning: Bool = false) async throws -> TextEditor {
    let first = try await lab.open()
    await first.type("sent")
    await lab.machine.saving(.unknown)
    await first.save()
    if later { await first.type("later") }
    await first.endVisit()
    try #require(await first.state.closed)
    let editor = try await lab.open()
    let ref = try #require(await editor.state.pending.first)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref,
        result: abandoning ? .rejected : .published(sent)))
    await lab.machine.saving(publishAs: 3)
    await lab.machine.reading(Data(), error: .dropped)
    await editor.retryDraft(abandoningVerification: abandoning)
    return editor
}

private func readSent(_ lab: Lab, _ editor: TextEditor) async {
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    await editor.retryDraft()
}

private func blocked(_ lab: Lab, _ editor: TextEditor) async {
    let state = await editor.state
    #expect(state.needsDraftRetry)
    #expect(state.pending.isEmpty && state.saveError == nil)
    #expect(!state.canSave && !state.canSaveAndClose)
    await editor.save()
    await editor.requestClose()
    await editor.saveAndClose()
    await editor.dismiss()
    await editor.resolveConflict()
    #expect(await lab.machine.saves.count == 1)
    #expect(await !editor.state.closed)
}

@Test func reopenedRetryGate() async throws {
    for edited in [false, true] {
        let lab = try await Lab()
        let editor = try await reopened(lab, later: edited)
        #expect(await editor.state.readError == .dropped)
        await blocked(lab, editor)
        for error in [ReadFailure.missing, .permission, .invalidUTF8, .tooLarge(1_048_577)] {
            await lab.machine.reading(Data(), error: error)
            await editor.retryDraft()
            #expect(await editor.state.readError == error)
            #expect(await editor.state.needsDraftRetry)
            #expect(await editor.state.text == (edited ? "later" : "sent"))
            #expect(await !editor.state.canSave)
        }
        await editor.type("typed")
        await lab.clock.advance(1000)
        #expect(try await lab.draft()?.edit.text == "typed")
        await editor.type("latest")
        await editor.inactive()
        #expect(await editor.state.durable)
        #expect(try await lab.draft()?.edit.text == "latest")
        await blocked(lab, editor)
        await readSent(lab, editor)
        #expect(await editor.state.canSave)
        await editor.save()
        #expect(await lab.machine.saves.last?.edit.base == sent)
        #expect(try await lab.draft() == nil)
    }
}

@Test func thirdRestoresEarlierPublication() async throws {
    let lab = try await Lab()
    let editor = try await reopened(lab, later: true)
    #expect(await !editor.state.canSave)
    #expect(await editor.state.needsDraftRetry)
    await readSent(lab, editor)
    #expect(await !editor.state.needsDraftRetry)
    #expect(await editor.state.prompt == nil)
    #expect(await editor.state.status == .changed)
    await editor.save()
    #expect(await lab.machine.saves.last?.edit.base == sent)
    #expect(await editor.state.status == .saved)
    await editor.type("more")
    await readSent(lab, editor)
    #expect(await editor.state.prompt == .conflict)
    #expect(try await lab.draft()?.edit.base == later)
    await editor.dismiss()
    await editor.save()
    #expect(await lab.machine.saves.count == 2)
    #expect(await editor.state.text == "more")
}

@Test func thirdDuringVerification() async throws {
    let lab = try await Lab()
    let editor = try await reopened(lab, later: true)
    await lab.machine.reading(Data("third\n".utf8), tag: 4)
    await editor.retryDraft()
    #expect(await editor.state.prompt == .conflict)
    #expect(await editor.state.text == "later")
    #expect(try await lab.draft()?.edit.base == sent)
    await editor.save()
    #expect(await lab.machine.saves.count == 1)
}

@Test func noGhostAfterVerifiedSave() async throws {
    let lab = try await Lab()
    let editor = try await reopened(lab, later: true)
    #expect(await !editor.state.canSaveAndClose)
    await readSent(lab, editor)
    await editor.save()
    let state = await editor.state
    #expect(state.status == .saved && !state.recovered)
    #expect(!state.needsDraftRetry)
    #expect(try await lab.draft() == nil)
    await editor.requestClose()
    #expect(await editor.state.closed)
    #expect(try await lab.draft() == nil)
    await lab.machine.reading(Data("third\n".utf8), tag: 4)
    let next = try await lab.open()
    #expect(await next.state.text == "third")
    #expect(await !next.state.recovered)
}

@Test func noOldBaseAfterReopening() async throws {
    let lab = try await Lab()
    let editor = try await reopened(lab, later: false)
    #expect(await !editor.state.canSave)
    await editor.save()
    #expect(await lab.machine.saves.count == 1)
    await readSent(lab, editor)
    #expect(await editor.state.status == .clean)
    #expect(await editor.state.prompt == nil)
    #expect(try await lab.draft() == nil)
    await editor.type("later")
    await editor.save()
    #expect(await lab.machine.saves.map(\.edit.base) == [version("original\n"), sent])
}

@Test func recreatedBaseAcrossRestart() async throws {
    for restored in [false, true] {
        let lab = try await Lab()
        let editor = try await reopened(lab, later: false)
        let base = try #require(try await lab.draft()?.edit.base)
        #expect(base.size == sent.size && base.sha256 == sent.sha256)
        await editor.type("longer after verification")
        await editor.endVisit()
        let app = lab.restart()
        if !restored { await app.machine.reading(Data("sent\n".utf8), tag: 2) }
        let next = try await app.open()
        #expect(await next.state.text == "longer after verification")
        await next.save()
        if restored {
            #expect(await next.state.prompt == .conflict)
            #expect(await app.machine.saves.isEmpty)
        } else {
            let request = try #require(await app.machine.saves.first)
            #expect(request.edit.base.sha256 == sent.sha256 && request.edit.base.size == sent.size)
            #expect(await next.state.status == .saved)
            #expect(try await app.draft() == nil)
        }
    }
}

@Test func abandonSurvivesFailedRead() async throws {
    let lab = try await Lab()
    let editor = try await reopened(lab, later: true, abandoning: true)
    #expect(await editor.state.abandonedVerification)
    #expect(await !editor.state.canSave)
    #expect(await editor.state.needsDraftRetry)
    await readSent(lab, editor)
    #expect(await !editor.state.needsDraftRetry)
    #expect(await editor.state.prompt == .conflict)
    #expect(await editor.state.canSave)
    #expect(try await lab.draft()?.edit.base == version("original\n"))
    await editor.save()
    #expect(await lab.machine.saves.count == 1)
}

@Test func verificationNeedsGeneration() async throws {
    let lab = try await Lab()
    let editor = try await reopened(lab, later: true)
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    await readSent(lab, editor)
    #expect(await editor.state.draftError == .unavailableNow)
    #expect(await editor.state.needsDraftRetry)
    #expect(await !editor.state.canSave)
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    await readSent(lab, editor)
    #expect(await editor.state.canSave)
    #expect(await editor.state.prompt == nil)
    await editor.save()
    #expect(await lab.machine.saves.last?.edit.base == sent)
}

@Test func failedFlushWhileVerifying() async throws {
    let lab = try await Lab()
    let editor = try await reopened(lab, later: false)
    lab.disk.fail.withLock { $0 = true }
    await editor.type("original")
    await editor.endVisit()
    #expect(await !editor.state.closed)
    #expect(await editor.state.draftError == .storage)
    lab.disk.fail.withLock { $0 = false }
    await readSent(lab, editor)
    #expect(await editor.state.text == "original")
    #expect(await editor.state.durable)
    #expect(await editor.state.canSave)
}

@Test func abandonDoesNotRecapturePendingHash() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    await editor.type("later")
    await editor.endVisit()
    let next = try await lab.open()
    let ref = try #require(await next.state.pending.first)
    await lab.machine.reading(Data(), error: .dropped)
    await next.retryDraft(abandoningVerification: true)
    #expect(await !next.state.canSave)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .rejected))
    await readSent(lab, next)
    #expect(await next.state.prompt == .conflict)
    #expect(try await lab.draft()?.edit.base == version("original\n"))
    await next.save()
    #expect(await lab.machine.saves.count == 1)
}

@Test func rejectedPublicationKeepsOriginal() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    await editor.endVisit()
    let next = try await lab.open()
    let ref = try #require(await next.state.pending.first)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .rejected))
    await lab.machine.reading(Data(), error: .dropped)
    await next.retryDraft()
    #expect(await !next.state.canSave)
    #expect(try await lab.draft()?.edit.base == version("original\n"))
    await lab.machine.reading(Data("original\n".utf8))
    await next.retryDraft()
    #expect(await next.state.canSave)
    #expect(await next.state.prompt == nil)
    await lab.machine.saving()
    await next.save()
    #expect(await lab.machine.saves.last?.edit.base == version("original\n"))
    #expect(try await lab.draft() == nil)
}

@Test func recreatedBaseUsesExactSentBytes() async throws {
    let lab = try await Lab()
    await lab.machine.reading(Data("old\r\n".utf8))
    let first = try await lab.open()
    await first.type("a\nb")
    await lab.machine.saving(.unknown)
    await first.save()
    await first.endVisit()
    let editor = try await lab.open()
    let ref = try #require(await editor.state.pending.first)
    let published = version("a\r\nb\r\n", 2)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(published)))
    await editor.type("much longer in memory")
    await lab.machine.reading(Data(), error: .dropped)
    await editor.retryDraft()
    let draft = try #require(try await lab.draft())
    #expect(draft.edit.base.size == 6)
    #expect(draft.edit.base.sha256 == published.sha256)
    #expect(draft.edit.base.seconds == nil)
    #expect(draft.edit.text == "much longer in memory")
    #expect(await editor.state.needsDraftRetry)
}

@Test func leaveAfterFailedCleanFlush() async throws {
    let lab = try await Lab()
    let editor = try await reopened(lab, later: false)
    lab.disk.fail.withLock { $0 = true }
    await editor.type("original")
    await editor.requestClose()
    #expect(await editor.state.prompt == .leave)
    #expect(await !editor.state.canSaveAndClose)
    await editor.dismiss()
    #expect(await editor.state.text == "original")
    await editor.requestClose()
    await editor.discardAndClose()
    #expect(await editor.state.closed)
}
