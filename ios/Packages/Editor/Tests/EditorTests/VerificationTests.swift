@testable import Editor
import Foundation
import Testing
@testable import Drafts

private func uncertain(_ lab: Lab) async throws -> TextEditor {
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    try #require(await editor.state.pending.count == 1)
    return editor
}

private func verify(_ lab: Lab, seconds: Int64? = 2) async throws {
    let ref = try #require(try await lab.visit.inventory().pending.first)
    let sent = version("sent\n", 2)
    let evidence = Version(size: sent.size, seconds: seconds, sha256: sent.sha256)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(evidence)))
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    await lab.machine.saving()
}

@Test func verifiedPublication() async throws {
    let lab = try await Lab()
    let editor = try await uncertain(lab)
    try await verify(lab)
    await editor.retryDraft()
    #expect(await editor.state.status == .clean)
    #expect(await editor.state.prompt == nil)
    #expect(await editor.state.pending.isEmpty)
    #expect(try await lab.draft() == nil)
    await editor.type("more")
    await editor.save()
    #expect(await lab.machine.saves.map(\.edit.text) == ["sent", "more"])
    #expect(await lab.machine.saves.last?.edit.base == version("sent\n", 2))
}

@Test func verifiedWithNewerEdit() async throws {
    for persisted in [true, false] {
        let lab = try await Lab()
        let editor = try await uncertain(lab)
        await editor.type("later")
        if persisted { await lab.clock.advance(1000) }
        try await verify(lab)
        await editor.retryDraft()
        try await checkNewBase(lab, editor)
    }
}

private func checkNewBase(_ lab: Lab, _ editor: TextEditor) async throws {
    let state = await editor.state
    #expect(state.prompt == nil)
    #expect(state.draftError == nil)
    #expect(state.status == .changed && state.durable && state.canSave)
    #expect(state.text == "later")
    #expect(try await lab.draft()?.edit.base == version("sent\n", 2))
    #expect(try await lab.draft()?.edit.text == "later")
    await editor.save()
    #expect(await lab.machine.saves.map(\.edit.text) == ["sent", "later"])
    #expect(await lab.machine.saves.last?.edit.base == version("sent\n", 2))
}

@Test func autosaveBeforeResponse() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    let prepare = Gate(), response = Gate()
    await lab.machine.saving(gate: prepare, response: response)
    await editor.type("sent")
    async let saving: Void = editor.save()
    await prepare.wait()
    await editor.type("first update")
    await lab.clock.advance(1000)
    await prepare.resume()
    await response.wait()
    await editor.type("later")
    await lab.clock.advance(1000)
    #expect(try await lab.draft()?.edit.text == "later")
    #expect(try await lab.draft()?.edit.base == version("sent\n", 2))
    #expect(await editor.edit?.base == version("sent\n", 2))
    await response.resume()
    await saving
    try await checkNewBase(lab, editor)
}

@Test func autosaveBeforeVerificationRead() async throws {
    let lab = try await Lab()
    let editor = try await uncertain(lab)
    await editor.type("first update")
    await editor.inactive()
    // A later read fills in seconds. The tick must already have the right
    // hash, then the new metadata must advance the revision again.
    try await verify(lab, seconds: nil)
    await editor.type("later")
    await lab.clock.advance(1000)
    #expect(try await lab.draft()?.edit.base.sha256 == version("sent\n", 2).sha256)
    let revision = try #require(try await lab.draft()?.edit.revision)
    await editor.retryDraft()
    #expect(try await lab.draft()?.edit.revision ?? 0 > revision)
    try await checkNewBase(lab, editor)
}

@Test func verifiedAgainstThirdContent() async throws {
    let lab = try await Lab()
    let editor = try await uncertain(lab)
    await editor.type("later")
    await editor.inactive()
    try await verify(lab)
    await lab.machine.reading(Data("third\n".utf8), tag: 3)
    await editor.retryDraft()
    #expect(await editor.state.prompt == .conflict)
    #expect(await editor.state.text == "later")
    #expect(try await lab.draft()?.edit.base == version("sent\n", 2))
    await editor.dismiss()
    await editor.save()
    #expect(await lab.machine.saves.count == 1)
    await lab.machine.reading(Data("sent\n".utf8), tag: 2, seconds: 99)
    await editor.retryDraft()
    #expect(await editor.state.prompt == nil)
    await editor.save()
    #expect(await lab.machine.saves.count == 2)
}

// The journal still holds an older revision when the publication is confirmed.
@Test func newerInputAgainstThirdContent() async throws {
    let lab = try await Lab()
    let editor = try await uncertain(lab)
    await editor.type("first")
    await editor.inactive()
    try await verify(lab)
    await editor.type("later")
    await lab.machine.reading(Data("third\n".utf8), tag: 3)
    await editor.retryDraft()
    #expect(await editor.state.prompt == .conflict)
    #expect(try await lab.draft()?.edit.text == "later")
    #expect(try await lab.draft()?.edit.base == version("sent\n", 2))
}

@Test func notSentKeepsBase() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.dropped)
    await editor.save()
    await lab.machine.reading(Data("original\n".utf8), seconds: 9)
    await editor.retryDraft()
    #expect(await editor.state.prompt == nil)
    #expect(await editor.state.status == .changed)
    #expect(await editor.state.canSave)
    let original = version("original\n")
    let updated = Version(size: original.size, seconds: 9, sha256: original.sha256)
    #expect(try await lab.draft()?.edit.base == updated)
    await lab.machine.saving()
    await editor.save()
    #expect(await lab.machine.saves.count == 2)
    #expect(await lab.machine.saves.last?.edit.base == updated)
}

@Test func verificationSurvivesReadFailure() async throws {
    let lab = try await Lab()
    let editor = try await uncertain(lab)
    try await verify(lab)
    await editor.type("later")
    await lab.machine.reading(Data(), error: .dropped)
    await editor.retryDraft()
    #expect(await editor.state.readError == .dropped)
    #expect(await editor.state.durable)
    #expect(await !editor.state.canSave)
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    await editor.retryDraft()
    try await checkNewBase(lab, editor)
}

// A refusal leaves the old base in Drafts. Only the retained attempt shows that
// the Machine holds the bytes this newer edit continues.
private func refusedWithSentBytes(_ lab: Lab, drops: Int) async throws {
    let editor = try await uncertain(lab)
    let ref = try #require(try await lab.visit.inventory().pending.first)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .rejected))
    await lab.machine.saving()
    await editor.type("later")
    await lab.machine.reading(Data(), error: .dropped)
    for _ in 0..<drops {
        await editor.retryDraft()
        #expect(await editor.state.readError == .dropped)
        #expect(await !editor.state.abandonedVerification)
        #expect(try await lab.draft()?.edit.base == version("original\n"))
    }
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    await editor.retryDraft()
    try await checkNewBase(lab, editor)
}

@Test func sentBytesOnMachineSettleRefusal() async throws {
    try await refusedWithSentBytes(Lab(), drops: 0)
}

@Test func repeatedDropsKeepAttempt() async throws {
    try await refusedWithSentBytes(Lab(), drops: 2)
}

@Test func refusalWithSameLengthThirdParty() async throws {
    let lab = try await Lab()
    let editor = try await uncertain(lab)
    let ref = try #require(try await lab.visit.inventory().pending.first)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .rejected))
    await lab.machine.saving()
    await editor.type("later")
    await lab.machine.reading(Data("peer\n".utf8), tag: 3)
    await editor.retryDraft()
    #expect(await editor.state.prompt == .conflict)
    #expect(try await lab.draft()?.edit.base == version("original\n"))
    await editor.save()
    #expect(await lab.machine.saves.count == 1)
}

@Test func sizeOrHashConflict() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("local")
    for (bytes, tag) in [("longer content\n", UInt8(1)), ("replaced\n", UInt8(3))] {
        await lab.machine.reading(Data(bytes.utf8), tag: tag)
        await editor.retryDraft()
        #expect(await editor.state.prompt == .conflict)
        await editor.dismiss()
        await editor.save()
        #expect(await lab.machine.saves.isEmpty)
        #expect(try await lab.draft()?.edit.text == "local")
    }
    await lab.machine.reading(Data("original\n".utf8), seconds: 101)
    await editor.retryDraft()
    #expect(await editor.state.prompt == nil)
    await editor.save()
    #expect(await lab.machine.saves.count == 1)
}

@Test func laterEditMatchesPreviousMachine() async throws {
    for during in [true, false] {
        let lab = try await Lab()
        let editor = try await uncertain(lab)
        if !during {
            await editor.type("original")
            await editor.inactive()
        }
        try await verify(lab)
        let gate = Gate()
        await lab.machine.reading(Data("sent\n".utf8), tag: 2, gate: gate)
        async let retry: Void = editor.retryDraft()
        await gate.wait()
        if during { await editor.type("original") }
        await editor.inactive()
        #expect(try await lab.draft()?.edit.text == "original")
        await gate.resume()
        await retry
        let state = await editor.state
        #expect(state.text == "original" && state.durable && state.canSave)
        #expect(try await lab.draft()?.edit.base == version("sent\n", 2))
    }
}

// Unlike laterEditMatchesPreviousMachine, no failed save marks this visit.
@Test func reopenedUndoWaitsForComparison() async throws {
    let lab = try await Lab()
    let first = try await uncertain(lab)
    await first.type("later")
    await first.endVisit()
    let editor = try await lab.open()
    try #require(await editor.state.pending.count == 1)
    try await verify(lab)
    await lab.machine.reading(Data(), error: .dropped)
    await editor.retryDraft()
    try #require(await editor.state.needsDraftRetry)
    try #require(await editor.state.saveError == nil)
    await editor.type("original")
    await editor.inactive()
    #expect(await editor.state.durable)
    #expect(try await lab.draft()?.edit.text == "original")
}
