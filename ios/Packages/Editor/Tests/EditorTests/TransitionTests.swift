@testable import Drafts
@testable import Editor
import Foundation
import Testing

private func uncertainEdit(_ lab: Lab) async throws -> TextEditor {
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    try #require(await editor.state.pending.count == 1)
    return editor
}

private func settle(_ lab: Lab, published: Bool = true) async throws {
    let ref = try #require(try await lab.visit.inventory().pending.first)
    let result: SaveEvidence.Result = published ? .published(version("sent\n", 2)) : .rejected
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: result))
}

enum Restoration: CaseIterable { case discard, reload }

func restoreSequence(_ action: Restoration, restart: Bool, changeAgain: Bool) async throws {
    let lab = try await Lab()
    let first = try await uncertainEdit(lab)
    await first.type("later")
    await lab.clock.advance(1000)
    await first.endVisit()
    await lab.machine.reading(Data("third\n".utf8), tag: 4)
    let editor = try await lab.open()
    if action == .reload {
        await editor.retryDraft()
        try #require(await editor.state.prompt == .conflict)
    }
    try await settle(lab)
    await lab.machine.reading(Data(), error: .dropped)
    await editor.retryDraft()
    try #require(await editor.state.needsDraftRetry)
    await lab.machine.reading(Data("third\n".utf8), tag: 4)
    switch action {
    case .discard:
        await editor.requestDiscardRecovered()
        await editor.confirmDiscardRecovered()
    case .reload: await editor.reload()
    }
    #expect(await !editor.state.needsDraftRetry)
    #expect(await editor.state.status == .clean)
    #expect(await editor.state.text == "third")
    await editor.inactive()
    #expect(try await lab.draft() == nil)
    var current = editor
    var app = lab
    if restart {
        await editor.endVisit()
        #expect(try await lab.draft() == nil)
        app = lab.restart()
        await app.machine.reading(Data("third\n".utf8), tag: 4)
        current = try await app.open()
        #expect(await !current.state.recovered)
    }
    await current.type("next")
    await app.clock.advance(1000)
    #expect(try await app.draft()?.edit.base == version("third\n", 4))
    if changeAgain {
        await app.machine.reading(Data("sent\n".utf8), tag: 2)
        await current.retryDraft()
    }
    try await expectPublication(app, current, expected: version("third\n", 4), conflict: changeAgain)
}

@Test func discardEndsVerification() async throws {
    try await restoreSequence(.discard, restart: false, changeAgain: true)
}

@Test func reloadEndsVerification() async throws {
    try await restoreSequence(.reload, restart: false, changeAgain: true)
}

private func expectPublication(_ lab: Lab, _ editor: TextEditor, expected: Version, conflict: Bool) async throws {
    let count = await lab.machine.saves.count
    await lab.machine.saving(publishAs: 5)
    await editor.save()
    #expect(await editor.state.text == "next")
    if conflict {
        #expect(await editor.state.prompt == .conflict)
        #expect(await lab.machine.saves.count == count)
        #expect(try await lab.draft()?.edit.base == expected)
        #expect(try await lab.draft()?.edit.text == "next")
    } else {
        #expect(await lab.machine.saves.count == count + 1)
        #expect(await lab.machine.saves.last?.edit.base == expected)
        #expect(await lab.machine.saves.last?.edit.text == "next")
        #expect(await lab.machine.content == Data("next\n".utf8))
        #expect(await editor.state.status == .saved)
        #expect(try await lab.draft() == nil)
    }
}

enum TickInterval: CaseIterable { case beforeSettlement, beforeRetry, duringRetry, afterFailure }

func journalSequence(_ tick: TickInterval, restart: Bool, restored: Bool, published: Bool) async throws {
    let lab = try await Lab()
    let editor = try await uncertainEdit(lab)
    await editor.type("later")
    await lab.clock.advance(1000)
    let expected = published ? version("sent\n", 2) : version("original\n")
    func write() async throws {
        await editor.type("next")
        await lab.clock.advance(1000)
        #expect(try await lab.draft()?.edit.text == "next")
    }
    if tick == .beforeSettlement { try await write() }
    try await settle(lab, published: published)
    if tick == .beforeRetry {
        try await write()
        #expect(await editor.edit?.base == expected)
    }
    #expect(try await lab.draft()?.edit.base == expected)
    let gate = Gate()
    await lab.machine.reading(Data(), error: .dropped, gate: gate)
    async let reading: Void = editor.retryDraft()
    await gate.wait()
    if tick == .duringRetry { try await write() }
    await gate.resume()
    await reading
    if tick == .afterFailure { try await write() }
    #expect(await !editor.state.canSave)
    #expect(try await lab.draft()?.edit.base == expected)
    #expect(try await lab.draft()?.edit.text == "next")
    if restart { await editor.endVisit() }
    let app = restart ? lab.restart() : lab
    if restored || !published {
        await app.machine.reading(Data("original\n".utf8))
    } else {
        await app.machine.reading(Data("sent\n".utf8), tag: 2)
    }
    let current = restart ? try await app.open() : editor
    if !restart { await current.retryDraft() }
    try await expectPublication(app, current, expected: expected, conflict: published && restored)
}

@Test func journalKeepsSettledBase() async throws {
    for restart in [true, false] {
        for restored in [false, true] {
            try await journalSequence(.beforeRetry, restart: restart, restored: restored, published: true)
        }
    }
}

func cleanAbandonSequence(throughAlias: Bool, drop: Bool) async throws {
    let lab = try await Lab()
    if throughAlias {
        let other = try await lab.open(alias, target: path)
        await other.type("sent")
        await lab.machine.saving(.unknown)
        await other.save()
        await other.endVisit()
    }
    let editor = try await lab.open()
    if drop {
        await lab.machine.reading(Data(), error: .dropped)
        await editor.retryDraft(abandoningVerification: true)
        #expect(await editor.state.needsDraftRetry)
        #expect(try await lab.draft() == nil)
    }
    // A changed Machine while abandoning an unrelated verification must
    // refresh the untouched buffer, never resurrect its previous snapshot.
    await lab.machine.reading(Data("third\n".utf8), tag: 4)
    await editor.retryDraft(abandoningVerification: !drop)
    #expect(await editor.state.status == .clean)
    #expect(await editor.state.text == "third")
    #expect(await !editor.state.canSave)
    await editor.inactive()
    #expect(try await lab.draft() == nil)
    await lab.machine.reading(Data(), error: .dropped)
    await editor.retryDraft(abandoningVerification: true)
    await editor.requestClose()
    #expect(await editor.state.closed)
    #expect(try await lab.draft() == nil)
    #expect(try await lab.visit.inventory().pending.count == (throughAlias ? 1 : 0))
}

@Test func cleanAbandonHasNoDraft() async throws {
    for throughAlias in [false, true] {
        try await cleanAbandonSequence(throughAlias: throughAlias, drop: true)
    }
}

@Test func abandonmentWaitsForInventory() async throws {
    let lab = try await Lab()
    let editor = try await uncertainEdit(lab)
    await editor.retryDraft(abandoningVerification: true)
    #expect(await editor.state.needsDraftRetry)
    #expect(await editor.state.pending.count == 1)
    #expect(await !editor.state.canSave)
    try await settle(lab, published: false)
    await editor.retryDraft()
    #expect(await !editor.state.needsDraftRetry)
    #expect(await editor.state.canSave)
}

@Test func abandonmentDropsRetainedHash() async throws {
    let lab = try await Lab()
    let editor = try await uncertainEdit(lab)
    await editor.type("later")
    await editor.retryDraft()
    try #require(await editor.state.needsDraftRetry)
    try await settle(lab, published: false)
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    await editor.retryDraft(abandoningVerification: true)
    #expect(await editor.state.prompt == .conflict)
    #expect(try await lab.draft()?.edit.base == version("original\n"))
    await editor.save()
    #expect(await lab.machine.saves.count == 1)
}

// Admission prevents a pending verification from starting a save. Inject the
// old reference after admission to test the success postcondition separately.
private extension TextEditor {
    func retainForTest(_ attempt: PendingRef) {
        verification = attempt
        view.needsDraftRetry = true
    }
}

@Test func successClearsPriorVerification() async throws {
    let lab = try await Lab()
    let editor = try await uncertainEdit(lab)
    let previous = try #require(await editor.state.pending.first)
    try await settle(lab, published: false)
    await editor.retryDraft()
    await editor.type("new")
    let response = Gate()
    await lab.machine.saving(response: response, publishAs: 3)
    async let saving: Void = editor.save()
    await response.wait()
    await editor.retainForTest(previous)
    await response.resume()
    await saving
    #expect(await editor.verification == nil)
    #expect(await !editor.state.needsDraftRetry)
    #expect(try await lab.draft() == nil)
    await editor.type("next")
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    await editor.retryDraft()
    try await expectPublication(lab, editor, expected: version("new\n", 3), conflict: true)
}
