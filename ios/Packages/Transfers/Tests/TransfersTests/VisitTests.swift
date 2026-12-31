import FileBrowser
import FileListing
import Foundation
import Synchronization
import Testing
import Transfers

@Test func progressAndConfirmedEnd() async throws {
    let disk = try Disk()
    let last = Gate()
    let source = Source([Data([1]), Data([2, 3])], last: last)
    let visit = Transfers(cache: await disk.cache(), source: { _ in source })
    let file = try await intent(size: 2)
    let running = Task { await visit.send(.open(file)) }
    try await eventually { await last.count == 1 }
    let state = await visit.state
    #expect(state.name == "foto.png" && state.received == 3 && state.total == nil && state.fraction == nil)
    #expect(await visit.takeOpening() == nil)
    #expect(disk.files.count == 1 && disk.files.first?.hasSuffix(".part") == true)
    await last.release()
    await running.value
    let opening = try #require(await visit.takeOpening())
    #expect(try Data(contentsOf: opening.url) == Data([1, 2, 3]))
    #expect(await visit.state.total == nil)
    #expect(await visit.takeOpening() == nil)
    await visit.send(.dismiss)
    #expect(disk.files.isEmpty)
}

@Test func unknownAndShrinking() async throws {
    let emptyDisk = try Disk()
    let empty = Transfers(cache: await emptyDisk.cache(), source: { _ in Source([]) })
    await empty.send(.open(try await intent(size: 10)))
    #expect(await empty.state.phase == .ready)
    #expect(await empty.state.total == nil)
    await empty.send(.close)
    let disk = try Disk()
    for announced: UInt64? in [nil, 0, 100, 2] {
        let last = Gate()
        let visit = Transfers(cache: await disk.cache(), source: { _ in Source(last: last) })
        let file = try await intent(size: announced)
        let transfer = Task { await visit.send(.open(file)) }
        try await eventually { await last.count == 1 }
        let state = await visit.state
        #expect(state.received == 2)
        #expect(state.total == (announced == 0 ? nil : announced))
        #expect(state.phase == .downloading)
        if announced == 2 { #expect(state.fraction == 1) }
        await last.release()
        await transfer.value
        #expect(await visit.state.total == (announced == nil || announced == 0 ? nil : 2))
        await visit.send(.close)
    }
}

@Test func replaceAndCancel() async throws {
    let disk = try Disk()
    let last = Gate(), closing = Gate()
    let old = Source(last: last, closing: closing)
    let second = Source()
    let calls = Mutex<[RemotePath]>([])
    let visit = Transfers(cache: await disk.cache(), source: { target in
        calls.withLock { $0.append(target) }
        return target == path("/foto.png") ? old : second
    })
    let one = try await intent(), two = try await intent("dois.gif")
    let first = Task { await visit.send(.open(one)) }
    try await eventually { await last.count == 1 }
    let next = Task { await visit.send(.open(two)) }
    try await eventually { await closing.count == 1 }
    #expect(calls.withLock { $0 } == [one.destination])
    #expect(await visit.takeOpening() == nil)
    await closing.release()
    await first.value
    await next.value
    #expect(await visit.state.name == "dois.gif")
    #expect(disk.files.count == 1 && disk.files.first?.hasSuffix(".gif") == true)
    #expect(await old.closed == 1)
    await visit.send(.close)
    #expect(disk.files.isEmpty)
}

@Test func lastBlock() async throws {
    try await dropDuringChoice()
    try await dropDuringDismissCleanup()
    let disk = try Disk()
    for event: TransferEvent in [.dismiss, .close, .ended(.dropped), .ended(.identityMismatch)] {
        let last = Gate(), closing = Gate()
        let source = Source(last: last, closing: closing)
        let visit = Transfers(cache: await disk.cache(), source: { _ in source })
        let file = try await intent()
        let running = Task { await visit.send(.open(file)) }
        try await eventually { await last.count == 1 }
        let stop = Task { await visit.send(event) }
        try await eventually { await closing.count == 1 }
        let again = Task { await visit.send(event) }
        await closing.release()
        await running.value
        await stop.value
        await again.value
        #expect(await source.closed == 1)
        #expect(await visit.takeOpening() == nil)
        #expect(disk.files.isEmpty)
        switch event {
        case .ended(.dropped): #expect(await visit.state.phase == .failed(.dropped))
        case .ended(.identityMismatch): #expect(await visit.state.phase == .identityMismatch)
        case .close: #expect(await visit.state.phase == .closed)
        default: #expect(await visit.state.phase == .idle)
        }
    }
}

@Test func errorsAndRetry() async throws {
    try await retryAfterBrowserReconnect()
    try await staleReconnect()
    let disk = try Disk()
    let file = try await intent()
    for (error, expected): (FileError, TransferFailure) in [
        (.missing, .missing), (.permission, .permission), (.failed, .download), (.ended(.dropped), .dropped)
    ] {
        let calls = Mutex<[RemotePath]>([])
        let reconnects = Mutex(0)
        let visit = Transfers(cache: await disk.cache(), reconnect: { _ in
            reconnects.withLock { $0 += 1 }
            return .success(())
        }, source: { target in
            let first = calls.withLock { $0.append(target); return $0.count == 1 }
            return first ? Source([Data([9])], error: error) : Source()
        })
        await visit.send(.open(file))
        #expect(await visit.state.phase == .failed(expected))
        #expect(await visit.state.viewer == .image)
        #expect(disk.files.isEmpty)
        await visit.send(.retry)
        #expect(calls.withLock { $0 } == [file.destination, file.destination])
        #expect(reconnects.withLock { $0 } == (expected == .dropped ? 1 : 0))
        let opening = try #require(await visit.takeOpening())
        #expect(try Data(contentsOf: opening.url) == Data([1, 2]))
        await visit.send(.close)
    }
}

@Test func mismatchEndsVisit() async throws {
    try await staleMainResults()
    try await mismatchDuringChoice()
    try await previewEndsVisit()
    try await lateReadIdentity()
    let disk = try Disk()
    let opens = Mutex(0), ends = Mutex(0)
    let visit = Transfers(cache: await disk.cache(), identityChanged: { ends.withLock { $0 += 1 } }, source: { _ in
        opens.withLock { $0 += 1 }
        return Source(error: .ended(.identityMismatch))
    })
    let file = try await intent()
    await visit.send(.open(file))
    await visit.send(.retry)
    await visit.send(.open(file))
    #expect(await visit.state.phase == .identityMismatch)
    #expect(opens.withLock { $0 } == 1)
    #expect(ends.withLock { $0 } == 1)
    #expect(disk.files.isEmpty)
}
