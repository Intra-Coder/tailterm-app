import Foundation
import Synchronization
import Testing
@testable import Transfers

final class SlowDisk: Sendable {
    let writing = Atomic(0)
    let free = Atomic(false)
    let late = Atomic(false)

    // Sleeping could let the system replace a blocked worker and hide the defect.
    func hold() {
        writing.add(1, ordering: .relaxed)
        let end = ContinuousClock.now + .seconds(10)
        while !free.load(ordering: .relaxed) {
            if ContinuousClock.now > end {
                late.store(true, ordering: .relaxed)
                return free.store(true, ordering: .relaxed)
            }
            sched_yield()
        }
    }
}

@Test func aSlowDiskLeavesOtherTransfersAndCancelRunning() async throws {
    let disk = try Disk()
    let slow = SlowDisk()
    let cores = ProcessInfo.processInfo.activeProcessorCount
    let cache = await TransferCache(in: disk.base, privacy: Privacy()) { stage in
        if stage == .written, slow.writing.load(ordering: .relaxed) < cores { slow.hold() }
    }
    let file = try await intent()
    let visits = (0..<cores).map { _ in Transfers(cache: cache) { _ in Source() } }
    try await withThrowingTaskGroup(of: Void.self) { group in
        defer { slow.free.store(true, ordering: .relaxed) }
        for visit in visits { group.addTask { await visit.send(.open(file)) } }
        try await eventually { slow.writing.load(ordering: .relaxed) == cores }
        let first = visits[0]
        group.addTask { await first.send(.dismiss) }
        try await eventually { await first.state.phase == .cancelling }
        let other = Transfers(cache: cache) { _ in Source([Data([1]), Data([2])]) }
        await other.send(.open(file))
        let url = try #require(await other.takeOpening()?.url)
        #expect(try Data(contentsOf: url) == Data([1, 2]))
        await other.send(.close)
        let late = slow.late.load(ordering: .relaxed)
        #expect(!late)
    }
    #expect(await visits[0].state.phase == .idle)
    for visit in visits { await visit.send(.close) }
    #expect(disk.files.isEmpty)
}

func onDisk<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue(label: "test.disk").async {
            continuation.resume(with: Result { try work() })
        }
    }
}

func withFolder(_ test: (URL) async throws -> Void) async throws {
    let folder = try await onDisk {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
    do {
        try await test(folder)
    } catch {
        try? await onDisk { try FileManager.default.removeItem(at: folder) }
        throw error
    }
    try await onDisk { try FileManager.default.removeItem(at: folder) }
}

@Test func backDuringPDFRead() async throws {
    try await withFolder { folder in
        let read = SlowDisk()
        let closed = Atomic(0)
        let cache = await TransferCache(in: folder, privacy: Privacy()) { stage in
            if stage == .readingPDF { read.hold() }
            if stage == .closedPDF { closed.add(1, ordering: .relaxed) }
        }
        let visit = Transfers(cache: cache) { _ in Source() }
        await visit.send(.open(try await intent("book.pdf")))
        let opening = try #require(await visit.takeOpening())
        defer { read.free.store(true, ordering: .relaxed) }
        let copy = Task { try await visit.sharePDF(opening) }
        try await eventually { read.writing.load(ordering: .relaxed) == 1 }
        await visit.send(.dismiss)
        #expect(await visit.state.phase == .idle)
        await #expect(throws: PDFShareFailure.cancelled) { try await copy.value }
        #expect(read.late.load(ordering: .relaxed) == false)
        #expect(closed.load(ordering: .relaxed) == 0)
        read.free.store(true, ordering: .relaxed)
        try await eventually { closed.load(ordering: .relaxed) == 1 }
        #expect(try await onDisk { try FileManager.default.contentsOfDirectory(atPath: cache.directory.path) }.isEmpty)
    }
}

private struct CheckedPrivacy: FilePrivacy {
    let check: @Sendable () throws -> Void
    func protect(_ url: URL) throws { try check() }
    func excludeFromBackup(_ url: URL) {}
}

@Test func warningDuringCleanup() async throws {
    try await withFolder { folder in
        let scan = SlowDisk()
        let parent = folder.appendingPathComponent("cache")
        let cache = await TransferCache(in: parent, privacy: CheckedPrivacy { scan.hold() })
        #expect(cache.cleanupWarning)
        try await onDisk { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false) }
        defer { scan.free.store(true, ordering: .relaxed) }
        let retry = Task { await cache.retryCleanup() }
        try await eventually { scan.writing.load(ordering: .relaxed) == 1 }
        #expect(cache.cleanupWarning)
        #expect(scan.late.load(ordering: .relaxed) == false)
        scan.free.store(true, ordering: .relaxed)
        await retry.value
        #expect(!cache.cleanupWarning)
    }
}

@Test func removalOutsideTask() async throws {
    try await withFolder { folder in
        let calls = Mutex<[Bool]>([])
        let cache = await TransferCache(in: folder, privacy: Privacy()) { stage in
            if stage == .removing {
                calls.withLock { $0.append(withUnsafeCurrentTask { $0 == nil }) }
            }
        }
        let visit = Transfers(cache: cache) { _ in Source() }
        await visit.send(.open(try await intent()))
        await visit.send(.dismiss)
        #expect(calls.withLock { $0 } == [true])
    }
}

@Test func maintenanceOutsideTask() async throws {
    try await withFolder { folder in
        let calls = Mutex<[Bool]>([])
        let privacy = CheckedPrivacy {
            let first = calls.withLock {
                $0.append(withUnsafeCurrentTask { $0 == nil })
                return $0.count == 1
            }
            if first { throw POSIXError(.EACCES) }
        }
        let cache = await TransferCache(in: folder, privacy: privacy)
        await cache.retryCleanup()
        #expect(calls.withLock { $0 } == [true, true])
    }
}

@Test func independentPDFReaders() async throws {
    try await withFolder { folder in
        let read = SlowDisk()
        let count = max(2, ProcessInfo.processInfo.activeProcessorCount)
        let cache = await TransferCache(in: folder, privacy: Privacy()) { stage in
            if stage == .readingPDF, read.writing.load(ordering: .relaxed) < count { read.hold() }
        }
        let file = try await intent("book.pdf")
        let visits = (0..<count).map { _ in Transfers(cache: cache) { _ in Source() } }
        for visit in visits { await visit.send(.open(file)) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { read.free.store(true, ordering: .relaxed) }
            for visit in visits {
                let opening = try #require(await visit.takeOpening())
                group.addTask { await visit.finish(try await visit.sharePDF(opening)) }
            }
            try await eventually { read.writing.load(ordering: .relaxed) == count }
            #expect(read.late.load(ordering: .relaxed) == false)
        }
        for visit in visits { await visit.send(.close) }
    }
}

@Test func sweepDuringCreation() async throws {
    try await withFolder { folder in
        let creation = SlowDisk()
        let cache = await TransferCache(in: folder, privacy: Privacy()) { stage in
            if stage == .created { creation.hold() }
        }
        let visit = Transfers(cache: cache) { _ in Source() }
        let file = try await intent()
        defer { creation.free.store(true, ordering: .relaxed) }
        let download = Task { await visit.send(.open(file)) }
        try await eventually { creation.writing.load(ordering: .relaxed) == 1 }
        try await onDisk { cache.retryCleanup(rescan: true) }
        #expect(creation.late.load(ordering: .relaxed) == false)
        creation.free.store(true, ordering: .relaxed)
        await download.value
        let opening = try #require(await visit.takeOpening())
        #expect(try await onDisk { try Data(contentsOf: opening.url) } == Data([1, 2]))
        await visit.send(.close)
    }
}

#if os(Linux)
@_silgen_name("dispatch_queue_get_label")
private func queueLabel(_ queue: OpaquePointer?) -> UnsafePointer<CChar>
#endif

@Test func closeBeforeFirstPDFRead() async throws {
    try await withFolder { folder in
        let refuse = Atomic(false)
        let privacy = CheckedPrivacy {
            if refuse.load(ordering: .relaxed) { throw POSIXError(.EACCES) }
        }
        let closed = Atomic(0)
        #if os(Linux)
        let label = Mutex<String?>(nil)
        #endif
        let cache = await TransferCache(in: folder, privacy: privacy) { stage in
            if stage == .closedPDF {
                #if os(Linux)
                label.withLock { $0 = String(cString: queueLabel(nil)) }
                #endif
                closed.add(1, ordering: .relaxed)
            }
        }
        let visit = Transfers(cache: cache) { _ in Source() }
        await visit.send(.open(try await intent("book.pdf")))
        let opening = try #require(await visit.takeOpening())
        refuse.store(true, ordering: .relaxed)
        await #expect(throws: PDFShareFailure.preparationFailed) { try await visit.sharePDF(opening) }
        try await eventually { closed.load(ordering: .relaxed) == 1 }
        #if os(Linux)
        #expect(label.withLock { $0 } == "tailterm.transfers.pdf")
        #endif
        await visit.send(.close)
    }
}

@Test func warningAfterDownloadPreparesCache() async throws {
    try await withFolder { folder in
        let parent = folder.appendingPathComponent("cache")
        let cache = await TransferCache(in: parent, privacy: Privacy())
        #expect(cache.cleanupWarning)
        try await onDisk { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false) }
        let visit = Transfers(cache: cache) { _ in Source() }
        _ = try await visit.preview(path("/a.png"))
        #expect(!cache.cleanupWarning)
        await visit.send(.close)
    }
}

@Test func cancelledCopyWarning() async throws {
    try await withFolder { folder in
        let pause = SlowDisk()
        defer { pause.free.store(true, ordering: .relaxed) }
        let cache = await TransferCache(in: folder, privacy: Privacy()) { stage in
            if stage == .renamed { pause.hold() }
        }
        let visit = Transfers(cache: cache) { _ in Source([Data([7])]) }
        let request = Task {
            try await visit.preview(path("/sample.png"), limit: 8) { _ in true }
        }
        try await eventually { pause.writing.load(ordering: .relaxed) == 1 }
        request.cancel()
        try await onDisk {
            let manager = FileManager.default
            let files = try manager.contentsOfDirectory(at: cache.directory, includingPropertiesForKeys: nil)
            let copy = try #require(files.first)
            try manager.removeItem(at: copy)
            try manager.createDirectory(at: copy, withIntermediateDirectories: false)
        }
        pause.free.store(true, ordering: .relaxed)
        await #expect(throws: TransferFailure.cancelled) { try await request.value }
        #expect(await visit.clearPreviews())
        #expect(cache.cleanupWarning)
        await visit.send(.close)
    }
}

@Test func renamedPreview() async throws {
    try await withFolder { folder in
        for end in [PreviewEnd.drop, .document, .close, .cancel] {
            let pause = SlowDisk(), removing = SlowDisk()
            defer {
                pause.free.store(true, ordering: .relaxed)
                removing.free.store(true, ordering: .relaxed)
            }
            let cache = await TransferCache(in: folder, privacy: Privacy()) { stage in
                if stage == .renamed { pause.hold() }
                if end == .cancel, stage == .removing { removing.hold() }
            }
            let visit = Transfers(cache: cache) { _ in Source([Data([7])]) }
            let request = Task {
                try await visit.preview(path("/sample.png"), limit: 8) { _ in true }
            }
            try await eventually { pause.writing.load(ordering: .relaxed) == 1 }
            let stop = Task {
                if end == .cancel { request.cancel() }
                else { await end.apply(to: visit) }
            }
            if end == .cancel { await stop.value }
            else { try await eventually { await visit.cleaningPreviews } }
            pause.free.store(true, ordering: .relaxed)
            await stop.value
            if end == .cancel {
                try await eventually { removing.writing.load(ordering: .relaxed) == 1 }
                let clear = Task { await visit.clearPreviews() }
                try await eventually { await visit.cleaningPreviews }
                let next = Task { try await visit.preview(path("/next.png")) }
                try await eventually { await visit.waitingForCleanup == 1 }
                next.cancel()
                removing.free.store(true, ordering: .relaxed)
                #expect(await clear.value == false)
                await #expect(throws: TransferFailure.cancelled) { try await next.value }
                #expect(removing.late.load(ordering: .relaxed) == false)
            }
            await #expect(throws: end.failure) { try await request.value }
            let names = try await onDisk { try FileManager.default.contentsOfDirectory(atPath: cache.directory.path) }
            #expect(names.isEmpty)
            #expect(pause.late.load(ordering: .relaxed) == false)
        }
    }
}

@Test func duplicatePDFShareIsRejectedBeforeAndDuringDelivery() async throws {
    try await withFolder { folder in
        let read = SlowDisk()
        defer { read.free.store(true, ordering: .relaxed) }
        let cache = await TransferCache(in: folder, privacy: Privacy()) { stage in
            if stage == .readingPDF, read.writing.load(ordering: .relaxed) == 0 { read.hold() }
        }
        let visit = Transfers(cache: cache) { _ in Source() }
        await visit.send(.open(try await intent("book.pdf")))
        let opening = try #require(await visit.takeOpening())
        let pending = Task { try await visit.sharePDF(opening) }

        try await eventually { read.writing.load(ordering: .relaxed) == 1 }
        #expect(await visit.state.sharing == .preparing)
        await #expect(throws: PDFShareFailure.unavailable) { try await visit.sharePDF(opening) }

        read.free.store(true, ordering: .relaxed)
        let delivery = try await pending.value
        #expect(await visit.state.sharing == .delivering)
        await #expect(throws: PDFShareFailure.unavailable) { try await visit.sharePDF(opening) }
        let files = try await onDisk { try FileManager.default.contentsOfDirectory(atPath: cache.directory.path) }
        #expect(Set(files) == Set([opening.url.lastPathComponent, delivery.url.lastPathComponent]))

        await visit.finish(delivery)
        #expect(await visit.state.sharing == .idle)
        let remaining = try await onDisk { try FileManager.default.contentsOfDirectory(atPath: cache.directory.path) }
        #expect(remaining == [opening.url.lastPathComponent])
        await visit.send(.close)
    }
}
