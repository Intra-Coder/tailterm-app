import FileBrowser
import FileListing
import Foundation
import Preview
import PreviewTransfers
import Synchronization
import Testing
@testable import Transfers

private let image = path("/private-marker-71829.png")

func adapter(_ visit: Transfers) -> PreviewTransfers {
    PreviewTransfers(visit: visit) { path in
        Entry(name: Array(path.bytes.dropFirst()), kind: .file, size: 2, modifiedAt: Date(timeIntervalSince1970: 42))
    }
}

private func read(_ downloads: PreviewTransfers, _ path: RemotePath = image) async throws(ImageFailure) -> URL {
    try await downloads.preview(path, limit: 64) { _ in true }
}

private func bytes(_ url: URL) async throws -> Data {
    try await onDisk { try Data(contentsOf: url) }
}

@Test func blockAdmission() async throws {
    try await withFolder { folder in
        let privacy = Privacy()
        let writes = Atomic(0)
        let cache = await TransferCache(in: folder, privacy: privacy) { stage in
            if stage == .written { writes.add(1, ordering: .relaxed) }
        }
        let source = Source([Data([1]), Data([2, 3])])
        let visit = Transfers(cache: cache) { _ in source }
        let downloads = adapter(visit)
        let counts = Mutex<[UInt64]>([])
        await #expect(throws: ImageFailure.dropped) {
            try await downloads.preview(image, limit: 3) { count in
                #expect(privacy.calls.withLock { $0 } == ["protect ", "exclude ", "protect part", "exclude part"])
                #expect(writes.load(ordering: .relaxed) == counts.withLock { $0.count })
                counts.withLock { $0.append(count) }
                return count == 1
            }
        }
        #expect(counts.withLock { $0 } == [1, 2])
        #expect(writes.load(ordering: .relaxed) == 1)
        try await eventually { await source.closed == 1 }
        let files = try await onDisk { try FileManager.default.contentsOfDirectory(atPath: cache.directory.path) }
        #expect(files.isEmpty)
        let growing = adapter(Transfers(cache: cache) { _ in Source([Data([1]), Data([2, 3])]) })
        await #expect(throws: ImageFailure.tooLarge) {
            try await growing.preview(image, limit: 2) { _ in true }
        }
        #expect(writes.load(ordering: .relaxed) == 2)
    }
}

@Test func imageFailures() async throws {
    try await withFolder { folder in
        let cache = await TransferCache(in: folder, privacy: Privacy())
        let cases: [(FileError, ImageFailure)] = [
            (.permission, .refused), (.missing, .missing), (.failed, .failed),
            (.ended(.dropped), .dropped), (.ended(.identityMismatch), .dropped), (.ended(.refused), .dropped),
        ]
        for (error, failure) in cases {
            let visit = Transfers(cache: cache) { _ in Source(error: error) }
            await #expect(throws: failure) { try await read(adapter(visit)) }
            #expect(await visit.state.phase == (error == .ended(.identityMismatch) ? .identityMismatch : .idle))
        }
        let visit = Transfers(cache: cache) { _ in Source() }
        let stat = PreviewTransfers(visit: visit) { _ throws(FileError) in throw .ended(.identityMismatch) }
        await #expect(throws: FileError.ended(.identityMismatch)) { try await stat.stat(image) }
        #expect(await visit.state.phase == .identityMismatch)
    }
    try await withFolder { folder in
        for failure in ["space", "volume"] {
            let cache = await TransferCache(in: folder, privacy: Privacy(fail: failure))
            let visit = Transfers(cache: cache) { _ in Source() }
            await #expect(throws: ImageFailure.noSpace) { try await read(adapter(visit)) }
        }
    }
}

@Test func freshCopies() async throws {
    try await withFolder { folder in
        let cache = await TransferCache(in: folder, privacy: Privacy())
        let revision = Atomic<UInt8>(1)
        let visit = Transfers(cache: cache) { _ in Source([Data([revision.load(ordering: .relaxed)])]) }
        await visit.send(.open(try await intent("book.pdf")))
        let book = try #require(await visit.takeOpening())
        let delivery = try await visit.sharePDF(book)
        let downloads = adapter(visit)
        let entry = try #require(await downloads.stat(image))
        #expect(entry.modifiedAt == Date(timeIntervalSince1970: 42))
        let first = try await read(downloads)
        #expect(UUID(uuidString: first.deletingPathExtension().lastPathComponent) != nil)
        revision.store(2, ordering: .relaxed)
        let second = try await read(downloads)
        #expect(first != second)
        #expect(try await bytes(first) == Data([1]))
        #expect(try await bytes(second) == Data([2]))
        #expect(await downloads.clear() == false)
        for url in [first, second] {
            #expect(try await onDisk { !FileManager.default.fileExists(atPath: url.path) })
        }
        #expect(try await bytes(book.url) == Data([1]))
        #expect(try await bytes(delivery.url) == Data([1]))
        let third = try await read(downloads)
        #expect(third != first && third != second)
        try await onDisk {
            try FileManager.default.removeItem(at: third)
            try FileManager.default.createDirectory(at: third, withIntermediateDirectories: false)
        }
        #expect(await downloads.clear())
        #expect(cache.cleanupWarning)
        #expect(await downloads.clear() == false)
        await visit.finish(delivery)
        await visit.send(.close)
    }
}

@Test func interruptOne() async throws {
    try await withFolder { folder in
        let gates = (0..<4).map { _ in Gate() }
        let closing = Gate()
        let cache = await TransferCache(in: folder, privacy: Privacy())
        let sources = Mutex(gates.reversed().map { Source(last: $0, closing: closing) })
        let visit = Transfers(cache: cache) { _ in sources.withLock { $0.popLast() ?? Source() } }
        let downloads = adapter(visit)
        var jobs: [Task<URL, any Error>] = []
        for gate in gates {
            jobs.append(Task { try await read(downloads) })
            try await eventually { await gate.count == 1 }
        }
        let queued = Task { try await read(downloads) }
        try await eventually { await visit.queuedPreviews == 1 }
        queued.cancel()
        try await eventually { await visit.queuedPreviews == 0 }
        await #expect(throws: ImageFailure.dropped) { try await queued.value }
        jobs[0].cancel()
        try await eventually { await closing.count == 1 }
        await #expect(throws: ImageFailure.dropped) { try await jobs[0].value }
        #expect(await visit.activePreviews == 4)
        for gate in gates.dropFirst() {
            #expect(await gate.count == 1)
            await gate.release()
        }
        await closing.release()
        for job in jobs.dropFirst() { _ = try await job.value }
        #expect(await downloads.clear() == false)
    }
}

@Test func markdownVisit() async throws {
    try await withFolder { folder in
        let cache = await TransferCache(in: folder, privacy: Privacy())
        let gates = (0..<5).map { _ in Gate() }
        let paths = (0..<5).map { path("/\($0).png") }
        let online = Atomic(false)
        let visit = Transfers(cache: cache) { path in
            if let index = paths.firstIndex(of: path), !online.load(ordering: .relaxed) {
                return Source(last: gates[index])
            }
            return Source([Data([9])])
        }
        let preview = MarkdownPreview(at: path("/a.md"), downloads: adapter(visit))
        let lines = ["ready", "0", "1", "2", "3", "4"].map { "![](\($0).png)" }
        await preview.edit(lines.joined(separator: "\n"))
        await preview.settled()
        let images = try #require(await preview.state.document?.images)
        try #require(images.count == 6)
        await preview.request(images[0])
        try await eventually { if case .ready = await preview.state.image(images[0]) { true } else { false } }
        guard case .ready(let ready) = await preview.state.image(images[0]) else { Issue.record("missing copy"); return }
        for image in images.dropFirst() { await preview.request(image) }
        for gate in gates.prefix(4) { try await eventually { await gate.count == 1 } }
        #expect(await preview.state.image(images[5]) == .queued)
        #expect(await preview.state.image(images[1]) == .loading(received: 2, total: 2))
        let files = try await onDisk { try FileManager.default.contentsOfDirectory(atPath: cache.directory.path) }
        #expect(files.filter { $0.hasSuffix(".part") }.count == 4)
        await preview.edit(([lines[0]] + lines.dropFirst(2)).joined(separator: "\n"))
        await preview.settled()
        try await eventually { await gates[4].count == 1 }
        #expect(await gates[0].count == 0)
        for gate in gates.dropFirst() { #expect(await gate.count == 1) }
        await visit.send(.ended(.dropped))
        let current = try #require(await preview.state.document?.images)
        try #require(current.count == 5)
        for image in current.dropFirst() {
            try await eventually { await preview.state.image(image) == .unavailable(.dropped) }
        }
        online.store(true, ordering: .relaxed)
        await preview.reconnect()
        #expect(await preview.state.image(current[0]) == .ready(ready))
        #expect(try await bytes(ready) == Data([9]))
        for image in current.dropFirst() {
            await preview.request(image)
            try await eventually { if case .ready = await preview.state.image(image) { true } else { false } }
        }
        await preview.close()
        #expect(try await onDisk { try FileManager.default.contentsOfDirectory(atPath: cache.directory.path).isEmpty })
    }
}

@Test func cleanupAcrossDrop() async throws {
    try await withFolder { folder in
        let gate = Gate()
        let cache = await TransferCache(in: folder, privacy: Privacy())
        let visit = Transfers(cache: cache) { _ in Source(last: gate) }
        let downloads = adapter(visit)
        let attempt = Task { try await read(downloads) }
        try await eventually { await gate.count == 1 }
        try await onDisk {
            let manager = FileManager.default
            let files = try manager.contentsOfDirectory(at: cache.directory, includingPropertiesForKeys: nil)
            let partial = try #require(files.first { $0.pathExtension == "part" })
            try manager.removeItem(at: partial)
            try manager.createDirectory(at: partial, withIntermediateDirectories: false)
        }
        await visit.send(.ended(.dropped))
        await #expect(throws: ImageFailure.dropped) { try await attempt.value }
        #expect(cache.cleanupWarning)
        #expect(await downloads.clear())
        #expect(await downloads.clear() == false)
    }
}
