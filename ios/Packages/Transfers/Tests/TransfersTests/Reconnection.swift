import FileBrowser
import FileListing
import Foundation
import Synchronization
import Testing
@testable import Transfers

func previewAfterBrowserReconnect() async throws {
    for pdf in [false, true] { try await reconnectBrowser(pdf: pdf) }
}

private func reconnectBrowser(pdf: Bool) async throws {
    let disk = try Disk()
    let old = Listing(size: nil, link: nil)
    let fresh = Source([Data([7, 8, 9])])
    let offline = Source([], error: .ended(.dropped))
    let active = Mutex<Source?>(nil)
    let opens = Mutex(0)
    let browser = FileBrowser(machine: 0) { _, _ in
        let first = opens.withLock { $0 += 1; return $0 == 1 }
        active.withLock { $0 = first ? Source() : fresh }
        return .success(first ? old : Listing(size: nil, link: nil))
    }
    let visit = Transfers(cache: await disk.cache(), reconnect: { _ in
        Issue.record("A preview must not reconnect the visit")
        return .failure(.dropped)
    }, source: { target in
        if target == path("/saved.png") { return Source() }
        return active.withLock { $0 } ?? offline
    })
    await browser.send(.start)
    if pdf {
        await visit.send(.open(try await intent("aberto.pdf")))
        #expect(await visit.takeOpening()?.viewer == .pdf)
    }
    let saved = try await visit.preview(path("/saved.png"))
    let before = await visit.state
    await old.drop()
    try await eventually { await browser.state.phase == .ended(.dropped) }
    active.withLock { $0 = nil }
    await visit.send(.ended(.dropped))
    let image = path("/interna.png")
    await #expect(throws: TransferFailure.dropped) { try await visit.preview(image) }
    #expect(opens.withLock { $0 } == 1)
    #expect(await visit.state == before)
    #expect(disk.files.count == (pdf ? 2 : 1))
    #expect(try Data(contentsOf: saved) == Data([1, 2]))

    await browser.send(.reconnect)
    #expect(await browser.state.phase == .ready)
    #expect(try await visit.preview(path("/saved.png")) == saved)
    let url = try await visit.preview(image)
    #expect(try Data(contentsOf: url) == Data([7, 8, 9]))
    #expect(await fresh.closed == 1)
    #expect(await visit.state == before)
    try await eventually { await offline.closed == 1 }
    #expect(opens.withLock { $0 } == 2)
    await visit.send(.close)
    await browser.send(.close)
    #expect(disk.files.isEmpty)
}

// Both orders leave the most recent choice in effect while the old
// reconnect is still unwinding.
func dropDuringChoice() async throws {
    let a = try await intent("a.png"), b = try await intent("b.pdf", size: 23)
    for choice: TransferEvent in [.open(b), .dismiss, .close] {
        for dropFirst in [false, true] {
            let disk = try Disk()
            let gate = Gate(), settled = Gate()
            let reads = Mutex<[RemotePath]>([])
            let connected = Mutex(false)
            let visit = Transfers(cache: await disk.cache(), reconnect: { _ in
                await gate.wait()
                if Task.isCancelled {
                    await settled.release()
                    return .success(())
                }
                connected.withLock { $0 = true }
                return .success(())
            }, source: { path in
                reads.withLock { $0.append(path) }
                return connected.withLock { $0 } ? Source() : Source(error: .ended(.dropped))
            })
            await visit.send(.open(a))
            let retry = Task { await visit.send(.retry) }
            try await eventually { await gate.count == 1 }
            let drop = TransferEvent.ended(.dropped)
            await visit.send(dropFirst ? drop : choice)
            await visit.send(dropFirst ? choice : drop)
            await retry.value
            #expect(await gate.count == 1)
            await gate.release()
            await settled.wait()
            let closing: Bool = if case .close = choice { true } else { false }
            let state = await visit.state
            #expect(!connected.withLock { $0 })
            if case .open = choice {
                #expect(state.phase == .failed(.dropped))
                #expect(state.attempt == 3)
                #expect(state.name == "b.pdf" && state.viewer == .pdf && state.total == 23)
                await visit.send(.retry)
                #expect(reads.withLock { $0.last } == b.destination)
                #expect(await visit.takeOpening()?.viewer == .pdf)
            } else {
                #expect(state.phase == (closing ? .closed : .idle))
                #expect(!state.canRetry)
                await visit.send(.retry)
                #expect(reads.withLock { $0 } == [a.destination])
            }
            await visit.send(.close)
            #expect(disk.files.isEmpty)
        }
    }
}

func dropDuringDismissCleanup() async throws {
    try await withFolder { folder in
        let deleting = SlowDisk()
        defer { deleting.free.store(true, ordering: .relaxed) }
        let cache = await TransferCache(in: folder, privacy: Privacy()) { stage in
            if stage == .removing { deleting.hold() }
        }
        let last = Gate()
        let visit = Transfers(cache: cache) { _ in Source(last: last) }
        let file = try await intent()
        let open = Task { await visit.send(.open(file)) }
        try await eventually { await last.count == 1 }
        let dismiss = Task { await visit.send(.dismiss) }
        try await eventually { deleting.writing.load(ordering: .relaxed) == 1 }
        var updates = await visit.states().makeAsyncIterator()
        #expect(await updates.next()?.phase == .cancelling)
        let drop = Task { await visit.send(.ended(.dropped)) }
        #expect(await updates.next()?.phase == .cancelling)
        deleting.free.store(true, ordering: .relaxed)
        await drop.value
        await dismiss.value
        await open.value
        #expect(await visit.state.phase == .idle)
        await visit.send(.close)
    }
}

func mismatchDuringChoice() async throws {
    let a = try await intent("a.png"), b = try await intent("b.pdf")
    for choice: TransferEvent in [.dismiss, .open(b), .close] {
        for mismatchFirst in [false, true] {
            let disk = try Disk()
            let gate = Gate()
            let ends = Mutex(0), opens = Mutex(0)
            let notify = Mutex<(@Sendable (VisitWait?) async -> Void)?>(nil)
            let visit = Transfers(cache: await disk.cache(), reconnect: { update in
                notify.withLock { $0 = update }
                await gate.wait()
                return .failure(.identityMismatch)
            }, identityChanged: { ends.withLock { $0 += 1 } }, source: { _ in
                opens.withLock { $0 += 1 }
                return Source(error: .ended(.dropped))
            })
            await visit.send(.open(a))
            let retry = Task { await visit.send(.retry) }
            try await eventually { await gate.count == 1 }
            let closedFirst: Bool = if case .close = choice { !mismatchFirst } else { false }
            let expected: TransferState.Phase = closedFirst ? .closed : .identityMismatch
            let reopened: Bool = if case .open = choice { !mismatchFirst } else { false }
            if mismatchFirst {
                await gate.release()
                await retry.value
                await visit.send(choice)
            } else {
                await visit.send(choice)
                await retry.value
                #expect(await gate.count == 1)
                await gate.release()
                if !closedFirst { try await eventually { ends.withLock { $0 == 1 } } }
            }
            #expect(await visit.state.phase == expected)
            let lateWait = try #require(notify.withLock { $0 })
            await lateWait(.vpn)
            await visit.send(.retry)
            await visit.send(.open(b))
            #expect(await visit.state.phase == expected)
            #expect(await !visit.state.canRetry)
            #expect(ends.withLock { $0 } == (closedFirst ? 0 : 1))
            #expect(opens.withLock { $0 } == (reopened ? 2 : 1))
            #expect(disk.files.isEmpty)
        }
    }
}

// The old transport can finish a read even after close has returned.
private actor LateRead: TransferSource {
    let gate = Gate()
    let failure: FileError?
    private(set) var closed = false
    init(_ failure: FileError?) { self.failure = failure }
    func read() async throws(FileError) -> TransferBlock {
        await gate.wait()
        if let failure { throw failure }
        return .end
    }
    func close() { closed = true }
}

func lateReadIdentity() async throws {
    let a = try await intent("a.png"), b = try await intent("b.pdf")
    for auxiliary in [false, true] {
        let choices: [TransferEvent] = auxiliary ? [.dismiss, .close] : [.dismiss, .open(b), .close]
        for choice in choices {
            let disk = try Disk()
            let old = LateRead(.ended(.identityMismatch))
            let ends = Mutex(0), opens = Mutex(0)
            let visit = Transfers(cache: await disk.cache(), identityChanged: { ends.withLock { $0 += 1 } }) { _ in
                let first = opens.withLock { $0 += 1; return $0 == 1 }
                if first { return old }
                return Source()
            }
            let request = Task {
                if auxiliary { await #expect(throws: TransferFailure.cancelled) { try await visit.preview(a.destination) } }
                else { await visit.send(.open(a)) }
            }
            try await eventually { await old.gate.count == 1 }
            if auxiliary { await visit.cancelPreviews() }
            let action = Task { await visit.send(choice) }
            await request.value
            try await eventually { await old.closed }
            let closed: Bool = if case .close = choice { true } else { false }
            if closed { await action.value }
            await old.gate.release()
            await action.value
            if !closed { try await eventually { ends.withLock { $0 } == 1 } }
            await visit.send(.open(b))
            #expect(await visit.state.phase == (closed ? .closed : .identityMismatch))
            #expect(ends.withLock { $0 } == (closed ? 0 : 1))
            #expect(opens.withLock { $0 } == 1)
            #expect(disk.files.isEmpty)
        }
    }
}

func stalePreviewFailure() async throws {
    let disk = try Disk()
    let old = LateRead(.ended(.dropped))
    let reads = Mutex(0), sibling = Gate()
    let visit = Transfers(cache: await disk.cache()) { target in
        if target == path("/loading.png") { return Source(last: sibling) }
        if target == path("/offline.png") { return Source([], error: .ended(.dropped)) }
        if reads.withLock({ $0 += 1; return $0 == 1 }) { return old }
        return Source()
    }
    let image = path("/interna.png")
    let previous = Task { try await visit.preview(image) }
    try await eventually { await old.gate.count == 1 }
    await visit.send(.ended(.dropped))
    await #expect(throws: TransferFailure.dropped) { try await previous.value }
    await visit.send(.open(try await intent("atual.pdf")))
    let pdf = try #require(await visit.takeOpening())
    let new = try await visit.preview(image)
    await old.gate.release()
    try await eventually { await visit.activePreviews == 0 }
    let loading = Task { try await visit.preview(path("/loading.png")) }
    try await eventually { await sibling.count == 1 }
    await #expect(throws: TransferFailure.dropped) { try await visit.preview(path("/offline.png")) }
    await sibling.release()
    let loaded = try await loading.value
    #expect(try Data(contentsOf: loaded) == Data([1, 2]))
    #expect(try await visit.preview(image) == new)
    #expect(await visit.state.opened == pdf)
    #expect(disk.files.count == 3)
    await visit.send(.close)
    #expect(disk.files.isEmpty)
}

// The previous download finished writing, but the caller has not yet
// received its URL. The cleanup must join that job and unlink the file.
func previewAcrossCleanup() async throws {
    let borrowed = path("/ready.png")
    let path = path("/interna.png")
    for exit: PreviewEnd? in [nil, .document, .cancel, .close, .identity, .drop] {
        let disk = try Disk()
        let gate = Gate(), calls = Mutex(0)
        let visit = Transfers(cache: await disk.cache()) { target in
            if target != borrowed { calls.withLock { $0 += 1 } }
            return Source()
        }
        let ready = try await visit.preview(borrowed)
        let pending = await visit.cache.download(path, source: visit.source)
        let old = try pending.result.get()
        await visit.holdPending(path, result: pending, gate: gate)
        let cleanup = Task { await visit.send(.ended(.dropped)) }
        try await eventually { await visit.cleaningPreviews }
        let fresh = Task { try await visit.preview(path) }
        try await eventually { await visit.waitingForCleanup == 1 }
        #expect(calls.withLock { $0 } == 1)
        let leave = Task { await exit?.apply(to: visit) }
        if exit != nil {
            try await eventually { await visit.waitingForCleanup == 0 }
        }
        await gate.release()
        await cleanup.value
        await leave.value
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: ready.path) == (exit == nil || exit == .drop))
        if exit == nil {
            let new = try await fresh.value
            #expect(try Data(contentsOf: new) == Data([1, 2]))
            #expect(calls.withLock { $0 } == 2)
        } else {
            let reason = try #require(exit?.failure)
            await #expect(throws: reason) { try await fresh.value }
            #expect(calls.withLock { $0 } == 1)
            #expect(disk.files.count == (exit == .drop ? 1 : 0))
            if exit == .document {
                _ = try await visit.preview(path)
                #expect(calls.withLock { $0 } == 2)
            }
        }
        await visit.send(.close)
        #expect(disk.files.isEmpty)
    }
}

func retryAfterBrowserReconnect() async throws {
    let disk = try Disk()
    let old = Listing(size: nil, link: nil)
    let available = Mutex(false), dials = Mutex(0), reconnects = Mutex(0)
    let reads = Mutex<[RemotePath]>([])
    let browser = FileBrowser(machine: 0) { _, _ in
        let first = dials.withLock { $0 += 1; return $0 == 1 }
        available.withLock { $0 = true }
        return .success(first ? old : Listing(size: nil, link: nil))
    }
    let visit = Transfers(cache: await disk.cache(), reconnect: { _ in
        reconnects.withLock { $0 += 1 }
        if !available.withLock({ $0 }) { await browser.send(.reconnect) }
        return .success(())
    }) { target in
        reads.withLock { $0.append(target) }
        return available.withLock { $0 } ? Source([Data([5])]) : Source([], error: .ended(.dropped))
    }
    let file = try await intent("atlas.pdf")
    await browser.send(.start)
    await old.drop()
    try await eventually { await browser.state.phase == .ended(.dropped) }
    available.withLock { $0 = false }
    await visit.send(.ended(.dropped))
    await #expect(throws: TransferFailure.dropped) { try await visit.preview(path("/foto.png")) }
    await visit.send(.dismiss)
    await visit.send(.open(file))
    #expect(await visit.state.phase == .failed(.dropped))
    #expect(dials.withLock { $0 } == 1)
    await browser.send(.reconnect)
    await visit.send(.retry)
    let opened = try #require(await visit.takeOpening())
    #expect(try Data(contentsOf: opened.url) == Data([5]))
    #expect(reads.withLock { $0 } == [path("/foto.png"), file.destination, file.destination])
    #expect(reconnects.withLock { $0 } == 1)
    #expect(dials.withLock { $0 } == 2)
    await visit.send(.close)
    await browser.send(.close)
    #expect(disk.files.isEmpty)
}

func staleReconnect() async throws {
    let a = try await intent("a.png"), b = try await intent("b.pdf")
    for result: Result<Void, VisitEnd> in [.success(()), .failure(.dropped)] {
        let disk = try Disk()
        let gate = Gate(), attempts = Mutex(0), reads = Mutex<[RemotePath]>([])
        let visit = Transfers(cache: await disk.cache(), reconnect: { _ in
            attempts.withLock { $0 += 1 }
            await gate.wait()
            return result
        }) { path in
            let count = reads.withLock { $0.append(path); return $0.count }
            if count == 1 { return Source(error: .ended(.dropped)) }
            if count == 2 { return Source(error: .missing) }
            return Source()
        }
        await visit.send(.open(a))
        let retry = Task { await visit.send(.retry) }
        try await eventually { await gate.count == 1 }
        defer { Task { await gate.release() } }
        let replace = Task { await visit.send(.open(b)) }
        try await eventually { await visit.state.phase == .failed(.missing) }
        await replace.value
        await gate.release()
        await retry.value
        #expect(await visit.state.name == "b.pdf")
        #expect(await visit.state.phase == .failed(.missing))
        await visit.send(.retry)
        #expect(attempts.withLock { $0 } == 1)
        #expect(reads.withLock { $0 } == [a.destination, b.destination, b.destination])
        #expect(await visit.takeOpening()?.viewer == .pdf)
        await visit.send(.close)
        #expect(disk.files.isEmpty)
    }
}

func previewEndsVisit() async throws {
    let disk = try Disk()
    let ends = Mutex(0), opens = Mutex(0)
    let visit = Transfers(cache: await disk.cache(), identityChanged: { ends.withLock { $0 += 1 } }) { _ in
        let first = opens.withLock { $0 += 1; return $0 == 1 }
        return first ? Source() : Source(error: .ended(.identityMismatch))
    }
    await visit.send(.open(try await intent("atlas.pdf")))
    #expect(await visit.takeOpening()?.viewer == .pdf)
    await #expect(throws: TransferFailure.identityMismatch) { try await visit.preview(path("/foto.png")) }
    #expect(await visit.state.phase == .identityMismatch)
    #expect(ends.withLock { $0 } == 1)
    #expect(disk.files.isEmpty)
    await visit.send(.open(try await intent()))
    #expect(opens.withLock { $0 } == 2)
}
