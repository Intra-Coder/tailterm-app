import Synchronization
import Testing
@testable import Shell

/// Opens once, for everyone who waits. Cancelling who waits does not open it.
final class Gate: Sendable {
    private let state = Mutex<(open: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))
    func open() {
        let waiting = state.withLock { state in
            defer { state = (true, []) }
            return state.waiting
        }
        for waiter in waiting { waiter.resume() }
    }
    func wait() async {
        await withCheckedContinuation { waiter in
            let open = state.withLock { state in
                if !state.open { state.waiting.append(waiter) }
                return state.open
            }
            if open { waiter.resume() }
        }
    }
}

private final class ScriptedPTY: PTY {
    struct State {
        var sent: [PTYWrite] = []
        var inFlight = 0, mostInFlight = 0, closings = 0
        var broken = false
    }
    let state = Mutex(State())
    let output = AsyncStream<PTYEvent>.makeStream()
    let gate = Gate()

    func read() async -> PTYEvent? {
        for await event in output.stream { return event }
        return nil
    }
    private func take(_ write: PTYWrite) async throws {
        state.withLock {
            $0.inFlight += 1
            $0.mostInFlight = max($0.mostInFlight, $0.inFlight)
        }
        await gate.wait()
        try state.withLock {
            $0.inFlight -= 1
            if $0.broken { throw CancellationError() }
            $0.sent.append(write)
        }
    }
    func send(_ bytes: [UInt8]) async throws { try await take(.bytes(bytes)) }
    func resize(_ grid: Grid) async throws { try await take(.resize(grid)) }
    func close() async {
        state.withLock { $0.closings += 1 }
        gate.open()
    }
    var closed: Int { state.withLock { $0.closings } }
}

private func until(isolation: isolated (any Actor)? = #isolation, _ condition: () async -> Bool) async {
    while await !condition() {
        // The time limit cancels the test. Without this it would spin for ever and starve the others.
        guard !Task.isCancelled else { Issue.record("never happened"); return }
        await Task.yield()
    }
}

@Test(.timeLimit(.minutes(1))) func everythingBeforeTheReason() async {
    let pty = ScriptedPTY()
    let owner = SessionOwner(pty)
    let long = (0..<10_000).map { UInt8(65 + $0 % 26) }
    for event in [PTYEvent.stdout(long), .stderr([33]), .stdout([34]), .ended(.remoteExit(3))] {
        pty.output.continuation.yield(event)
    }
    owner.start { false }
    var seen: [UInt8] = []
    while case .output(let bytes)? = await owner.session.next() { seen += bytes }
    #expect(seen == long + [33, 34])
    #expect(await owner.session.next() == .ended(.remoteExit(3)))
    await until { pty.closed > 0 }
    #expect(pty.closed == 1)
}

/// The Machine left while keys were still on their way. The exit is the reason, not a drop.
@Test(.timeLimit(.minutes(1))) func aKeyLeftBehindKeepsTheReason() async throws {
    let pty = ScriptedPTY()
    let owner = SessionOwner(pty)
    let lease = await owner.move(to: SceneID())
    pty.state.withLock { $0.broken = true }
    pty.gate.open()
    owner.start { false }
    for _ in 0..<3 {
        try await owner.session.write(.enter, lease: lease)
        for _ in 0..<50 { await Task.yield() }
    }
    pty.output.continuation.yield(.stderr([88]))
    pty.output.continuation.yield(.ended(.remoteExit(7)))
    #expect(await owner.session.next() == .output([88]))
    #expect(await owner.session.next() == .ended(.remoteExit(7)))
    #expect(pty.state.withLock { $0.sent } == [])
}

@Test(.timeLimit(.minutes(1))) func oneWriteAtATimeAndTheLastGrid() async throws {
    let pty = ScriptedPTY()
    let owner = SessionOwner(pty)
    let lease = await owner.move(to: SceneID())
    owner.start { true }
    try await owner.session.write(.escape, lease: lease)
    await until { pty.state.withLock { $0.inFlight } == 1 }
    try await owner.session.write(.tab, lease: lease)
    for columns in 81...90 { try await owner.session.resize(Grid(columns: columns), lease: lease) }
    guard case .ready(let safe) = try await owner.session.preparePaste("a", lease: lease) else {
        Issue.record("no paste"); return
    }
    try await owner.session.paste(safe, lease: lease)
    for _ in 0..<100 { await Task.yield() }
    pty.gate.open()
    await until { pty.state.withLock { $0.sent.count } == 4 }
    #expect(pty.state.withLock { $0.sent } == [
        .bytes(esc), .bytes([9]), .resize(Grid(columns: 90)), .bytes(bytes("\u{1b}[200~a\u{1b}[201~")),
    ])
    #expect(pty.state.withLock { $0.mostInFlight } == 1)
    await owner.session.close()
}

/// The transport already has a key that waits for room, and nobody can take it back. The next window gets
/// the Session after it left, and what waited behind it never leaves.
@Test(.timeLimit(.minutes(1))) func theNextWindowWaitsForTheWriteOnItsWay() async throws {
    let pty = ScriptedPTY()
    let owner = SessionOwner(pty)
    let old = await owner.move(to: SceneID())
    owner.start { false }
    try await owner.session.write(.escape, lease: old)
    await until { pty.state.withLock { $0.inFlight } == 1 }
    try await owner.session.write(.tab, lease: old)
    let granted = Mutex(false)
    let moving = Task {
        let lease = await owner.move(to: SceneID())
        #expect(pty.state.withLock { $0.sent } == [.bytes([27])], "A key of the old window was still to leave")
        granted.withLock { $0 = true }
        return lease
    }
    // The old one is refused at once, long before the other gets it.
    await until { (try? await owner.session.write(.tab, lease: old)) == nil }
    for _ in 0..<200 { await Task.yield() }
    #expect(!granted.withLock { $0 })
    pty.gate.open()
    try await owner.session.write(.enter, lease: await moving.value)
    await until { pty.state.withLock { $0.sent.count } == 2 }
    #expect(pty.state.withLock { $0.sent } == [.bytes([27]), .bytes([13])])
    await owner.session.close()
}

/// A key that waited for the one before it is checked again when its turn comes.
@Test(.timeLimit(.minutes(1))) func aKeyThatWaitedForRoomIsCheckedAgain() async throws {
    let pty = ScriptedPTY()
    let owner = SessionOwner(pty)
    let lease = await owner.move(to: SceneID())
    owner.start { false }
    let period = InputPeriod()
    try await InputPeriod.$current.withValue(period) {
        try await owner.session.write(.escape, lease: lease)
        await until { pty.state.withLock { $0.inFlight } == 1 }
        try await owner.session.write(.tab, lease: lease)
    }
    for _ in 0..<200 { await Task.yield() }
    period.invalidate()
    try await owner.session.write(.enter, lease: lease)
    pty.gate.open()
    await until { pty.state.withLock { $0.sent.last } == .bytes([13]) }
    #expect(pty.state.withLock { $0.sent } == [.bytes([27]), .bytes([13])])
    await owner.session.close()
}

/// The program that took the wheel may end while its turn waits for room. What was typed after it still goes.
@Test func theWheelThatWaitedForRoomIsCheckedAgain() async throws {
    let session = TerminalSession(), lease = await session.move(to: SceneID())
    let period = InputPeriod(), program = InputPeriod(), sent = Mutex<[PTYWrite]>([])
    try await InputPeriod.$current.withValue(period) {
        try await InputPeriod.$program.withValue(program) { try await session.write(.escape, lease: lease) }
        try await session.write(.enter, lease: lease)
    }
    for _ in 1...2 {
        await session.transmitNext(whenReady: { program.invalidate(); return true }, bracketed: { false }) { write in
            sent.withLock { $0.append(write) }
        }
    }
    #expect(sent.withLock { $0 } == [.bytes([13])])
}

@Test(.timeLimit(.minutes(1))) func closingReleasesAWriteThatWaits() async throws {
    let pty = ScriptedPTY()
    let owner = SessionOwner(pty)
    let lease = await owner.move(to: SceneID())
    owner.start { false }
    try await owner.session.write(.enter, lease: lease)
    await until { pty.state.withLock { $0.inFlight } == 1 }
    await owner.session.close()
    await owner.session.close()
    #expect(await owner.session.next() == .ended(.closedByOwner))
    await until { pty.closed > 0 }
    #expect(pty.closed == 1)
}

/// The connection fell while a key waited for room, and the key expired or lost its window meanwhile.
@Test(arguments: [false, true]) func aDropWithExpiredInputEndsAtOnce(moved: Bool) async throws {
    let session = TerminalSession()
    let lease = await session.move(to: SceneID())
    let period = InputPeriod()
    try await InputPeriod.$current.withValue(period) { try await session.write(.enter, lease: lease) }
    await session.transmitNext(whenReady: {
        if moved { _ = await session.move(to: SceneID()) } else { period.invalidate() }
        return false
    }, bracketed: { false }) { _ in Issue.record("sent") }
    // The first reason stays, so a Session that was still open fails here instead of hanging.
    await session.close()
    #expect(await session.next() == .ended(.dropped))
}

/// The same with the owner of the app: the reason comes from the reader, and no other key is needed.
@Test(.timeLimit(.minutes(1))) func theReasonDoesNotWaitForAnotherKey() async throws {
    let pty = ScriptedPTY()
    let owner = SessionOwner(pty)
    let lease = await owner.move(to: SceneID())
    owner.start { false }
    let period = InputPeriod()
    try await InputPeriod.$current.withValue(period) {
        try await owner.session.write(.enter, lease: lease)
        await until { pty.state.withLock { $0.inFlight } == 1 }
        try await owner.session.write(.tab, lease: lease)
    }
    period.invalidate()
    pty.output.continuation.yield(.ended(.dropped))
    #expect(await owner.session.next() == .ended(.dropped))
    await until { pty.closed > 0 }
    #expect(pty.state.withLock { $0.sent }.contains(.bytes([9])) == false)
}

// MARK: Changing the reader

/// Forty readers, each replaced while it waits for output. The order is the order of arrival,
/// compared as it was applied, and the keyboard keeps working after each change.
@MainActor @Test(.timeLimit(.minutes(1))) func replacementsKeepTheOrderAndTheInput() async throws {
    let session = TerminalSession()
    let lease = await session.move(to: SceneID())
    var reading: Task<Void, Never>?
    var applied: [SessionEvent] = []
    var expected: [SessionEvent] = []
    for round in UInt8(0)..<40 {
        let previous = reading
        previous?.cancel()
        reading = Task {
            await previous?.value
            while let event = await session.next() {
                applied.append(event)
                if case .ended = event { return }
            }
        }
        await until { await session.hasReader }
        try await session.write(.tab, lease: lease)
        #expect(await session.takeWrite() == .bytes([9]))
        for n in UInt8(0)..<5 {
            let data = [48 + round, 48 + n]  // Text: an ESC would wait in the filter.
            #expect(await session.offer(n % 2 == 0 ? .stdout(data) : .stderr(data)))
            expected.append(.output(data))
        }
        if round % 2 == 0 { await until { applied.count == expected.count } }
    }
    await session.end(.dropped)
    await reading?.value
    #expect(applied == expected + [.ended(.dropped)])
}

/// A window that comes or goes while a reader waits neither ends the reading nor drops output.
@MainActor @Test(.timeLimit(.minutes(1))) func windowsComeAndGoDuringTheReading() async {
    let pty = ScriptedPTY()
    let owner = SessionOwner(pty)
    owner.start { false }
    var applied: [UInt8] = []
    let reading = Task { () -> EndReason? in
        while let event = await owner.session.next() {
            switch event {
            case .output(let bytes): applied += bytes
            case .copy: break
            case .ended(let reason): return reason
            }
        }
        return nil
    }
    for n in UInt8(65)..<85 {
        let scene = SceneID()
        _ = await owner.move(to: scene)
        if n % 2 == 0 { await owner.detach(scene) }
        pty.output.continuation.yield(.stdout([n]))
        await until { applied.last == n }
    }
    pty.output.continuation.yield(.ended(.remoteExit(4)))
    #expect(await reading.value == .remoteExit(4))
    #expect(applied == Array(65..<85))
}
