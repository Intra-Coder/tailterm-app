import Drafts
import Editor
import Foundation
import Testing

@Test func modesAndFocus() async throws {
    let lab = try await Lab()
    let scene = UUID()
    let file = Data("/readme.MD".utf8)
    let gate = Gate()
    await lab.machine.reading(Data("heading".utf8), gate: gate)
    async let opening = lab.open(file, target: path, scene: scene)
    await gate.wait()
    let second = EditorVisit(scope: lab.scope, drafts: lab.store, reader: lab.machine, saver: lab.machine)
    for (name, target) in [(file, other), (alias, path), (path, path)] {
        let claim = await second.open(path: name, destination: target, listedSize: nil, scene: UUID())
        guard case .focus(scene) = claim else { Issue.record("Duplicate editor"); continue }
    }
    await gate.resume()
    let md = try await opening
    #expect(await lab.machine.reads == [file])
    #expect(await md.state.previewing)
    await md.type("ignored")
    #expect(await md.state.text == "heading")
    await md.togglePreview()
    await md.type("edited")
    await md.togglePreview()
    #expect(await md.state.text == "edited")
    #expect(await md.state.previewing)
    await md.endVisit()
    let plain = try await lab.open()
    await plain.togglePreview()
    #expect(await !plain.state.previewing)
    #expect(await plain.state.text == "heading")
}

@Test func sizeAtEveryStep() async throws {
    let lab = try await Lab()
    let large: UInt64 = 1_048_577
    for name in [path, alias] {
        let result = await lab.visit.open(path: name, destination: path, listedSize: large, scene: UUID())
        guard case .refused(.tooLarge(large)) = result else { Issue.record("Ignored listing"); continue }
    }
    #expect(await lab.machine.reads.isEmpty)
    await lab.machine.reading(Data(), size: large)
    let handle = try await lab.open()
    #expect(await handle.state.readError == .tooLarge(large))
    #expect(await lab.machine.blocks == 0)
    await handle.requestClose()
    await lab.machine.reading(Data(repeating: 65, count: 1_048_576), size: large - 1)
    let exact = try await lab.open(size: large - 1)
    #expect(await exact.state.text?.utf8.count == 1_048_576)
    await exact.requestClose()
    await lab.machine.reading(Data(repeating: 65, count: 1_114_112), size: 2)
    let grown = try await lab.open(size: 1)
    #expect(await grown.state.readError == .tooLarge(1_081_344))
    #expect(await lab.machine.blocks == 33)
}

@Test func retrySameBytes() async throws {
    for error in [ReadFailure.missing, .dropped, .failed, .permission, .invalidUTF8, .identityMismatch] {
        let lab = try await Lab()
        let raw = Data([47, 255]) + path
        await lab.machine.reading(Data([0xc0, 0x80]), error: error == .invalidUTF8 ? nil : error)
        let editor = try await lab.open(raw)
        #expect(await editor.state.readError == error)
        #expect(await editor.state.text == nil)
        #expect(await !editor.state.canSave)
        await lab.machine.reading(Data("🙂".utf8))
        await editor.retryRead()
        if [.missing, .dropped, .failed].contains(error) {
            #expect(await lab.machine.reads == [raw, raw])
            #expect(await editor.state.text == "🙂")
        } else {
            #expect(await lab.machine.reads == [raw])
        }
    }
}

@Test func pasteUsesOnlyInsertedRange() async throws {
    for (before, range, inserted, after) in [
        ("A\r\r\nB\r\n", 1..<1, "\r\nX", "A\r\nX\r\r\nB\r\n"),
        ("A\rB\nC\n", 1..<1, "\r\nX", "A\nX\rB\nC\n"),
        ("🙂\rB\nC", 3..<4, "\nX\r\r\nY", "🙂\r\nX\r\nY\nC"),
        ("keep\r\r\nreplace\r\nend\r\n", 6..<13, "new\r\nlines", "keep\r\r\nnew\r\nlines\r\nend\r\n")
    ] {
        let lab = try await Lab()
        await lab.machine.reading(Data(before.utf8))
        let editor = try await lab.open()
        await editor.replace(range, with: inserted)
        await editor.save()
        #expect(await lab.machine.content == Data(after.utf8))
    }
}
