import FileBrowser
import FileListing
import Foundation
import Synchronization
import Testing
@testable import Transfers

enum PreviewEnd: CaseIterable {
    case drop, document, cancel, close, identity

    var failure: TransferFailure {
        switch self {
        case .drop: .dropped
        case .document, .cancel, .close: .cancelled
        case .identity: .identityMismatch
        }
    }

    func apply(to visit: Transfers) async {
        switch self {
        case .drop: await visit.send(.ended(.dropped))
        case .document, .cancel: await visit.cancelPreviews()
        case .close: await visit.send(.close)
        case .identity: await visit.send(.ended(.identityMismatch))
        }
    }
}

// Fill all four slots before queueing two more requests. Bound the join so
// a missing continuation wakeup is an assertion failure, not a hung suite.
func previewEndMatrix() async throws {
    for end in PreviewEnd.allCases {
        for readFirst in (end == .drop ? [false, true] : [false]) {
            let disk = try Disk()
            let gate = Gate(), calls = Mutex(0)
            let visit = Transfers(cache: await disk.cache()) { target in
                if target == path("/ready.png") { return Source() }
                calls.withLock { $0 += 1 }
                return Source(error: .ended(.dropped), last: gate)
            }
            let ready = try await visit.preview(path("/ready.png"))
            let requests = (0..<6).map { n in
                Task { try await visit.preview(path("/\(n).png")) }
            }
            try await eventually { await gate.count == 4 }
            try await eventually { await visit.queuedPreviews == 2 }
            if readFirst {
                await gate.release()
                for request in requests {
                    await #expect(throws: TransferFailure.dropped) { try await request.value }
                }
            }
            let finished = Mutex(false)
            let cleanup = Task {
                await end.apply(to: visit)
                finished.withLock { $0 = true }
            }
            try await eventually { finished.withLock { $0 } }
            await cleanup.value
            for request in requests {
                await #expect(throws: end.failure) { try await request.value }
            }
            #expect(calls.withLock { $0 } == (readFirst ? 6 : 4))
            try await eventually { await visit.activePreviews == 0 }
            if end == .drop {
                #expect(try Data(contentsOf: ready) == Data([1, 2]))
                #expect(try await visit.preview(path("/ready.png")) == ready)
                await visit.cancelPreviews()
            }
            #expect(disk.files.isEmpty)
            await visit.send(.close)
        }
    }
}

extension Transfers {
    var queuedPreviews: Int { previews.waiting.count }
    var activePreviews: Int { previews.active }
    var cleaningPreviews: Bool { previews.draining != nil }
    var waitingForCleanup: Int { previews.afterCleanup.count }

    // The slot has been granted but the resumed task cannot run until this
    // actor turn ends. The other three slots stand for unrelated channels.
    func reservePool() { previews.active = 4 }
    func grantThenCancel() -> Task<Void, Never> {
        previews.releaseSlot()
        return retirePreviews()
    }
    func holdPending(_ path: RemotePath, result: Download, gate: Gate) {
        previews.tasks[path] = Task { await gate.wait(); return result }
    }
}

func grantAcrossBatches() async throws {
    let disk = try Disk()
    let visit = Transfers(cache: await disk.cache()) { _ in
        Issue.record("A retired request started reading")
        return Source()
    }
    await visit.reservePool()
    let queued = Task { try await visit.preview(path("/old.png")) }
    try await eventually { await visit.queuedPreviews == 1 }
    await visit.grantThenCancel().value
    await #expect(throws: TransferFailure.cancelled) { try await queued.value }
    #expect(await visit.activePreviews == 3)
    await visit.send(.close)
    #expect(disk.files.isEmpty)
}

// A VPN prompt belongs to the main reconnect. It cannot end a preview.
// A file failure is local to the job that actually tried to read it.
func vpnAndFileErrors() async throws {
    let disk = try Disk()
    let prompt = Mutex<(@Sendable (VisitWait?) async -> Void)?>(nil)
    let retryGate = Gate(), reads = Gate(), old = Gate()
    let primary = try await intent("atlas.pdf")
    let visit = Transfers(cache: await disk.cache(), reconnect: { update in
        prompt.withLock { $0 = update }
        await retryGate.wait()
        return .failure(.cancelled)
    }) { target in
        switch target {
        case primary.destination: return Source([], error: .ended(.dropped))
        case path("/ready.png"): return Source()
        case path("/missing.png"): return Source(error: .missing, last: reads)
        case path("/permission.png"): return Source(error: .permission)
        case path("/failed.png"): return Source(error: .failed)
        default: return Source(last: reads)
        }
    }
    await visit.send(.open(primary))
    let retry = Task { await visit.send(.retry) }
    try await eventually { await retryGate.count == 1 }
    let report = try #require(prompt.withLock { $0 })
    await visit.holdPending(path("/old.png"), result: Download(result: .failure(.cancelled)), gate: old)
    let cleanup = Task { await visit.cancelPreviews() }
    try await eventually { await visit.cleaningPreviews }
    let ready = Task { try await visit.preview(path("/ready.png")) }
    try await eventually { await visit.waitingForCleanup == 1 }
    await report(.vpn)
    #expect(await visit.state.phase == .waiting(.vpn))
    #expect(await visit.waitingForCleanup == 1)
    await old.release()
    await cleanup.value
    let delivered = try await ready.value
    await report(nil)
    let missing = Task { try await visit.preview(path("/missing.png")) }
    try await eventually { await reads.count == 1 }
    let others = (0..<5).map { n in Task { try await visit.preview(path("/\(n).png")) } }
    try await eventually { await reads.count == 4 }
    try await eventually { await visit.queuedPreviews == 2 }
    await report(.vpn)
    #expect(await visit.state.phase == .waiting(.vpn))
    #expect(await visit.queuedPreviews == 2)
    #expect(await visit.activePreviews == 4)
    await reads.release()
    await #expect(throws: TransferFailure.missing) { try await missing.value }
    for other in others { _ = try await other.value }
    await #expect(throws: TransferFailure.permission) { try await visit.preview(path("/permission.png")) }
    await #expect(throws: TransferFailure.download) { try await visit.preview(path("/failed.png")) }
    #expect(try Data(contentsOf: delivered) == Data([1, 2]))
    #expect(try await visit.preview(path("/ready.png")) == delivered)
    await retryGate.release()
    await retry.value
    await visit.send(.close)
    #expect(disk.files.isEmpty)

    let full = await TransferCache(in: disk.base, privacy: Privacy(fail: "space"))
    let noSpace = Transfers(cache: full) { _ in Source() }
    await #expect(throws: TransferFailure.noSpace) { try await noSpace.preview(path("/full.png")) }
    await noSpace.send(.close)
    #expect(disk.files.isEmpty)
}

// Inject the exact result the disk worker would return just before a
// replacement or close wins the actor. No timing window or real host needed.
func staleMainResults() async throws {
    let disk = try Disk()
    let cache = await disk.cache()
    let ends = Mutex(0)
    let visit = Transfers(cache: cache, identityChanged: { ends.withLock { $0 += 1 } }) { _ in Source() }
    let a = try await intent("a.png"), b = try await intent("b.pdf")
    let old = await cache.download(a.destination, source: { _ in Source() })
    let url = try old.result.get()
    let original = await visit.generation
    await visit.send(.open(b))
    await visit.finishDownload(old, file: a, id: original)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    #expect(await visit.takeOpening()?.viewer == .pdf)
    await visit.send(.close)
    await visit.finishDownload(Download(result: .failure(.identityMismatch)), file: a, id: original)
    #expect(await visit.state.phase == .closed)
    #expect(ends.withLock { $0 } == 0)
    #expect(disk.files.isEmpty)
}

private extension Transfers {
    func identityAfterClose(_ path: RemotePath) async throws(TransferFailure) -> URL {
        let gate = Gate()
        holdPending(path, result: Download(result: .failure(.identityMismatch)), gate: gate)
        // The caller joins the job before either task can enter this actor.
        Task { await send(.close) }
        Task {
            while !terminal { await Task.yield() }
            await gate.release()
        }
        return try await preview(path)
    }
}

func previewIdentityAfterClose() async throws {
    let disk = try Disk()
    let visit = Transfers(cache: await disk.cache(), identityChanged: {
        Issue.record("A closed visit reported another end")
    }) { _ in Source() }
    await #expect(throws: TransferFailure.cancelled) {
        try await visit.identityAfterClose(path("/old.png"))
    }
    #expect(await visit.state.phase == .closed)
    #expect(disk.files.isEmpty)
}

func previewMainDrop() async throws {
    let disk = try Disk()
    let main = try await intent("atlas.pdf")
    let gate = Gate()
    let visit = Transfers(cache: await disk.cache()) { target in
        if target == main.destination { return Source(error: .ended(.dropped)) }
        return Source(last: target == path("/ready.png") ? nil : gate)
    }
    let delivered = try await visit.preview(path("/ready.png"))
    let reading = Task { try await visit.preview(path("/pending.png")) }
    try await eventually { await gate.count == 1 }
    await visit.send(.open(main))
    await #expect(throws: TransferFailure.dropped) { try await reading.value }
    #expect(await visit.state.phase == .failed(.dropped))
    #expect(try Data(contentsOf: delivered) == Data([1, 2]))
    await visit.send(.close)
    #expect(disk.files.isEmpty)
}
