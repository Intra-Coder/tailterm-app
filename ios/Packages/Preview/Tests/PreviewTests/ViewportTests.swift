import FileBrowser
import FileListing
import Foundation
@testable import Preview
import Synchronization
import Testing

private actor ViewportDownloads: PreviewDownloads {
    let file = URL(string: "file:///copy.png")!
    private(set) var reads = 0
    var firstFailure: ImageFailure?

    init(firstFailure: ImageFailure? = nil) { self.firstFailure = firstFailure }

    func stat(_ path: RemotePath) async throws(FileError) -> Entry? {
        Entry(name: Array("a.png".utf8), kind: .file)
    }

    func preview(_ path: RemotePath, limit: UInt64,
                 accept: @escaping @Sendable (UInt64) async -> Bool) async throws(ImageFailure) -> URL {
        reads += 1
        if let failure = firstFailure {
            firstFailure = nil
            throw failure
        }
        guard await accept(1) else { throw .dropped }
        return file
    }

    func clear() async -> Bool { false }
}

@Test func reenteringViewportRetriesTransientFailure() async throws {
    let downloads = ViewportDownloads(firstFailure: .failed)
    let preview = MarkdownPreview(at: markdown, downloads: downloads)
    let image = try await show(preview).images[0]
    await preview.request(image)
    try await until { await preview.state.image(image) == .unavailable(.failed) }
    await preview.request(image)
    #expect(await downloads.reads == 1)

    await preview.request(image, returningToViewport: true)
    try await until { await preview.state.image(image) == .ready(downloads.file) }

    await preview.undecodable(image, file: downloads.file)
    await preview.request(image, returningToViewport: true)
    #expect(await preview.state.image(image) == .unavailable(.undecodable))
    #expect(await downloads.reads == 2)
}

@Test func removedReadyPathLeavesDocumentButKeepsItsCopy() async throws {
    let downloads = ViewportDownloads()
    let preview = MarkdownPreview(at: markdown, downloads: downloads)
    let image = try await show(preview).images[0]
    await preview.request(image)
    try await until { await preview.state.image(image) == .ready(downloads.file) }

    _ = try await show(preview, "Guia")
    #expect(await preview.state.image(image) == .idle)
    await preview.request(image, returningToViewport: true)
    #expect(await preview.state.image(image) == .idle)

    let restored = try await show(preview).images[0]
    #expect(await preview.state.image(restored) == .ready(downloads.file))
    #expect(await downloads.reads == 1)
}

@Test func reconnectionCancelsTheClockSleep() async throws {
    let downloads = ViewportDownloads(firstFailure: .failed)
    let started = Mutex(false)
    let cancelled = Mutex(false)
    let events = AsyncStream.makeStream(of: Void.self)
    defer { events.continuation.finish() }
    events.continuation.onTermination = { reason in
        if case .cancelled = reason { cancelled.withLock { $0 = true } }
    }
    let now = ContinuousClock.now
    var clock = RetryClock()
    clock.now = { now }
    clock.sleep = { _ in
        started.withLock { $0 = true }
        for await _ in events.stream {}
    }
    let preview = MarkdownPreview(at: markdown, downloads: downloads, clock: clock)
    let image = try await show(preview).images[0]
    await preview.request(image)
    try await until { await preview.state.image(image) == .unavailable(.failed) }
    let revised = try await show(preview, "Guia ![](a.png)").images[0]
    await preview.request(revised)
    try await until { started.withLock { $0 } }

    await preview.reconnect()
    try await until { cancelled.withLock { $0 } }
    #expect(await preview.state.image(revised) == .idle)
    #expect(await downloads.reads == 1)
}

@Test func localSpaceFailureSurvivesReconnectionInState() async throws {
    let downloads = ViewportDownloads(firstFailure: .noSpace)
    let preview = MarkdownPreview(at: markdown, downloads: downloads)
    let image = try await show(preview).images[0]
    await preview.request(image)
    try await until { await preview.state.image(image) == .unavailable(.noSpace) }
    await preview.request(image, returningToViewport: true)
    #expect(await preview.state.ranOutOfSpace)
    #expect(await downloads.reads == 1)

    await preview.reconnect()
    #expect(await preview.state.ranOutOfSpace)
    await preview.request(image)
    try await until { await preview.state.image(image) == .ready(downloads.file) }
    #expect(await preview.state.ranOutOfSpace)
}

@Test func codeCopyReplacesEachNulOnce() throws {
    let source = "```text\r\n\0\0😀\0\r\n\0é�\0\n```"
    let code = try #require(PreviewDocument.parse(source, at: markdown).document?.blocks.first?.code)
    #expect(code.lines == ["��😀�", "�é��"])
    #expect(code.copy() == "��😀�\r\n�é��")
}
