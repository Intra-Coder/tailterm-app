import Access
import AccessTesting
import FileBrowser
import Foundation
import Machines
@testable import SFTPTransfers
import Synchronization
import Testing
import Transfers

@Test func timedOutSFTPOpenDoesNotHoldTheNextDownload() async throws {
    try await withFolder { folder in
        let open = Gate(), deadline = Gate(), closed = Gate()
        defer { Task { await open.release(); await deadline.release() } }
        let handle = LateDownload(closed: closed)
        let held = SFTPSource(closeDeadline: { await deadline.wait() }) {
            await open.wait()
            return handle
        }
        let visit = Transfers(cache: await TransferCache(in: folder, privacy: Privacy())) { target in
            if target == path("/anterior.png") { return held }
            return Source()
        }
        let first = try await intent("anterior.png")
        let next = try await intent("seguinte.png")
        let downloading = Task { await visit.send(.open(first)) }
        try await eventually { await open.count == 1 }
        await visit.send(.dismiss)
        await downloading.value
        #expect(await visit.state.phase == .idle)
        #expect(try await onDisk { try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("remote-files").path) }.isEmpty)

        let resumed = Task { await visit.send(.open(next)) }
        try await eventually { await visit.state.phase == .waitingForPrevious }
        await deadline.release()
        try await eventually { await visit.state.phase == .ready }
        #expect(await open.count == 1)
        await resumed.value
        await open.release()
        await closed.wait()
        #expect(handle.reads.load(ordering: .relaxed) == 0)
        await visit.send(.close)
    }
}

@Test func sftpDeadlineReleasesAStuckClose() async throws {
    let deadline = Gate(), returned = Gate()
    let handle = HeldDownloadClose()
    defer {
        handle.release.signal()
        Task { await deadline.release() }
    }
    let source = SFTPSource(closeDeadline: { await deadline.wait() }) { handle }
    let reading = Task { try await source.read() }
    try await eventually { handle.entered.load(ordering: .relaxed) }
    let closing = Task {
        await source.close()
        await returned.release()
    }
    try await eventually { await source.closed }
    await deadline.release()
    try await eventually {
        await returned.isOpen
    }
    await #expect(throws: FileError.ended(.cancelled)) { try await reading.value }
    await closing.value
    #expect(handle.closed.load(ordering: .relaxed) == false)
}

private final class HeldDownloadClose: DownloadHandle {
    let entered = Atomic(false)
    let closed = Atomic(false)
    let release = DispatchSemaphore(value: 0)

    func next() async throws(FileChannelError) -> (bytes: [UInt8], last: Bool) { ([1], true) }

    func close() {
        entered.store(true, ordering: .relaxed)
        _ = release.wait(timeout: .now() + .seconds(15))
        closed.store(true, ordering: .relaxed)
    }
}

private final class LateDownload: DownloadHandle {
    let reads = Atomic(0)
    let closed: Gate

    init(closed: Gate) { self.closed = closed }

    func next() async throws(FileChannelError) -> (bytes: [UInt8], last: Bool) {
        reads.add(1, ordering: .relaxed)
        return ([], true)
    }

    func close() { Task { await closed.release() } }
}

@Test func replacementNotifiesBeforePublishingAndKeepsReadyImage() async throws {
    try await withFolder { folder in
        let first = try await channels([1, 2])
        let second = try await channels([3, 4])
        let slot = SFTPTransferLink()
        let visit = Transfers(cache: await TransferCache(in: folder, privacy: Privacy()), source: slot.adapter.source)
        let image = try await intent("foto.png")
        let end = Gate()
        defer { Task { await end.release() } }
        let ends = Mutex<[LinkEnd]>([])

        #expect(await slot.replace(with: first, endingPrevious: .closed, for: visit))
        await visit.send(.open(image))
        let state = await visit.state
        let install = Task {
            await slot.replace(with: second, endingPrevious: .failed(.dropped), for: visit) { reason in
                ends.withLock { $0.append(reason) }
                await end.wait()
            }
        }
        try await eventually { await end.count == 1 }
        await #expect(throws: TransferFailure.dropped) { try await visit.preview(image.destination) }
        #expect(await visit.state == state)
        await end.release()
        #expect(await install.value)
        await first.close()
        #expect(ends.withLock { $0 } == [.failed(.dropped)])
        #expect(await visit.state == state)

        let opening = try #require(await visit.takeOpening())
        let preview = try await visit.preview(image.destination)
        // Read on a separate disk queue, outside a Swift task.
        let bytes = await withCheckedContinuation { reply in
            DispatchQueue.global().async {
                reply.resume(returning: [opening.url, preview].map { try? Data(contentsOf: $0) })
            }
        }
        #expect(bytes == [Data([1, 2]), Data([3, 4])])
        await slot.invalidate()
        await visit.send(.close)
        await second.close()
    }
}

private func channels(_ data: [UInt8]) async throws -> FileChannels {
    let access = TestAccess()
    access.transport.script.files["/foto.png"] = .file(data)
    let target = Target(machine: try #require(MachineID("sample")), loginUser: "reader", mark: nil)
    return try await access.connect(target, purpose: .files, ui: TestUI()).openFiles()
}
