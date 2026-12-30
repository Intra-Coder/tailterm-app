import Preview
import Testing
import Foundation
import FileBrowser
import FileListing
import Synchronization

private let local = URL(string: "file:///preview.png")!

private actor Downloads: PreviewDownloads {
    var started: [RemotePath] = []
    var checked: [RemotePath] = []
    var active = 0, peak = 0, cancelled = 0, clears = 0
    var sizes: [UInt64]
    var wait: Bool
    var failure: ImageFailure?
    var url: URL
    var accepted = 0
    var limit: UInt64 = 0
    var previous: (@Sendable (UInt64) async -> Bool)?

    init(_ sizes: [UInt64] = [1], wait: Bool = false, failure: ImageFailure? = nil, url: URL = local) {
        self.sizes = sizes
        self.wait = wait
        self.failure = failure
        self.url = url
    }

    func stat(_ path: RemotePath) async throws(FileError) -> Entry? {
        checked.append(path)
        let name = Array(path.bytes.split(separator: 47).last ?? [])
        switch String(decoding: name, as: UTF8.self) {
        case "missing.png": throw .missing
        case "folder.png": return Entry(name: name, kind: .folder)
        case "big.png": return Entry(name: name, kind: .file, size: (64 << 20) + 1)
        case "other.png": return Entry(name: Array("other.pdf".utf8), kind: .file)
        case "zero.png": return Entry(name: name, kind: .file, size: 0)
        default: return Entry(name: name, kind: .file, size: 2)
        }
    }

    func preview(_ path: RemotePath, limit: UInt64,
                 accept: @escaping @Sendable (UInt64) async -> Bool) async throws(ImageFailure) -> URL {
        active += 1
        defer { active -= 1 }
        peak = max(active, peak)
        started.append(path)
        self.limit = limit
        previous = accept
        if let failure { throw failure }
        for size in sizes {
            guard await accept(size) else { throw .tooLarge }
            accepted += 1
        }
        while wait && !Task.isCancelled { await Task.yield() }
        if Task.isCancelled { cancelled += 1 }
        return url // Even a late completion must not recreate a cancelled image.
    }

    func release() { wait = false; failure = nil }
    func clear() async -> Bool { clears += 1; return true }
}

private func eventually(_ condition: () async -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(4)
    while !(await condition()) && ContinuousClock.now < end { await Task.yield() }
    try #require(await condition())
}

private func open(_ text: String, _ downloads: Downloads = Downloads()) async throws -> (MarkdownPreview, PreviewDocument) {
    let session = MarkdownPreview(at: markdown, downloads: downloads)
    await session.edit(text)
    await session.settled()
    let state = await session.state
    return (session, try #require(state.document))
}

@Test func latestDraft() async throws {
    let observed = Mutex<[String]>([])
    let session = MarkdownPreview(at: markdown, downloads: Downloads()) { state in
        if state.outdated, let old = state.document?.blocks.first?.plainText {
            observed.withLock { $0.append(old) }
        }
    }
    await session.edit("# salvo")
    await session.settled()
    await session.edit(String(repeating: "[a](s:x) ", count: 100_000))
    await session.edit("# rascunho")
    await session.settled()
    let state = await session.state
    #expect(state.phase == .ready)
    #expect(state.document?.blocks.first?.plainText == "rascunho")
    #expect(observed.withLock { $0.first } == "salvo")
    await session.edit("[ref]: s:x")
    await session.settled()
    #expect(await session.state.phase == .empty)
    await session.edit(String(repeating: "a", count: (1 << 20) + 1))
    await session.settled()
    #expect(await session.state.phase == .overLimit)
}

@Test func reviewDestinations() async throws {
    let vectors = [
        (#"[x](https\://banco.com@outro.com/a%20b&amp;amp;)"#, "https://banco.com@outro.com/a%20b&amp;"),
        (#"[x](https&#58;//a.test/\&amp;&#x26;&#X26;&#38;&bogus;)"#, "https://a.test/&amp;&&&&bogus;"),
        (#"[x](ssh://a/\(x\)\\)"#, "ssh://a/(x)\\"),
        (#"<https://a.test/a\_b&amp;c>"#, "https://a.test/a\\_b&c"),
        ("[x][id]\n\n[id]: x-notes+v1.2:item", "x-notes+v1.2:item"),
        ("[x](<https://a.test/a b>)", "https://a.test/a b"),
        ("[x](https://a.test/&#37;41&#0;)", "https://a.test/%41�"),
        ("<a@example.com>", "mailto:a@example.com"),
        ("https://example.com/a", "https://example.com/a"),
        ("[![alt](bad.svg)](tel:+55)", "tel:+55"),
    ]
    for (text, exact) in vectors {
        let (session, doc) = try await open(text)
        let run = try #require(doc.blocks.first?.runs.first)
        await session.tap(run.image?.link ?? run.link)
        let state = await session.state
        let request = try #require(state.review)
        #expect(request.exact == exact)
        if exact.contains("banco.com") { #expect(request.site == "outro.com") }
        #expect(await session.dismiss(request.id, confirmed: true) == exact)
        #expect(await session.dismiss(request.id, confirmed: true) == nil)
    }
}

@Test func honestReview() async throws {
    let address = "https://аpple.com/a\u{202E}b\u{00A0}c\u{E0001}"
    let (session, doc) = try await open("[texto](\(address)&#10;)")
    let link = try #require(doc.blocks.first?.runs.first?.link)
    await session.tap(link)
    let state = await session.state
    let review = try #require(state.review)
    #expect(review.exact == address + "\n")
    #expect(review.visible == "https://аpple.com/a⟦U+202E⟧b⟦U+00A0⟧c⟦U+E0001⟧⟦U+000A⟧")
    #expect(review.site == "аpple.com")
    #expect(review.asciiSite == "xn--pple-43d.com")
    await session.tap(link)
    #expect(await session.state.review?.id == review.id)
    #expect(await session.dismiss(review.id) == nil)
    await session.tap(link)
    await session.edit("novo")
    #expect(await session.state.review == nil)
    await session.settled()
    await session.tap(link)
    #expect(await session.state.review == nil)
    let (second, other) = try await open("[site](ssh:lab)")
    await second.tap(other.blocks[0].runs[0].link)
    await second.leave()
    #expect(await second.state.review == nil)
}

@Test func inactiveLinks() async throws {
    for text in ["notes/todo.md", "../todo.md", "./a:b", "/etc/hosts", "#a", "?q=1", "", "1http://x",
                 "//example.com", "x:" + String(repeating: "a", count: 8191)] {
        let (session, doc) = try await open("[x](\(text))")
        let link = doc.blocks[0].runs[0].link
        guard case .inactive = link else { Issue.record("must be inactive"); continue }
        await session.tap(link)
        #expect(await session.state.review == nil)
    }
    let (_, doc) = try await open("[x](x:" + String(repeating: "a", count: 8190) + ")")
    guard case .review = doc.blocks[0].runs[0].link else { Issue.record("at limit"); return }
}

@Test func localImagesOnly() async throws {
    let source = Downloads()
    for destination in ["x%ff.png", "x&#0;.png", "x&#xD800;.png", "x&#1114112;.png"] {
        let (_, document) = try await open("![a](\(destination))", source)
        let occurrence = try #require(document.images.first)
        #expect(occurrence.path == nil)
    }
    let (_, literal) = try await open("![](x�.png) ![](x%EF%BF%BD.png)", source)
    #expect(literal.images.compactMap(\.path).map(\.bytes) == Array(repeating: Array("/docs/x�.png".utf8), count: 2))
    let rejected = ["", "%00", "x%00.png", "x\u{0}.png", "x&#0;.png", "//host/x.png",
                    "%2f%2Fhost/x.png", "https://host/x.png", "http%3A//host/x.png",
                    "%68%74%74%70%3A%2F%2Fhost/x.png", "file:/x.png", "data:x.png",
                    "FTP&#58;//host/x.png", "tel%3Ax.png", "%20ssh%3Ax.png", "x.pdf", "x.svg", "x.txt"]
    let (session, doc) = try await open(rejected.map { "![](\($0))" }.joined(separator: " "), source)
    for image in doc.images {
        #expect(image.path == nil)
        #expect(await session.state.image(image) == .unavailable(.refused))
        await session.request(image)
    }
    #expect(await source.checked.isEmpty)
    let valid = ["<my image.png>", "my%20image.png", "../a.jpg", "/a.gif", "café.JPEG", "x%25.webp", "a%.png"]
    let (_, values) = try await open(valid.map { "![](\($0))" }.joined(separator: " "))
    #expect(values.images.compactMap(\.path).map { String(decoding: $0.bytes, as: UTF8.self) } ==
        ["/docs/my image.png", "/docs/my image.png", "/a.jpg", "/a.gif", "/docs/café.JPEG", "/docs/x%.webp", "/docs/a%.png"])
}

@Test func demandAndOccurrences() async throws {
    let source = Downloads()
    let long = String(repeating: "texto ", count: 100)
    let text = "[![**um** &amp; `dois` \(long)](a.png)](ssh:lab) ![outro](./a.png) " +
        (0..<198).map { "![](\($0).png)" }.joined(separator: " ")
    let (session, doc) = try await open(text, source)
    #expect(doc.images.count == 200)
    #expect(await source.checked.isEmpty)
    let first = doc.images[0]
    #expect(first.alt == "um & dois " + long.dropLast())
    #expect(doc.images[1].alt == "outro")
    #expect(doc.images[2].alt == nil)
    #expect(first.path == doc.images[1].path)
    await session.tap(first.link)
    #expect(await session.state.review?.exact == "ssh:lab")
    guard case .none = doc.images[1].link else { Issue.record("unexpected link"); return }
    for image in doc.images.prefix(4) { await session.request(image) }
    try await eventually { await source.started.count == 3 }
    try await eventually { await session.state.image(first) == .ready(local) }
    await session.edit("mudei \(text)")
    await session.settled()
    let state = await session.state
    let again = try #require(state.document?.images.first)
    await session.request(again)
    #expect(await source.started.count == 3)
    #expect(state.image(again) == .ready(local))
    await session.undecodable(again, file: local)
    await session.request(again)
    #expect(await session.state.image(again) == .unavailable(.undecodable))
    #expect(await source.started.count == 3)
    await session.close()
    #expect(await source.clears == 1)
    #expect(await session.state.cleanupWarning)
}

@Test func fourAndCancellation() async throws {
    let source = Downloads([1], wait: true)
    let (session, doc) = try await open((0..<6).map { "![](\($0).png)" }.joined(separator: " "), source)
    for image in doc.images { await session.request(image) }
    try await eventually { await source.active == 4 }
    #expect(await session.state.image(doc.images[4]) == .queued)
    try await eventually { await session.state.image(doc.images[0]) == .loading(received: 1, total: 2) }
    await session.leave()
    try await eventually { await source.cancelled == 4 }
    #expect(await source.peak == 4)
    #expect(await source.started.count == 4)
    #expect(await session.state.image(doc.images[0]) == .idle)
    #expect(await source.previous?(1) == false)
    #expect(await source.clears == 0)
    await session.close()
    #expect(await source.clears == 1)
}

@Test func byteLimitAndProgress() async throws {
    let limit: UInt64 = 64 << 20
    let growing = Downloads([2, limit - 2, 1])
    let (session, doc) = try await open("![a](x.png)", growing)
    let image = doc.images[0]
    await session.request(image)
    try await eventually { await session.state.image(image) == .unavailable(.tooLarge) }
    #expect(await growing.limit == limit)
    #expect(await growing.accepted == 2)
    await session.reconnect()
    await session.request(image)
    try await eventually { await growing.started.count == 2 }
    try await eventually { await session.state.image(image) == .unavailable(.tooLarge) }
    #expect(await growing.accepted == 4)
    let exact = Downloads([limit], wait: true)
    let (other, second) = try await open("![](x.png) ![](zero.png)", exact)
    for value in second.images {
        await other.request(value)
        try await eventually { await other.state.image(value) == .loading(received: limit, total: nil) }
    }
    await exact.release()
    try await eventually { await other.state.image(second.images[0]) == .ready(local) }
}

@Test func refusalAndRecovery() async throws {
    let source = Downloads(failure: .dropped)
    let files = ["folder", "big", "missing", "other", "ok"]
    let (session, doc) = try await open(files.map { "![](\($0).png)" }.joined(separator: " "), source)
    for image in doc.images { await session.request(image) }
    let causes: [ImageFailure] = [.refused, .tooLarge, .missing, .refused, .dropped]
    for (image, cause) in zip(doc.images, causes) {
        try await eventually { await session.state.image(image) == .unavailable(cause) }
        await session.request(image)
    }
    #expect(await source.started.count == 1)
    await source.release()
    await session.reconnect()
    for image in doc.images { await session.request(image) }
    try await eventually { await session.state.image(doc.images[4]) == .ready(local) }
    #expect(await source.started.count == 2)
    #expect(await source.checked.count == 10)
    let remote = Downloads(url: URL(string: "https://example.com/image.png")!)
    let (other, values) = try await open("![](x.png)", remote)
    await other.request(values.images[0])
    try await eventually { await other.state.image(values.images[0]) == .unavailable(.refused) }
}

@Test func initialProgress() async throws {
    let source = Downloads([], wait: true)
    let (session, doc) = try await open("![](zero.png)", source)
    let image = doc.images[0]
    await session.request(image)
    try await eventually { await source.started.count == 1 }
    #expect(await session.state.image(image) == .starting)
    await source.release()
}
