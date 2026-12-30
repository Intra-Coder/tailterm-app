import Access
import Shell
import Synchronization
@testable import Tailterm

/// A Machine in memory. What the app sends stays in `sent`.
final class ScriptedTerminal: LoginTerminal {
    struct State {
        var sent: [UInt8] = [], grids: [Shell.Grid] = []
        var closings = 0
        var cause: AccessError?
        /// One for each check that nobody answered yet, by its number.
        var probes: [Int: CheckedContinuation<Bool, Never>] = [:]
        var holdsProbe = false, probed = 0
        /// No room for more: a write that comes waits, as in a full window of the connection.
        var isFull = false, isOver = false
        /// The connection is stuck when a size comes.
        var holdsSize = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }
    private struct Over: Error {}
    let state = Mutex(State())
    private let output = AsyncStream<PTYEvent>.makeStream()

    func say(_ text: String, error: Bool = false) {
        output.continuation.yield(error ? .stderr(Array(text.utf8)) : .stdout(Array(text.utf8)))
    }
    func end(_ reason: EndReason, cause: AccessError? = nil) {
        state.withLock { $0.cause = cause }
        finish()
        output.continuation.yield(.ended(reason))
    }
    var sent: String { state.withLock { String(decoding: $0.sent, as: UTF8.self) } }
    var cause: AccessError? { state.withLock { $0.cause } }

    func read() async -> PTYEvent? {
        for await event in output.stream { return event }
        return nil
    }
    func send(_ bytes: [UInt8]) async throws {
        await withCheckedContinuation { waiter in
            let waits = state.withLock { state in
                if state.isFull { state.waiting.append(waiter) }
                return state.isFull
            }
            if !waits { waiter.resume() }
        }
        try state.withLock {
            if $0.isOver { throw Over() }
            $0.sent += bytes
        }
    }
    func makeRoom() {
        let waiting = state.withLock { state in
            state.isFull = false
            defer { state.waiting = [] }
            return state.waiting
        }
        for waiter in waiting { waiter.resume() }
    }
    private func finish() {
        state.withLock { $0.isOver = true }
        makeRoom()
    }
    func resize(_ grid: Shell.Grid) async {
        await withCheckedContinuation { waiter in
            let waits = state.withLock { state in
                if state.holdsSize { state.waiting.append(waiter) }
                return state.holdsSize
            }
            if !waits { waiter.resume() }
        }
        state.withLock { $0.grids.append(grid) }
    }
    func close() async {
        let probes = state.withLock { state in
            state.closings += 1
            defer { state.probes = [:] }
            return state.probes
        }
        for probe in probes.values { probe.resume(returning: false) }
        finish()
        output.continuation.yield(.ended(.closedByOwner))
    }
    func probe() async -> Bool {
        guard state.withLock({ $0.holdsProbe }) else { return true }
        return await withCheckedContinuation { waiter in
            state.withLock {
                $0.probes[$0.probed] = waiter
                $0.probed += 1
            }
        }
    }
    func answer(_ probe: Int) { state.withLock { $0.probes.removeValue(forKey: probe) }?.resume(returning: true) }
}

/// Gives the emulator bytes that no filter saw. Then it waits, as a Session with nothing to say.
final class UnfilteredSession: Session {
    private let output = Mutex([String]())
    let written = Mutex(0)
    func say(_ texts: [String]) { output.withLock { $0 += texts } }

    func nextTerminalDelivery() async -> TerminalDelivery? {
        await next().map(TerminalDelivery.event)
    }

    func next() async -> SessionEvent? {
        while !Task.isCancelled {
            if let text = output.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return .output(Array(text.utf8)) }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }
    func write(_ key: KeyStroke, lease: Lease) { written.withLock { $0 += 1 } }
    func resize(_ size: Shell.Grid, lease: Lease) {}
    func preparePaste(_ text: String, lease: Lease) -> PasteDecision { .ignored }
    func decide(_ request: PasteRequest, allow: Bool, lease: Lease) -> SafePaste? { nil }
    func paste(_ value: SafePaste, lease: Lease) { written.withLock { $0 += 1 } }
    func close() {}
}
