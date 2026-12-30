import FileBrowser
import FileListing
import Foundation
import Synchronization
import Testing
import Transfers

@Test func latestOnly() async throws {
    let disk = try Disk()
    let last = Gate()
    let visit = Transfers(cache: await disk.cache(), source: { _ in
        Source(Array(repeating: Data([1]), count: 12), last: last)
    })
    let states = await visit.states()
    var slow = states.makeAsyncIterator()
    let file = try await intent(size: 10)
    let job = Task { await visit.send(.open(file)) }
    try await eventually { await last.count == 1 }
    let progress = try #require(await slow.next())
    #expect(progress.received == 12 && progress.total == nil)
    #expect(progress.phase == .downloading && progress.attempt == 1)
    await last.release()
    await job.value
    let final = try #require(await slow.next())
    #expect(final.total == nil && final.phase == .ready && final.attempt == 1)
    let opened = try #require(await visit.takeOpening())
    #expect(await visit.state.opened == opened)
    #expect(await visit.takeOpening() == nil)
    await visit.send(.close)
}

@Test func stuckCloseAndSameTap() async throws {
    let disk = try Disk()
    let last = Gate(), closing = Gate()
    let source = Source(last: last, closing: closing)
    let attempts = Mutex(0)
    let visit = Transfers(cache: await disk.cache(), source: { _ in
        attempts.withLock { $0 += 1 }
        return source
    })
    let first = try await intent(), next = try await intent("novo.gif")
    let job = Task { await visit.send(.open(first)) }
    try await eventually { await last.count == 1 }
    await visit.send(.open(first))
    let cancelled = Task { await visit.send(.dismiss) }
    try await eventually { await closing.count >= 1 }
    try await eventually { await visit.state.phase == .idle }
    #expect(disk.files.isEmpty)
    let blocked = Task { await visit.send(.open(next)) }
    try await eventually { await visit.state.name == "novo.gif" }
    #expect(await visit.state.handlesBack)
    #expect(attempts.withLock { $0 } == 1)
    let back = Task { await visit.send(.dismiss) }
    try await eventually { await visit.state.phase == .idle }
    #expect(await !visit.state.handlesBack)
    #expect(disk.files.isEmpty)
    // The test only releases its double after both dismissals have completed.
    await closing.release()
    await job.value
    await blocked.value
    await cancelled.value
    await back.value
    #expect(attempts.withLock { $0 } == 1)
}

@Test func visitReasonAndRetry() async throws {
    let disk = try Disk()
    let file = try await intent()
    for reason: VisitEnd in [.sftpUnavailable, .approvalDenied, .approvalExpired, .unreachable, .refused] {
        let visit = Transfers(cache: await disk.cache(), reconnect: { _ in .failure(reason) },
                              source: { _ in Source(error: .ended(.dropped)) })
        await visit.send(.open(file))
        #expect(await visit.state.canRetry)
        await visit.send(.retry)
        let state = await visit.state
        #expect(state.phase == .failed(.visit(reason)))
        #expect(state.canRetry == (reason != .sftpUnavailable))
        #expect(state.handlesBack)
        await visit.send(.ended(.dropped))
        #expect(await visit.state == state)
        await visit.send(.close)
    }
    #expect(TransferFailure.noSpace.message(for: .image) == "Falta espaço neste aparelho. Libere espaço e tente de novo.")
}

@Test func openSurvivesDrop() async throws {
    let disk = try Disk()
    let visit = Transfers(cache: await disk.cache(), source: { _ in Source() })
    await visit.send(.open(try await intent()))
    let opened = try #require(await visit.takeOpening())
    await visit.send(.ended(.dropped))
    #expect(await visit.state.opened == opened)
    #expect(await visit.state.handlesBack)
    #expect(disk.files.count == 1)
    await visit.send(.ended(.identityMismatch))
    #expect(await visit.state.opened == nil)
    #expect(await !visit.state.canRetry)
    #expect(disk.files.isEmpty)
}

@Test func retrySharingLink() async throws {
    let disk = try Disk()
    let privacy = SharePrivacy()
    let visit = Transfers(cache: await TransferCache(in: disk.base, privacy: privacy), source: { _ in Source() })
    let file = try await intent("atual", link: "relatorio.pdf")
    await visit.send(.open(file))
    let pdf = try #require(await visit.takeOpening())
    #expect(pdf.viewer == .pdf)
    #expect(await visit.state.name == "atual")
    await #expect(throws: PDFShareFailure.preparationFailed) { try await visit.sharePDF(pdf) }
    #expect(await visit.state.sharing == .failed)
    await visit.send(.dismiss)
    #expect(await visit.state.sharing == .idle)
    #expect(await visit.state.opened == pdf)
    let delivery = try await visit.sharePDF(pdf)
    #expect(delivery.suggestedName == "atual.pdf")
    #expect(await visit.state.sharing == .delivering)
    await visit.finish(delivery)
    #expect(await visit.state.sharing == .idle)
    #expect(await visit.state.opened == pdf)
    #expect(disk.files == [pdf.url.lastPathComponent])
    await visit.send(.dismiss)
    #expect(disk.files.isEmpty)
}

private final class SharePrivacy: FilePrivacy {
    let parts = Mutex(0)
    func protect(_ url: URL) throws {
        if url.pathExtension == "part", parts.withLock({ $0 += 1; return $0 }) == 2 {
            throw POSIXError(.EACCES)
        }
    }
    func excludeFromBackup(_ url: URL) {}
}

@Test func appCleanup() async throws {
    let disk = try Disk()
    let cache = await disk.cache()
    let visit = Transfers(cache: cache, source: { _ in Source() })
    let fm = FileManager.default
    let file = try await intent()
    for _ in 0..<2 {
        await visit.send(.open(file))
        let url = try #require(await visit.takeOpening()?.url)
        try fm.removeItem(at: url)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        await visit.send(.dismiss)
        #expect(cache.cleanupWarning)
        #expect(await visit.state.phase == .idle)
    }
    await visit.send(.close)
    #expect(cache.cleanupWarning)
    let another = Transfers(cache: cache, source: { _ in Source() })
    await another.send(.open(file))
    let active = try #require(await another.takeOpening())
    await cache.retryCleanup()
    #expect(!cache.cleanupWarning)
    #expect(disk.files == [active.url.lastPathComponent])
    await another.send(.close)
}

@Test func rejectOtherActions() async throws {
    let disk = try Disk()
    let calls = Mutex(0)
    let visit = Transfers(cache: await disk.cache(), source: { _ in
        calls.withLock { $0 += 1 }
        return Source()
    })
    for name in ["x.md", "x.txt", "x.zip"] {
        await visit.send(.open(try await intent(name)))
        #expect(await visit.state.phase == .idle)
    }
    #expect(calls.withLock { $0 } == 0)
    #expect(disk.files.isEmpty)
}

@Test func sameTap() async throws {
    let disk = try Disk()
    let last = Gate()
    let calls = Mutex(0)
    let visit = Transfers(cache: await disk.cache(), source: { _ in
        let first = calls.withLock { $0 += 1; return $0 == 1 }
        return first ? Source(last: last) : Source()
    })
    let file = try await intent()
    let running = Task { await visit.send(.open(file)) }
    try await eventually { await last.count == 1 }
    await visit.send(.open(file))
    #expect(await visit.state.phase == .downloading)
    #expect(calls.withLock { $0 } == 1)
    await last.release()
    await running.value
    await visit.send(.dismiss)
}
