import Access
import AccessTesting
import FileBrowser
import FileListing
import Foundation
import Machines
import Preview
import Synchronization
import Testing
@testable import SFTPTransfers
@testable import Transfers

@Test func channelErrors() async throws {
    let rows: [(FileChannelError, FileError)] = [
        (.missing, .missing),
        (.permission, .permission),
        (.notFile, .failed),
        (.tooManyLinks, .failed),
        (.failed, .failed),
        (.access(.channelEnded), .failed),
        (.access(.wrongPurpose), .failed),
        (.access(.outsideTailnet), .ended(.unreachable)),
        (.access(.vpnOff), .ended(.unreachable)),
        (.access(.unreachable), .ended(.unreachable)),
        (.access(.hostKeyMismatch(nil)), .ended(.identityMismatch)),
        (.access(.identityReplaced), .ended(.identityMismatch)),
        (.access(.trust(.mismatch(FakeKey.a.display))), .ended(.identityMismatch)),
        (.access(.trust(.corrupt)), .ended(.refused)),
        (.access(.declined), .ended(.cancelled)),
        (.access(.unanswered), .ended(.refused)),
        (.access(.identityRequired(.missing)), .ended(.refused)),
        (.access(.loginRefused), .ended(.refused)),
        (.access(.policyDenied), .ended(.refused)),
        (.access(.unknownLoginUser), .ended(.refused)),
        (.access(.channelRefused), .ended(.refused)),
        (.access(.trust(.cancelled)), .ended(.cancelled)),
        (.access(.trustWithdrawn), .ended(.cancelled)),
        (.access(.machineRemoved), .ended(.cancelled)),
        (.access(.cancelled), .ended(.cancelled)),
        (.access(.approvalDenied), .ended(.approvalDenied)),
        (.access(.approvalExpired), .ended(.approvalExpired)),
        (.access(.dropped), .ended(.dropped)),
        (.access(.sftpUnavailable), .ended(.dropped)),
    ]
    for (error, expected) in rows {
        #expect(SFTPTransfers.failure(error) == expected)
    }
    let access = TestAccess()
    let channels = try await connect(access)
    try #require(access.transport.connections.first).end(.filesUnavailable)
    #expect(await SFTPTransfers.end(of: channels) == .sftpUnavailable)
    await channels.close()
}

private final class Pieces: DownloadHandle {
    let blocks: Mutex<[[UInt8]]>
    let closes = Atomic(0)
    let calls = Atomic(0)
    let entered = Gate()
    let release = Gate()
    let hold: Bool
    let failure: FileChannelError?

    init(_ blocks: [[UInt8]], hold: Bool = false, failure: FileChannelError? = nil) {
        self.failure = failure
        self.blocks = Mutex(blocks)
        self.hold = hold
    }

    func next() async throws(FileChannelError) -> (bytes: [UInt8], last: Bool) {
        calls.add(1, ordering: .relaxed)
        if hold {
            await entered.release()
            await release.wait()
        }
        if let failure { throw failure }
        guard let piece = blocks.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw .failed }
        return (piece, blocks.withLock { $0.isEmpty })
    }

    func close() {
        #expect(!Thread.isMainThread)
        #expect(withUnsafeCurrentTask { $0 == nil })
        closes.add(1, ordering: .relaxed)
    }
}

@Test func confirmedPieces() async throws {
    for pieces: [[UInt8]] in [[[]], [[1], [2, 3]], [[1], []]] {
        let handle = Pieces(pieces)
        let opens = Atomic(0)
        let reader = SFTPSource {
            opens.add(1, ordering: .relaxed)
            return handle
        }
        #expect(opens.load(ordering: .relaxed) == 0)
        for piece in pieces where !piece.isEmpty {
            guard case .bytes(let data) = try await reader.read() else { Issue.record("early end"); return }
            #expect(data == Data(piece))
            #expect(Mirror(reflecting: TransferBlock.bytes(data)).children.isEmpty)
        }
        guard case .end = try await reader.read() else { Issue.record("missing end"); return }
        await reader.close()
        await reader.close()
        #expect(handle.calls.load(ordering: .relaxed) == pieces.count)
        #expect(opens.load(ordering: .relaxed) == 1)
        #expect(handle.closes.load(ordering: .relaxed) == 1)
    }
}

@Test func emptyIntermediatePiece() async throws {
    let handle = Pieces([[1], [], [2]])
    let reader = SFTPSource { handle }
    guard case .bytes(let data) = try await reader.read() else { Issue.record("early end"); return }
    #expect(data == Data([1]))
    await #expect(throws: FileError.failed) { try await reader.read() }
    await #expect(throws: FileError.ended(.cancelled)) { try await reader.read() }
    await reader.close()
    #expect(handle.calls.load(ordering: .relaxed) == 2)
    #expect(handle.closes.load(ordering: .relaxed) == 1)
}

@Test func interruptSFTP() async throws {
    let late = Pieces([], hold: true, failure: .access(.hostKeyMismatch(nil)))
    let cancelled = SFTPSource { late }
    let task = Task { try await cancelled.read() }
    await late.entered.wait()
    task.cancel()
    try await eventually { late.closes.load(ordering: .relaxed) == 1 }
    await late.release.release()
    await #expect(throws: FileError.ended(.identityMismatch)) { try await task.value }
    let mismatch = Pieces([], failure: .access(.identityReplaced))
    let changed = SFTPSource { mismatch }
    await #expect(throws: FileError.ended(.identityMismatch)) { try await changed.read() }
    #expect(mismatch.closes.load(ordering: .relaxed) == 1)
    let unused = SFTPSource { Issue.record("opened"); return Pieces([]) }
    await unused.close()
    await #expect(throws: FileError.ended(.cancelled)) { try await unused.read() }
    for opening in [true, false] {
        let handle = Pieces([[1]], hold: !opening)
        let reader = SFTPSource {
            if opening {
                await handle.entered.release()
                await handle.release.wait()
            }
            return handle
        }
        let reading = Task { try await reader.read() }
        await handle.entered.wait()
        let done = Atomic(false)
        let closing = Task { await reader.close(); done.store(true, ordering: .relaxed) }
        if opening { try await eventually { await reader.closed } }
        else { try await eventually { handle.closes.load(ordering: .relaxed) == 1 } }
        #expect(done.load(ordering: .relaxed) == false)
        await handle.release.release()
        await closing.value
        await #expect(throws: FileError.ended(.cancelled)) { try await reading.value }
        #expect(handle.closes.load(ordering: .relaxed) == 1)
        #expect(handle.calls.load(ordering: .relaxed) == (opening ? 0 : 1))
    }
}

@Test func waitingForPreviousDownload() async throws {
    try await withFolder { folder in
        let first = Pieces([[1]]), next = Pieces([[2]], hold: true)
        let cache = await TransferCache(in: folder, privacy: Privacy())
        let visit = Transfers(cache: cache) { destination in
            SFTPSource {
                if destination == path("/first.png") {
                    await first.release.wait()
                    return first
                }
                return next
            }
        }
        let file = try await intent("first.png"), replacement = try await intent("next.png")
        let opening = Task { await visit.send(.open(file)) }
        try await eventually { await first.release.count == 1 }
        await visit.send(.dismiss)
        await opening.value
        let states = await visit.states()
        var observer = states.makeAsyncIterator()
        #expect(await observer.next()?.phase == .idle)
        let cancelled = Task { await visit.send(.open(replacement)) }
        #expect(await observer.next()?.phase == .waitingForPrevious)
        try await eventually { await visit.state.name == "next.png" }
        #expect(await visit.state.phase == .waitingForPrevious)
        #expect(await visit.state.handlesBack)
        await visit.send(.dismiss)
        await cancelled.value
        #expect(await visit.state.phase == .idle)
        let resumed = Task { await visit.send(.open(replacement)) }
        try await eventually { await visit.state.name == "next.png" }
        #expect(await visit.state.phase == .waitingForPrevious)
        #expect(next.calls.load(ordering: .relaxed) == 0)
        let attempt = await visit.state.attempt
        let returned = Atomic(false)
        let duplicate = Task {
            await visit.send(.open(replacement))
            returned.store(true, ordering: .relaxed)
        }
        try await eventually {
            let current = await visit.state.attempt
            return returned.load(ordering: .relaxed) || current != attempt
        }
        #expect(await visit.state.attempt == attempt)
        #expect(await visit.state.phase == .waitingForPrevious)
        await first.release.release()

        await next.entered.wait()
        #expect(first.closes.load(ordering: .relaxed) == 1)
        #expect(first.calls.load(ordering: .relaxed) == 0)
        #expect(await visit.state.phase == .downloading)
        #expect(await visit.state.received == 0)
        await next.release.release()
        await duplicate.value
        await resumed.value
        #expect(await visit.state.phase == .ready)
        await visit.send(.close)
    }
}

private func connect(_ access: TestAccess) async throws -> FileChannels {
    let target = Target(machine: try #require(MachineID("sample")), loginUser: "reader", mark: nil)
    return try await access.connect(target, purpose: .files, ui: TestUI()).openFiles()
}

@Test func folderImages() async throws {
    try await withFolder { folder in
        let access = TestAccess()
        let files = access.transport.script.files
        files["/folder.png"] = .folder
        files["/alias.png"] = .link(Array("/folder.png".utf8))
        let channels = try await connect(access)
        let cache = await TransferCache(in: folder, privacy: Privacy())
        for name in ["folder.png", "alias.png"] {
            let queries = Atomic(0)
            let adapter = SFTPTransfers {
                queries.add(1, ordering: .relaxed)
                return channels
            }
            let visit = Transfers(cache: cache, source: adapter.source)
            let downloads = adapter.previews(for: visit)
            let preview = MarkdownPreview(at: path("/sample.md"), downloads: downloads)
            for revision in 1...5 {
                await preview.edit("![](\(name)) \(revision)")
                await preview.settled()
                let image = try #require(await preview.state.document?.images.first)
                await preview.request(image)
                try await eventually {
                    guard case .unavailable(let reason) = await preview.state.image(image) else { return false }
                    return reason == .refused || queries.load(ordering: .relaxed) >= revision
                }
                #expect(await preview.state.image(image) == .unavailable(.refused))
            }
            #expect(queries.load(ordering: .relaxed) == 1)
            let target = path("/" + name)
            #expect((try? await downloads.stat(target))?.kind == .folder)
            files["/folder.png"] = .file([1])
            await #expect(throws: ImageFailure.failed) { try await downloads.preview(target, limit: 8) { _ in true } }
            files["/folder.png"] = .folder
            await preview.close()
            await visit.send(.close)
        }
        await channels.close()
    }
}

@Test func pinnedStat() async throws {
    try await withFolder { folder in
        let access = TestAccess()
        let files = access.transport.script.files
        let physical: [UInt8] = [47, 255] + Array(".png".utf8)
        files[physical] = .file([9, 8])
        files["/alias"] = .link(physical)
        let channels = try await connect(access)
        let current = Mutex<FileChannels?>(channels)
        let adapter = SFTPTransfers { current.withLock { $0 } }
        let cache = await TransferCache(in: folder, privacy: Privacy())
        let visit = Transfers(cache: cache, source: adapter.source)
        let previews = adapter.previews(for: visit)
        #expect(Mirror(reflecting: previews).children.isEmpty)
        let alias = path("/alias")
        let entry = try await previews.stat(alias)
        #expect(entry == Entry(name: Array(physical.dropFirst()), kind: .file, size: 2,
                               modifiedAt: Date(timeIntervalSince1970: 0)))
        files["/alias"] = .file([1])
        let url = try await previews.preview(alias, limit: 8) { _ in true }
        #expect(try await onDisk { try Data(contentsOf: url) } == Data([9, 8]))
        await #expect(throws: ImageFailure.failed) { try await previews.preview(alias, limit: 8) { _ in true } }
        _ = try await previews.stat(alias)
        #expect(await previews.clear() == false)
        await #expect(throws: ImageFailure.failed) { try await previews.preview(alias, limit: 8) { _ in true } }
        _ = try await previews.stat(alias)
        current.withLock { $0 = nil }
        await #expect(throws: FileError.ended(.dropped)) { try await adapter.source(alias).read() }
        await #expect(throws: FileError.ended(.dropped)) { try await previews.stat(path("/other")) }
        let second = try await connect(access)
        current.withLock { $0 = second }
        await #expect(throws: ImageFailure.dropped) { try await previews.preview(alias, limit: 8) { _ in true } }
        _ = await previews.clear()
        await visit.send(.close)
        await channels.close()
        await second.close()
    }
}

@Test func sftpVisit() async throws {
    try await withFolder { folder in
        let access = TestAccess()
        let files = access.transport.script.files
        let channels = try await connect(access)
        let current = Mutex(channels)
        let adapter = SFTPTransfers { current.withLock { $0 } }
        let pause = Mutex<SlowDisk?>(nil)
        let cache = await TransferCache(in: folder, privacy: Privacy()) { stage in
            if stage == .written { pause.withLock { $0 }?.hold() }
        }
        let visit = Transfers(cache: cache, reconnect: { _ in
            guard let next = try? await connect(access) else { return .failure(.unreachable) }
            current.withLock { $0 = next }
            return .success(())
        }, source: adapter.source)
        let name = "sample.png"
        let target = path("/" + name)
        for size in [0, 1, 32768, 32769] {
            let bytes = [UInt8](repeating: 3, count: size)
            files[target.bytes] = .file(bytes)
            await visit.send(.open(try await intent(name, size: 2)))
            let state = await visit.state
            #expect(Mirror(reflecting: state).children.isEmpty)
            let opening = try #require(await visit.takeOpening())
            #expect(Mirror(reflecting: opening).children.isEmpty)
            #expect(try await onDisk { try Data(contentsOf: opening.url) } == Data(bytes))
            await visit.send(.dismiss)
        }

        let previews = adapter.previews(for: visit)
        let gates = (0..<5).map { _ in Gate() }
        var requests: [Task<URL, Error>] = []
        for i in gates.indices {
            let image = path("/sample-\(i).png")
            files[image.bytes] = .file([UInt8](repeating: 5, count: 32769))
            _ = try await previews.stat(image)
            let gate = gates[i]
            requests.append(Task {
                try await previews.preview(image, limit: 40000) { _ in await gate.wait(); return true }
            })
            if i < 4 { try await eventually { await gate.count == 1 } }
        }
        try await eventually { await visit.queuedPreviews == 1 }
        #expect(await gates[4].count == 0)
        requests[0].cancel()
        await gates[0].release()
        await #expect(throws: ImageFailure.dropped) { try await requests[0].value }
        try await eventually { await gates[4].count == 1 }
        for i in 1...4 {
            await gates[i].release()
            let url = try await requests[i].value
            #expect(try await onDisk { try Data(contentsOf: url).count } == 32769)
        }
        let file = try await intent(name)
        let writing = SlowDisk()
        defer { writing.free.store(true, ordering: .relaxed) }
        pause.withLock { $0 = writing }
        let first = Task { await visit.send(.open(file)) }
        try await eventually { writing.writing.load(ordering: .relaxed) == 1 }
        let cancel = Task { await visit.send(.dismiss) }
        try await eventually { await visit.state.phase == .cancelling }
        writing.free.store(true, ordering: .relaxed)
        await cancel.value
        await first.value
        #expect(await visit.state.phase == .idle)
        let interrupted = SlowDisk()
        defer { interrupted.free.store(true, ordering: .relaxed) }
        pause.withLock { $0 = interrupted }
        let download = Task { await visit.send(.open(file)) }
        try await eventually { interrupted.writing.load(ordering: .relaxed) == 1 }
        let readers = [adapter.source(target), adapter.source(target)]
        for reader in readers {
            var output = ""
            dump(reader, to: &output)
            #expect(!output.contains(name))
            #expect(Mirror(reflecting: reader).children.isEmpty)
            _ = try await reader.read()
        }
        let connection = try #require(access.transport.connections.first)
        connection.end(.dropped)
        let cause = try #require(await SFTPTransfers.end(of: channels))
        #expect(cause == .dropped)
        for reader in readers {
            await #expect(throws: FileError.ended(.dropped)) { try await reader.read() }
            await reader.close()
        }
        interrupted.free.store(true, ordering: .relaxed)
        await download.value
        #expect(await visit.state.phase == .failed(.dropped))
        await visit.send(.ended(cause))
        files[target.bytes] = .file([7])
        await visit.send(.retry)
        let url = try #require(await visit.takeOpening()?.url)
        #expect(try await onDisk { try Data(contentsOf: url) } == Data([7]))
        #expect(access.calls.count == 2)
        let next = current.withLock { $0 }
        let rekey = try #require(access.transport.connections.last)
        rekey.present(FakeKey.b, rekey: true)
        #expect(await SFTPTransfers.end(of: next) == .identityMismatch)
        await #expect(throws: FileError.ended(.identityMismatch)) { try await previews.stat(target) }
        #expect(await visit.state.phase == .identityMismatch)
    }
}

func checkSFTPOutput(_ name: String, _ bytes: String) async throws {
    let access = TestAccess()
    let target = path("/" + name)
    access.transport.script.files[target.bytes] = .file(Array(bytes.utf8))
    let channels = try await connect(access)
    let adapter = SFTPTransfers { channels }
    let source = adapter.source(target)
    let block = try await source.read()
    dump(adapter)
    dump(source)
    dump(block)
    await source.close()
    await channels.close()
}

@Test func specialImages() async throws {
    try await withFolder { folder in
        let access = TestAccess()
        let target = path("/special.png")
        access.transport.script.files[target.bytes] = .file([7])
        let channels = try await connect(access)
        let cache = await TransferCache(in: folder, privacy: Privacy())
        for mode: Int32 in [0o010000, 0o140000, 0o020000] { // FIFO, socket, character device
            let queries = Atomic(0), lookups = Atomic(0)
            let adapter = SFTPTransfers {
                lookups.add(1, ordering: .relaxed)
                return channels
            }
            let visit = Transfers(cache: cache, source: adapter.source)
            let downloads = adapter.previews(for: visit) { _, resolved in
                #expect(resolved == target.bytes)
                queries.add(1, ordering: .relaxed)
                return RemoteAttributes(kind: .other, mode: mode)
            }
            let completed = Atomic(0)
            let preview = MarkdownPreview(at: path("/sample.md"), downloads: downloads) { state in
                guard let image = state.document?.images.first else { return }
                switch state.image(image) {
                case .unavailable, .ready: completed.store(queries.load(ordering: .relaxed), ordering: .relaxed)
                default: break
                }
            }
            for revision in 1...5 {
                await preview.edit("![](special.png) \(revision)")
                await preview.settled()
                let image = try #require(await preview.state.document?.images.first)
                await preview.request(image)
                try await eventually {
                    switch await preview.state.image(image) {
                    case .unavailable(let reason): return reason == .refused || completed.load(ordering: .relaxed) >= revision
                    case .ready: return true
                    default: return false
                    }
                }
                #expect(await preview.state.image(image) == .unavailable(.refused))
            }
            #expect(queries.load(ordering: .relaxed) == 1)
            #expect(lookups.load(ordering: .relaxed) == 1)
            #expect(try await downloads.stat(target) == nil)
            await #expect(throws: ImageFailure.failed) { try await downloads.preview(target, limit: 8) { _ in true } }
            await preview.close()
            await visit.send(.close)
        }
        await channels.close()
    }
}

@Test func invalidatedStat() async throws {
    try await withFolder { folder in
        let access = TestAccess()
        let files = access.transport.script.files
        let channels = try await connect(access)
        let adapter = SFTPTransfers { channels }
        let cache = await TransferCache(in: folder, privacy: Privacy())
        let visit = Transfers(cache: cache, source: adapter.source)
        let downloads = adapter.previews(for: visit)
        let target = path("/image.png")
        for failure: FileError? in [nil, .missing, .ended(.cancelled)] {
            files[target.bytes] = .file([1])
            #expect(try await downloads.stat(target)?.kind == .file)
            if let failure {
                if failure == .missing { files[target.bytes] = nil }
                let check = Task {
                    if failure == .ended(.cancelled) { withUnsafeCurrentTask { $0?.cancel() } }
                    return try await downloads.stat(target)
                }
                await #expect(throws: failure) { try await check.value }
            } else {
                files[target.bytes] = .folder
                #expect(try await downloads.stat(target)?.kind == .folder)
            }
            files[target.bytes] = .file([2])
            await #expect(throws: ImageFailure.failed) {
                try await downloads.preview(target, limit: 8) { _ in
                    Issue.record("read after invalidation")
                    return true
                }
            }
        }
        await visit.send(.close)
        await channels.close()
    }
}

@Test func retryAfterSFTPDrop() async throws {
    try await withFolder { folder in
        let access = TestAccess()
        let files = access.transport.script.files
        files["/image.png"] = .file([7])
        files.fail("/image.png", .filesUnavailable)
        let first = try await connect(access)
        let current = Mutex(first)
        let adapter = SFTPTransfers { current.withLock { $0 } }
        let cache = await TransferCache(in: folder, privacy: Privacy())
        let visit = Transfers(cache: cache, reconnect: { _ in
            guard let next = try? await connect(access) else { return .failure(.unreachable) }
            current.withLock { $0 = next }
            return .success(())
        }, source: adapter.source)
        await visit.send(.open(try await intent("image.png")))
        #expect(await visit.state.phase == .failed(.dropped))
        await first.close()
        let end = try #require(await SFTPTransfers.end(of: first))
        #expect(end == .cancelled)
        await visit.send(.ended(end))
        #expect(await visit.state.phase == .failed(.dropped))
        #expect(await visit.state.canRetry)
        files.fail("/image.png", nil)
        await visit.send(.retry)
        #expect(access.calls.count == 2)
        let url = try #require(await visit.takeOpening()?.url)
        #expect(try await onDisk { try Data(contentsOf: url) } == Data([7]))
        await visit.send(.close)
        let next = current.withLock { $0 }
        await next.close()
    }
}
