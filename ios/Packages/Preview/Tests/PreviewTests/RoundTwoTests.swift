import FileBrowser
import FileListing
import Foundation
@testable import Preview
import Testing
import Synchronization

private let copy = URL(string: "file:///preview-local.png")!

private enum Cause: CaseIterable {
    case io, missing, disconnected, permission, type, large, growth, interrupted, transfer, space, decode

    var expected: ImageFailure {
        switch self {
        case .io, .transfer: .failed
        case .missing: .missing
        case .disconnected, .interrupted: .dropped
        case .permission, .type: .refused
        case .large, .growth: .tooLarge
        case .space: .noSpace
        case .decode: .undecodable
        }
    }
}

/// Hold the first read even after cancellation, just like a slow close on the wire.
private actor Source: PreviewDownloads {
    var stats = 0
    var started: [String] = []
    var cancelled = false
    var active = 0
    var clearedWhileActive = false
    var cleared = false
    var hold: Bool
    let cause: Cause?
    let finishAfterCancel: Bool
    var drop: Bool

    init(hold: Bool = false, cause: Cause? = nil, drop: Bool = false, finishAfterCancel: Bool = false) {
        self.finishAfterCancel = finishAfterCancel
        self.hold = hold
        self.cause = cause
        self.drop = drop
    }

    func stat(_ path: RemotePath) async throws(FileError) -> Entry? {
        stats += 1
        let name = Array(path.bytes.split(separator: 47).last ?? [])
        if stats == 1 {
            switch cause {
            case .io: throw .failed
            case .permission: throw .permission
            case .missing: throw .missing
            case .disconnected: throw .ended(.dropped)
            case .type: return Entry(name: Array("file.pdf".utf8), kind: .file)
            case .large: return Entry(name: name, kind: .file, size: (64 << 20) + 1)
            default: break
            }
        }
        return Entry(name: name, kind: .file)
    }

    func preview(_ path: RemotePath, limit: UInt64,
                 accept: @escaping @Sendable (UInt64) async -> Bool) async throws(ImageFailure) -> URL {
        active += 1
        defer { active -= 1 }
        started.append(String(decoding: path.bytes, as: UTF8.self))
        if started.count == 1 && hold {
            if finishAfterCancel {
                guard await accept(1) else { throw .dropped }
                return await withCheckedContinuation { continuation in
                    lateCopy = continuation
                }
            }
            await withTaskCancellationHandler {
                await withCheckedContinuation { gate = $0 }
            } onCancel: { Task { await self.recordCancellation() } }
        }
        if stats == 1 {
            switch cause {
            case .interrupted: throw .dropped
            case .transfer: throw .failed
            case .space: throw .noSpace
            case .growth: _ = await accept(limit + 1)
            default: break
            }
        }
        if drop { drop = false; throw .dropped }
        guard await accept(1) else { throw .dropped }
        return copy
    }

    private(set) var lateCopy: CheckedContinuation<URL, Never>?
    func finishCopy() {
        lateCopy?.resume(returning: URL(string: "file:///late.png")!)
        lateCopy = nil
    }
    private var gate: CheckedContinuation<Void, Never>?
    private func recordCancellation() { cancelled = true }
    func release() { hold = false; gate?.resume(); gate = nil }
    func disconnect() { drop = true }
    func clear() async -> Bool {
        clearedWhileActive = active != 0
        cleared = true
        return false
    }
}

func until(_ condition: () async -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(2)
    while !(await condition()), ContinuousClock.now < end { await Task.yield() }
    try #require(await condition())
}

func show(_ session: MarkdownPreview, _ text: String = "![](a.png)") async throws -> PreviewDocument {
    await session.edit(text)
    await session.settled()
    let state = await session.state
    return try #require(state.document)
}

@Test func imageRetryPolicy() async throws {
    for cause in Cause.allCases {
        for event in ["reconnect", "edit", "reopen", "reinsert"] {
            let source = Source(cause: cause)
            let session = MarkdownPreview(at: markdown, downloads: source, clock: .immediate)
            var image = try await show(session).images[0]
            await session.request(image)
            if cause == .decode {
                try await until { await session.state.image(image) == .ready(copy) }
                await session.undecodable(image, file: copy)
            }
            try await until { await session.state.image(image) == .unavailable(cause.expected) }
            await session.request(image)
            #expect(await session.state.image(image) == .unavailable(cause.expected))
            switch event {
            case "reconnect": await session.reconnect()
            case "edit": image = try await show(session, "texto ![](a.png)").images[0]
            case "reopen": await session.leave(); image = try await show(session).images[0]
            default:
                _ = try await show(session, "sem imagem")
                image = try await show(session).images[0]
            }
            await session.request(image)
            if event == "edit" && [.permission, .type, .large, .growth, .space].contains(cause) {
                // A check would still show the failure, so look for the read itself.
                await session.delay?.value
                await session.request(image)
                #expect(await session.running.isEmpty)
                #expect(await session.state.image(image) == .unavailable(cause.expected))
                #expect(await source.stats == 1)
            } else if event == "edit" && cause == .decode {
                // Only the metadata is read again. See undecodableSameFile.
                try await until { await source.stats == 2 }
                try await until { await session.state.image(image) == .unavailable(.undecodable) }
                #expect(await source.stats == 2)
                #expect(await source.started.count == 1)
            } else {
                try await until { await session.state.image(image) == .ready(copy) }
                #expect(await source.stats == 2)
            }
            await session.close()
        }
    }
}

@Test func webSitesOnly() async throws {
    let session = MarkdownPreview(at: markdown, downloads: Source())
    for (url, site) in [("app://banco.com/x", nil), ("ssh://banco.com", nil),
                        ("https://banco.com@outro.com:8443/x", "outro.com"),
                        ("https://[::1]:443/", "[::1]"), ("HTTP://example.com:81/", "example.com"),
                        ("http://meu_servico:8080/", "meu_servico"),
                        ("https://my_bucket.s3.amazonaws.com/x", "my_bucket.s3.amazonaws.com"),
                        ("https://аpple.com/", "аpple.com")] {
        let doc = try await show(session, "[nome](\(url))")
        await session.tap(doc.blocks[0].runs[0].link)
        let state = await session.state
        let request = try #require(state.review)
        #expect(request.site == site)
        #expect(request.visible == url)
        #expect(request.exact == url)
        #expect(request.asciiSite == (site == "аpple.com" ? "xn--pple-43d.com" : nil))
    }
    for url in ["https://[x", "https://banco.com%2F.evil.com/", "https:///evil.com", "http:abc",
                "https://[x]", "https://a.com:65536/", "https://x:99999999999999999999999", "https:\u{301}//x",
                #"https://evil.com\@banco.com/"#, "https://example.com:/", "https://[::1]:/",
                "https://-a_b.com/", "https://a_b%2Ecom/"] {
        // Markdown would consume a single backslash before the punctuation.
        let written = url.replacingOccurrences(of: #"\"#, with: #"\\"#)
        let doc = try await show(session, "[nome](\(written))")
        let link = doc.blocks[0].runs[0].link
        await session.tap(link)
        #expect(await session.state.review == nil, "\(url)")
        if case .inactive(let visible) = link { #expect(visible == url) } else { Issue.record("ambiguous HTTP address") }
    }
}

@Test func looseItems() throws {
    let doc = try #require(PreviewDocument.parse("- [x] um\n\n- dois\n\n  três", at: markdown).document)
    #expect(doc.blocks[0].children.map(\.plainText) == ["um", "dois\ntrês"])
}

@Test func referenceGap() throws {
    let text = "antes 🔎\r\n\r\n[a]: ssh:lab\r\ndepois"
    let doc = try #require(PreviewDocument.parse(text, at: markdown).document)
    let start = text.utf16.count - "depois".utf16.count
    #expect(doc.position(of: 1) == start)
    #expect(doc.block(at: start - 1) == 0)
}

@Test func otherPathsUseFreeSlots() async throws {
    let source = Source(hold: true)
    let session = MarkdownPreview(at: markdown, downloads: source)
    let doc = try await show(session)
    await session.request(doc.images[0])
    try await until { await source.started.count == 1 }
    await session.leave()
    try await until { await source.cancelled }
    let fresh = try await show(session, "![](a.png) ![](b.png)")
    for image in fresh.images { await session.request(image) }
    do {
        try await until { await session.state.image(fresh.images[1]) == .ready(copy) }
        #expect(await source.started == ["/docs/a.png", "/docs/b.png"])
        #expect(await session.state.image(fresh.images[0]) == .queued)
    } catch { await source.release(); throw error }
    await source.release()
    try await until { await session.state.image(fresh.images[0]) == .ready(copy) }
    #expect(await source.started == ["/docs/a.png", "/docs/b.png", "/docs/a.png"])
}

@Test func lateDrop() async throws {
    let source = Source(hold: true, drop: true)
    let session = MarkdownPreview(at: markdown, downloads: source)
    let image = try await show(session).images[0]
    await session.request(image)
    try await until { await source.started.count == 1 }
    await session.reconnect()
    await source.release()
    try await until { await session.state.image(image) == .ready(copy) }
    #expect(await source.started.count == 2)
}

@Test func readySurvivesDisconnect() async throws {
    let source = Source()
    let session = MarkdownPreview(at: markdown, downloads: source)
    let doc = try await show(session, "![](a.png) ![](b.png)")
    let first = doc.images[0], second = doc.images[1]
    await session.request(first)
    try await until { await session.state.image(first) == .ready(copy) }
    await source.disconnect()
    await session.request(second)
    try await until { await session.state.image(second) == .unavailable(.dropped) }
    await session.reconnect()
    #expect(await session.state.image(first) == .ready(copy))
    await session.request(first)
    await session.request(second)
    try await until { await session.state.image(second) == .ready(copy) }
    await session.leave()
    #expect(await session.state.image(first) == .ready(copy))
    #expect(await source.started == ["/docs/a.png", "/docs/b.png", "/docs/b.png"])
    #expect(await !source.cleared)
    await session.close()
    #expect(await source.cleared)
    #expect(await !session.state.cleanupWarning)
    #expect(await session.state.image(first) != .ready(copy))
}

@Test func editCancelsRemovedPath() async throws {
    let source = Source(hold: true)
    let session = MarkdownPreview(at: markdown, downloads: source)
    let image = try await show(session).images[0]
    await session.request(image)
    try await until { await source.started.count == 1 }
    _ = try await show(session, "sem imagem")
    do { try await until { await source.cancelled } }
    catch { await source.release(); throw error }
    await source.release()
    await session.close()
    #expect(await source.cleared)
}

@Test func clearJoinsCancelledRead() async throws {
    let source = Source(hold: true)
    let session = MarkdownPreview(at: markdown, downloads: source)
    let image = try await show(session).images[0]
    await session.request(image)
    try await until { await source.started.count == 1 }
    let close = Task { await session.close() }
    try await until { await source.cancelled }
    // A non-cooperative read owns its copy right up to the adapter's return.
    #expect(await !source.cleared)
    await source.release()
    await close.value
    #expect(await source.cleared)
    #expect(await !source.clearedWhileActive)
}

actor ParseGate {
    var waiting = false
    var gate: CheckedContinuation<Void, Never>?

    func analyze(_ text: String, at path: RemotePath) async -> PreviewDocument.Result {
        let result = PreviewDocument.parse(text, at: path)
        if text.hasPrefix("hold") {
            waiting = true
            await withCheckedContinuation { gate = $0 }
        }
        return result
    }

    func release() { waiting = false; gate?.resume(); gate = nil }
}

@Test func stalePublication() async throws {
    let gate = ParseGate()
    let session = MarkdownPreview(at: markdown, downloads: Source(), analyze: gate.analyze)
    await session.edit("hold old")
    try await until { await gate.waiting }
    await session.leave()
    await gate.release()
    await session.settled()
    #expect(await session.state.phase == .hidden)
    #expect(await session.state.document == nil)
}

@Test func requestWhilePreparing() async throws {
    let gate = ParseGate()
    let source = Source()
    let session = MarkdownPreview(at: markdown, downloads: source, analyze: gate.analyze)
    let doc = try await show(session, "![](a.png) ![](b.png)")
    #expect(await session.state.image(doc.images[0]) == .idle)
    await session.edit("hold ![](a.png)")
    try await until { await gate.waiting }
    for image in doc.images { await session.request(image) }
    #expect(await session.state.image(doc.images[0]) == .queued)
    #expect(await source.stats == 0)
    await gate.release()
    await session.settled()
    try await until { await session.state.image(doc.images[0]) == .ready(copy) }
    #expect(await source.started == ["/docs/a.png"])
    #expect(await session.state.image(doc.images[1]) == .idle)
}

@Test func readingAnchors() throws {
    typealias Anchor = PreviewDocument.Anchor
    let list = (1...100).map { "- item \($0)\r\n" }.joined()
    let table = "| a | b |\r\n| --- | --- |\r\n" + (1...350).map { "| \($0) | z |\r\n" }.joined()
    let code = "~~~swift\r\n" + (1...600).map { "let 👀 = \($0)\r\n" }.joined() + "~~~"
    let examples: [(String, String, Anchor)] = [
        (list, "- item 80", Anchor(path: [0, 79])),
        (table, "| 300 |", Anchor(path: [0, 1, 299])),
        (code, "let 👀 = 301", Anchor(path: [0], codeLine: 300)),
        ("- um\n  - dois\n  - três\n- quatro", "  - três", Anchor(path: [0, 0, 0, 1])),
        ("    abc\n    def\n    ghi", "    def", Anchor(path: [0], codeLine: 1)),
    ]
    for (text, marker, anchor) in examples {
        let start = try #require(text.range(of: marker)?.lowerBound.utf16Offset(in: text))
        let doc = try #require(PreviewDocument.parse(text, at: markdown).document)
        #expect(doc.position(of: anchor) == start)
        #expect(doc.anchor(at: start + 3) == anchor)
        let prefix = "# 👋\r\n\r\n"
        let edited = try #require(PreviewDocument.parse(prefix + text, at: markdown).document)
        let restored = try #require(edited.anchor(at: start, afterReplacing: 0..<0, with: prefix))
        #expect(restored.path == [1] + anchor.path.dropFirst())
        #expect(restored.codeLine == anchor.codeLine)
        let shifted = try #require(edited.position(of: restored))
        #expect(shifted == start + prefix.utf16.count)
        #expect(doc.anchor(at: shifted, afterReplacing: 0..<prefix.utf16.count, with: "") == anchor)
        #expect(doc.position(of: Anchor(path: [0, -1])) == nil)
        #expect(doc.position(of: Anchor(path: [0], codeLine: Int.max)) == nil)
    }
}

@Test func closeForgetsSources() async throws {
    let session = MarkdownPreview(at: markdown, downloads: Source())
    let image = try await show(session).images[0]
    await session.request(image)
    try await until { await session.state.image(image) == .ready(copy) }
    #expect(await session.sources.count == 1)
    await session.close()
    #expect(await session.sources.isEmpty)
}

@Test func nulPositions() throws {
    let text = "```\nx\0y\nz\n```\n\n`x\0y`\n\nx\0y"
    let doc = try #require(PreviewDocument.parse(text, at: markdown).document)
    let code = try #require(doc.blocks.first?.code)
    #expect(code.lines == ["x�y", "z"])
    #expect(code.copy() == "x�y\nz")
    #expect(doc.position(of: .init(path: [0], codeLine: 1)) == 8)
    #expect(doc.anchor(at: 8) == .init(path: [0], codeLine: 1))
    #expect(doc.blocks.dropFirst().map(\.plainText) == ["x�y", "x�y"])
    #expect(doc.blocks.map(\.source.lowerBound) == [0, 15, 22])
}

@Test func cancelledCopyReturns() async throws {
    let source = Source(hold: true, finishAfterCancel: true)
    let session = MarkdownPreview(at: markdown, downloads: source)
    let image = try await show(session).images[0]
    await session.request(image)
    try await until { await source.lateCopy != nil }
    await session.leave()
    let next = try await show(session).images[0]
    await session.request(next)
    #expect(await session.state.image(next) == .queued)
    await source.finishCopy()
    try await until {
        let state = await session.state.image(next)
        return state == .ready(copy) || state == .unavailable(.undecodable)
    }
    #expect(await session.state.image(next) == .ready(copy))
    #expect(await source.started.count == 2)
}

extension RetryClock {
    static var immediate: Self {
        var clock = Self()
        clock.sleep = { _ in }
        return clock
    }
}

actor RetryGate {
    private var waits: [CheckedContinuation<Void, Never>] = []
    var deadlines: [ContinuousClock.Instant] = []

    func sleep(until deadline: ContinuousClock.Instant) async {
        deadlines.append(deadline)
        await withCheckedContinuation { waits.append($0) }
    }

    func release() { waits.removeFirst().resume() }
}

@Test func retryAfterEdit() async throws {
    for reopen in [false, true] {
        let start = ContinuousClock.now
        let now = Mutex(start)
        let gate = RetryGate()
        var clock = RetryClock()
        clock.now = { now.withLock { $0 } }
        clock.sleep = gate.sleep
        let source = Source(cause: .missing)
        let session = MarkdownPreview(at: markdown, downloads: source, clock: clock)
        let image = try await show(session).images[0]
        await session.request(image)
        try await until { await session.state.image(image) == .unavailable(.missing) }

        let next = try await show(session, "novo ![](a.png)").images[0]
        #expect(await session.state.image(next) == .unavailable(.missing))
        await session.request(next)
        try await until { await gate.deadlines.count == 1 }
        let first = await session.delay
        now.withLock { $0 += .milliseconds(299) }
        let last = try await show(session, "mais ![](a.png)").images[0]
        try await until { await gate.deadlines.count == 2 }
        #expect(await gate.deadlines == [start + .milliseconds(300), start + .milliseconds(599)])
        now.withLock { $0 += .milliseconds(1) }
        await gate.release()
        await first?.value
        #expect(await session.state.image(last) == .unavailable(.missing))
        #expect(await source.stats == 1)

        let second = await session.delay
        if reopen {
            await session.leave()
            let fresh = try await show(session).images[0]
            #expect(await session.state.image(fresh) == .idle)
            await session.request(fresh)
            try await until { await session.state.image(fresh) == .ready(copy) }
        }
        now.withLock { $0 += .milliseconds(299) }
        await gate.release()
        await second?.value
        try await until { await session.state.image(last) == .ready(copy) }
        #expect(await source.stats == 2)
    }
}

@Test func retryWhilePreparing() async throws {
    let now = Mutex(ContinuousClock.now)
    var clock = RetryClock()
    clock.now = { now.withLock { $0 } }
    clock.sleep = { _ in Issue.record("Analysis already consumed the delay") }
    let source = Source(cause: .missing)
    let gate = ParseGate()
    let session = MarkdownPreview(at: markdown, downloads: source, clock: clock, analyze: gate.analyze)
    let image = try await show(session).images[0]
    await session.request(image)
    try await until { await session.state.image(image) == .unavailable(.missing) }
    await session.edit("hold ![](a.png)")
    try await until { await gate.waiting }
    await session.request(image)
    #expect(await session.state.image(image) == .unavailable(.missing))
    now.withLock { $0 += .milliseconds(300) }
    await gate.release()
    await session.settled()
    try #require(await session.state.image(image) != .idle)
    try await until { await session.state.image(image) == .ready(copy) }
}
