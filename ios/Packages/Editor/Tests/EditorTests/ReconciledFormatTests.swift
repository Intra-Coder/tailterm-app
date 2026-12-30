@testable import Drafts
import Editor
import Foundation
import Testing

private func compareFormat(_ lab: Lab, abandon: Bool, remote: String) async throws -> TextEditor {
    let editor = try await lab.open()
    await editor.type(abandon ? "one\ntwo" : "sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    if !abandon {
        await editor.type("one\ntwo")
        await editor.inactive()
    }
    let pending = try #require(await editor.state.pending.first)
    let result: SaveEvidence.Result = abandon ? .rejected : .published(version("sent\n", 2))
    try await lab.store.finishSave(pending, evidence: SaveEvidence(attempt: pending, result: result))
    await lab.machine.reading(Data(remote.utf8), tag: 4)
    await editor.retryDraft(abandoningVerification: abandon)
    return editor
}

@Test func reconciledFormat() async throws {
    for abandon in [true, false] {
        for (remote, expected) in [("one\r\ntwo\r\n", "one\r\nnew\r\n"), ("one\ntwo", "one\nnew")] {
            let lab = try await Lab()
            let editor = try await compareFormat(lab, abandon: abandon, remote: remote)
            #expect(await editor.state.status == .clean)
            #expect(await editor.state.prompt == nil)
            await editor.replace(4..<7, with: "new")
            await lab.machine.saving(publishAs: 5)
            await editor.save()
            #expect(await editor.state.status == .saved)
            #expect(await lab.machine.saves.count == 2)
            let sent = try #require(await lab.machine.saves.last?.edit)
            #expect(sent.base == version(remote, 4))
            #expect(Array(sent.fileBytes) == Array(expected.utf8), "abandon = \(abandon)")
        }
    }
}

@Test func divergentFormatStaysLocal() async throws {
    for abandon in [true, false] {
        let lab = try await Lab()
        let editor = try await compareFormat(lab, abandon: abandon, remote: "third\r\nchange")
        #expect(await editor.state.prompt == .conflict)
        await editor.dismiss()
        await editor.save()
        #expect(await editor.state.prompt == .conflict)
        #expect(await lab.machine.saves.count == 1)
        #expect(await editor.state.text == "one\ntwo")
        let local = try #require(try await lab.draft()?.edit)
        #expect(local.fileBytes == Data("one\ntwo\n".utf8))
        #expect(local.base == (abandon ? version("original\n") : version("sent\n", 2)))
    }
}
