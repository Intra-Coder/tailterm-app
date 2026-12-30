import FileBrowser
import FileListing
import Foundation
import Preview
import Testing

/// One remote file whose metadata the test controls. Each read makes a new copy.
private actor Remote: PreviewDownloads {
    var size: UInt64? = 10
    var modified: Date? = Date(timeIntervalSince1970: 100)
    var stats = 0
    var reads = 0
    var hold = false

    func stat(_ path: RemotePath) async throws(FileError) -> Entry? {
        stats += 1
        let name = Array(path.bytes.split(separator: 47).last ?? [])
        return Entry(name: name, kind: .file, size: size, modifiedAt: modified)
    }

    func preview(_ path: RemotePath, limit: UInt64,
                 accept: @escaping @Sendable (UInt64) async -> Bool) async throws(ImageFailure) -> URL {
        reads += 1
        let copy = URL(string: "file:///copy-\(reads).png")!
        while hold && !Task.isCancelled { await Task.yield() }
        guard await accept(1) else { throw .dropped }
        return copy
    }

    func set(size: UInt64?, modified: Date?) { self.size = size; self.modified = modified }
    func hold(_ value: Bool) { hold = value }
    func clear() async -> Bool { false }
}

private func ready(_ session: MarkdownPreview, _ image: PreviewImage) async throws -> URL {
    var file: URL?
    try await until {
        if case .ready(let url) = await session.state.image(image) { file = url }
        return file != nil
    }
    return try #require(file)
}

@Test func waitingImageReturns() async throws {
    let source = Remote()
    await source.hold(true)
    let session = MarkdownPreview(at: markdown, downloads: source)
    let text = (0..<5).map { "![](\($0).png)" }.joined(separator: " ")
    let doc = try await show(session, text)
    for image in doc.images { await session.request(image) }
    try await until { await source.reads == 4 }
    #expect(await session.state.image(doc.images[4]) == .queued)
    await session.leave()
    await source.hold(false)
    let again = try await show(session, text)
    #expect(await session.state.image(again.images[4]) == .idle)
    await session.request(again.images[4])
    _ = try await ready(session, again.images[4])
}

@Test func deletedPositions() throws {
    let deleted = "# dois\n\n# três\n\n"
    let before = "# um\n\n\(deleted)# quatro"
    let start = "# um\n\n".utf16.count
    let range = start..<start + deleted.utf16.count
    let inside = try #require(before.range(of: "três")?.lowerBound.utf16Offset(in: before))
    for (text, path) in [("", [1]), ("# novo\n\n", [1])] {
        let doc = try #require(PreviewDocument.parse("# um\n\n\(text)# quatro", at: markdown).document)
        for previous in [start, inside, range.upperBound - 1] {
            #expect(doc.anchor(at: previous, afterReplacing: range, with: text)?.path == path)
        }
    }
}

@Test func undecodableSameFile() async throws {
    let source = Remote()
    let session = MarkdownPreview(at: markdown, downloads: source, clock: .immediate)
    var image = try await show(session, "![](a.png)").images[0]
    await session.request(image)
    await session.undecodable(image, file: try await ready(session, image))
    for edit in 1...20 {
        image = try await show(session, "\(edit) ![](a.png)").images[0]
        await session.request(image)
        try await until { await source.stats == edit + 1 }
        try await until { await session.state.image(image) == .unavailable(.undecodable) }
    }
    #expect(await source.stats == 21)
    #expect(await source.reads == 1)

    // Only the size changes, then only the date, then a Machine that stops reporting either.
    let day = Date(timeIntervalSince1970: 100)
    let versions: [(UInt64?, Date?)] = [(11, day), (11, day + 1), (nil, nil)]
    for (index, (size, modified)) in versions.enumerated() {
        await source.set(size: size, modified: modified)
        image = try await show(session, "troca \(index) ![](a.png)").images[0]
        await session.request(image)
        await session.undecodable(image, file: try await ready(session, image))
        #expect(await source.reads == index + 2)
    }
    image = try await show(session, "sem dados ![](a.png)").images[0]
    await session.request(image)
    try await until { await source.stats == 25 }
    try await until { await session.state.image(image) == .unavailable(.undecodable) }
    #expect(await source.reads == 4)

    await session.leave()
    image = try await show(session, "![](a.png)").images[0]
    await session.request(image)
    _ = try await ready(session, image)
    #expect(await source.reads == 5)
}

@Test func readyIsNotCheckedAgain() async throws {
    let source = Remote()
    let session = MarkdownPreview(at: markdown, downloads: source, clock: .immediate)
    var image = try await show(session, "![](a.png)").images[0]
    await session.request(image)
    let first = try await ready(session, image)
    await source.set(size: 11, modified: Date(timeIntervalSince1970: 200))
    for event in ["edit", "reconnect", "reopen", "reinsert"] {
        switch event {
        case "reconnect": await session.reconnect()
        case "reopen": await session.leave()
        case "reinsert": _ = try await show(session, "sem imagem")
        default: break
        }
        image = try await show(session, "\(event) ![](a.png)").images[0]
        await session.request(image)
        #expect(await session.state.image(image) == .ready(first), "\(event)")
    }
    #expect(await source.stats == 1)

    // The adapter erased the copy, so the screen fails to read it and reports that.
    await session.undecodable(image, file: first)
    #expect(await session.state.image(image) == .unavailable(.undecodable))
    await session.close()

    let reopened = MarkdownPreview(at: markdown, downloads: source, clock: .immediate)
    image = try await show(reopened, "![](a.png)").images[0]
    await reopened.request(image)
    #expect(try await ready(reopened, image) != first)
    #expect(await source.reads == 2)
}

@Test func undecodableAfterRemoval() async throws {
    let source = Remote()
    let session = MarkdownPreview(at: markdown, downloads: source, clock: .immediate)
    let old = try await show(session, "![](a.png)").images[0]
    await session.request(old)
    let first = try await ready(session, old)
    _ = try await show(session, "sem imagem")
    await session.undecodable(old, file: first)
    let again = try await show(session, "![](a.png)").images[0]
    #expect(await session.state.image(again) == .idle)
    #expect(await !session.state.recheckedByEdit(again))
    await session.request(again)
    try await until { await source.stats == 2 }
    #expect(try await ready(session, again) != first)
}

@Test func undecodableReports() async throws {
    let source = Remote()
    let gate = ParseGate()
    let session = MarkdownPreview(at: markdown, downloads: source, analyze: gate.analyze)
    let old = try await show(session, "![](a.png) ![](b.png)").images
    for image in old { await session.request(image) }
    let first = try await ready(session, old[0]), second = try await ready(session, old[1])

    // The occurrence comes from a discarded version and the analysis is pending.
    _ = try await show(session, "novo ![](a.png) ![](b.png)")
    await session.edit("hold ![](a.png) ![](b.png)")
    try await until { await gate.waiting }
    #expect(await session.state.phase == .preparing)
    await session.undecodable(old[0], file: second)
    #expect(await session.state.image(old[0]) == .ready(first))
    await session.undecodable(old[0], file: first)
    #expect(await session.state.image(old[0]) == .unavailable(.undecodable))
    await gate.release()
    await session.settled()

    // A report that arrives after leaving still lets the reopening try again.
    await session.leave()
    await session.undecodable(old[1], file: second)
    let again = try await show(session, "![](b.png)").images[0]
    #expect(await session.state.image(again) == .idle)
    await session.request(again)
    #expect(try await ready(session, again) != second)
}

@Test func codeLinePositions() throws {
    // A CR line followed by a blank LF line, which must not read as one CRLF.
    let mixed = "    a\r    \n    b\r\n    c"
    let doc = try #require(PreviewDocument.parse(mixed, at: markdown).document)
    let code = try #require(doc.blocks.first?.code)
    #expect(code.lines.map(String.init) == ["a", "", "b", "c"])
    #expect(code.copy() == "a\r\nb\r\nc")
    for (line, start) in [0, 6, 11, 18].enumerated() {
        #expect(doc.position(of: .init(path: [0], codeLine: line)) == start)
        #expect(doc.anchor(at: start) == .init(path: [0], codeLine: line))
    }

    for (text, path) in [("```", [0]), ("```\n```\n\nfim", [0]), ("> ```\n\nfim", [0, 0]), ("um\n\n```\n```\nfim", [1])] {
        let doc = try #require(PreviewDocument.parse(text, at: markdown).document)
        let block = path.dropFirst().reduce(doc.blocks[path[0]]) { $0.children[$1] }
        #expect(block.code?.lines == [""])
        #expect(block.code?.copy() == "")
        let anchor = PreviewDocument.Anchor(path: path, codeLine: 0)
        let start = try #require(doc.position(of: anchor))
        #expect(start == block.source.lowerBound)
        #expect(doc.anchor(at: start) == anchor)
    }
}
