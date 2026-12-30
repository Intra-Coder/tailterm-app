import Editor
import Foundation
import Testing
@testable import Drafts

private func reconcileText(_ lab: Lab, reopen: Bool, drop: Bool, abandon: Bool,
                           remote: String, tag: UInt8) async throws -> TextEditor {
    var editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    if !abandon { await editor.type("later") }
    if reopen {
        await editor.endVisit()
        editor = try await lab.open()
    }
    let pending = try #require(try await lab.visit.inventory().pending.first)
    let result: SaveEvidence.Result = abandon ? .rejected : .published(version("sent\n", 2))
    try await lab.store.finishSave(pending, evidence: SaveEvidence(attempt: pending, result: result))
    if drop {
        await lab.machine.reading(Data(), error: .dropped)
        await editor.retryDraft(abandoningVerification: abandon)
        #expect(await editor.state.needsDraftRetry)
        #expect(await !editor.state.canSave)
        #expect(await lab.machine.saves.count == 1)
    }
    await lab.machine.reading(Data(remote.utf8), tag: tag)
    await editor.retryDraft(abandoningVerification: abandon && !drop)
    return editor
}

private func nextSave(_ lab: Lab, _ editor: TextEditor, expected: Version) async throws {
    let clean = await editor.state
    #expect(clean.status == .clean && !clean.dirty)
    #expect(!clean.needsDraftRetry && clean.prompt == nil)
    #expect(try await lab.draft() == nil)
    await editor.type("next")
    await editor.inactive()
    #expect(try await lab.draft()?.edit.base == expected)
    await lab.machine.saving(publishAs: 5)
    await editor.save()
    #expect(await editor.state.prompt == nil)
    #expect(await lab.machine.saves.map(\.edit.base) == [version("original\n"), expected])
    #expect(await editor.state.status == .saved)
    #expect(try await lab.draft() == nil)
}

@Test func abandonedTextMatchesSent() async throws {
    for reopen in [false, true] {
        for drop in [false, true] {
            let lab = try await Lab()
            let editor = try await reconcileText(lab, reopen: reopen, drop: drop, abandon: true,
                                                 remote: "sent\n", tag: 2)
            try await nextSave(lab, editor, expected: version("sent\n", 2))
        }
    }
}

@Test func thirdMatchesCurrentText() async throws {
    for reopen in [false, true] {
        for drop in [false, true] {
            let lab = try await Lab()
            let editor = try await reconcileText(lab, reopen: reopen, drop: drop, abandon: false,
                                                 remote: "later\n", tag: 4)
            try await nextSave(lab, editor, expected: version("later\n", 4))
        }
    }
}

@Test func differentTextStillConflicts() async throws {
    for abandon in [false, true] {
        let lab = try await Lab()
        let editor = try await reconcileText(lab, reopen: true, drop: true, abandon: abandon,
                                             remote: "third\n", tag: 4)
        #expect(await editor.state.prompt == .conflict)
        await editor.dismiss()
        await editor.save()
        #expect(await editor.state.prompt == .conflict)
        #expect(await lab.machine.saves.count == 1)
        let expected = abandon ? version("original\n") : version("sent\n", 2)
        #expect(try await lab.draft()?.edit.base == expected)
        #expect(await editor.state.text == (abandon ? "sent" : "later"))
    }
}

@Test func reopenAfterCleanReconciliation() async throws {
    let lab = try await Lab()
    let editor = try await reconcileText(lab, reopen: false, drop: true, abandon: true,
                                         remote: "sent\n", tag: 2)
    await editor.type("next")
    await editor.endVisit()
    let restarted = lab.restart()
    await restarted.machine.reading(Data("sent\n".utf8), tag: 2)
    let recovered = try await restarted.open()
    #expect(await recovered.state.text == "next")
    await restarted.machine.saving(publishAs: 5)
    await recovered.save()
    #expect(await recovered.state.prompt == nil)
    #expect(await restarted.machine.saves.map(\.edit.base) == [version("sent\n", 2)])
    #expect(await recovered.state.status == .saved)
}
