import Foundation
import Synchronization

/// A scene may suspend and resume with the same Lease. Its old writes
/// expire independently of ownership, including those waiting on the PTY.
public final class InputPeriod: Sendable {
    @TaskLocal public static var current: InputPeriod?
    /// Only for a turn of the wheel: the program that took it. It expires with that program too, and nobody
    /// would miss it.
    @TaskLocal public static var program: InputPeriod?
    private let state = Mutex((active: true, waiting: 0, leaving: 0))
    public init() {}
    /// True if a key or a paste was still waiting here for its turn. None of them leaves after this.
    @discardableResult public func invalidate() -> Bool {
        state.withLock { state in
            defer { (state.active, state.waiting) = (false, 0) }
            return state.waiting > 0
        }
    }
    fileprivate var expired: Bool { state.withLock { !$0.active } }
    /// The connection has the owner's key or paste and has not said that it left.
    public var isLeaving: Bool { state.withLock { $0.leaving > 0 } }
    func left() { state.withLock { $0.leaving -= 1 } }
    fileprivate func admit() { state.withLock { $0.waiting += 1 } }
    /// The last moment at which the period counts. One that ends later finds the write already gone.
    fileprivate func claim(_ counts: Bool) -> Bool {
        state.withLock { state in
            if state.active, counts {
                state.waiting -= 1
                state.leaving += 1
            }
            return state.active
        }
    }
}

/// One authenticated attempt. Only the owner in the integration layer moves it.
/// Screens get the Session protocol and an opaque lease, never the PTY.
actor TerminalSession: Session {
    private let id: SessionID
    private let attempt = UUID()
    private var current: Lease?
    private var ending: EndReason?
    private var closed: Bool { ending != nil }
    private var prompt: (PasteRequest, [UInt8])?
    private var approved: (SafePaste, [UInt8])?

    private enum Input {
        case key(KeyStroke), paste([UInt8]), resize
    }
    private struct Pending {
        let input: Input
        let period: InputPeriod?
        let program = InputPeriod.program
        var counts: Bool {
            if case .key(let key) = input, key.reply != nil { return false }
            return program == nil
        }
        var expired: Bool { period?.expired == true || program?.expired == true }
    }
    private var writes = Queue<Pending>()
    private var size: Grid?
    private var writing = false
    private var filter = OutputFilter()
    private var events = Queue<FilteredOutput>()
    private var reader: Waiter?
    var hasReader: Bool { reader?.fired == false }
    private var unread = 0
    private static let limit = 1 << 20

    // Coalesced wakeups carry no payload. Only the respective PTY pump consumes them.
    private let input = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let capacity = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    nonisolated var writable: AsyncStream<Void> { input.stream }
    nonisolated var readable: AsyncStream<Void> { capacity.stream }
    /// Finishes when the Session ends, for whatever reason.
    private let life = AsyncStream<Never>.makeStream()
    nonisolated var over: AsyncStream<Never> { life.stream }

    private let copies: CopyWatch
    private var copyNumber = 0

    init(id: SessionID = SessionID(), copies: CopyWatch = CopyWatch(), titleUsesSevenBitST: Bool = false) {
        self.id = id
        self.copies = copies
        filter.titleUsesSevenBitST = titleUsesSevenBitST
    }

    func move(to scene: SceneID) -> Lease {
        revoke()
        let lease = Lease(session: id, attempt: attempt, scene: scene)
        current = lease
        return lease
    }

    func detach(_ scene: SceneID) {
        if current?.scene == scene { revoke() }
    }

    func revoke() {
        current = nil
        writes = Queue()
        size = nil
        prompt = nil
        approved = nil
    }

    private func check(_ lease: Lease) throws(InputError) {
        guard !closed else { throw .closed }
        guard current == lease else { throw .stale }
    }

    func write(_ key: KeyStroke, lease: Lease) throws(InputError) {
        try check(lease)
        enqueue(.key(key), period: InputPeriod.current)
    }

    func resize(_ grid: Grid, lease: Lease) throws(InputError) {
        try check(lease)
        guard grid.columns > 0, grid.rows > 0, grid.widthPixels >= 0, grid.heightPixels >= 0 else {
            throw .invalidGrid
        }
        if size == nil { enqueue(.resize) }
        size = grid
    }

    func preparePaste(_ text: String, lease: Lease) throws(InputError) -> PasteDecision {
        try check(lease)
        guard prompt == nil, !text.isEmpty else { return .ignored }
        approved = nil
        let paste = Paste(text)
        if paste.lines > 5 {
            let request = PasteRequest(lineCount: paste.lines)
            prompt = (request, paste.bytes)
            return .ask(request)
        }
        return .ready(approve(paste.bytes))
    }

    private func approve(_ bytes: [UInt8]) -> SafePaste {
        let value = SafePaste()
        approved = (value, bytes)
        return value
    }

    func decide(_ request: PasteRequest, allow: Bool, lease: Lease) throws(InputError) -> SafePaste? {
        try check(lease)
        guard let (pending, bytes) = prompt, pending == request else { throw .spent }
        prompt = nil
        return allow ? approve(bytes) : nil
    }

    func paste(_ value: SafePaste, lease: Lease) throws(InputError) {
        try check(lease)
        guard let (safe, bytes) = approved, safe == value else { throw .spent }
        approved = nil
        enqueue(.paste(bytes), period: InputPeriod.current)
    }

    private func enqueue(_ value: Input, period: InputPeriod? = nil) {
        let item = Pending(input: value, period: period)
        guard !item.expired else { return }
        if item.counts { period?.admit() }
        writes.append(item)
        input.continuation.yield()
    }

    /// Access waits for transport capacity outside the critical section. Its
    /// synchronous send must commit immediately, without a second pending queue.
    func transmitNext(whenReady: @Sendable () async -> Bool, bracketed: @Sendable () -> Bool,
                      send: @Sendable (PTYWrite) -> Void) async {
        guard !writing, let lease = current else { return }
        var next = writes.pop()
        while next?.expired == true { next = writes.pop() }
        guard let item = next else { return }
        writing = true
        defer {
            writing = false
            if !writes.isEmpty { input.continuation.yield() }
        }
        let ready = await whenReady()
        guard !closed else { return }
        // The connection is gone whoever has the Session now, and even if this input no longer counts.
        guard ready, !Task.isCancelled else { end(.dropped); return }
        guard current == lease, item.program?.expired != true, item.period?.claim(item.counts) != false else { return }
        // Whoever sends it says when it left.
        InputPeriod.$current.withValue(item.counts ? item.period : nil) { transmit(item.input, bracketed: bracketed, send: send) }
    }

    private func transmit(_ input: Input, bracketed: () -> Bool, send: (PTYWrite) -> Void) {
        switch input {
        case .key(let key): send(.bytes(key.bytes))
        case .resize:
            if let size { send(.resize(size)) }
            size = nil
        case .paste(let bytes):
            send(.bytes(bracketed() ? Array("\u{1b}[200~".utf8) + bytes + Array("\u{1b}[201~".utf8) : bytes))
        }
    }

    /// One ordered reader, one bounded chunk. On false, stop pulling from
    /// BOTH channels until readable signals, then retry the very same chunk.
    func offer(_ output: PTYOutput) -> Bool {
        guard !closed, unread < Self.limit else { return false }
        switch output {
        case .stdout(let bytes), .stderr(let bytes):
            precondition(bytes.count <= 4096)
            for event in filter.deliveries(bytes, lease: current) { emit(event) }
        }
        return true
    }

    // Waking a reader never hands it the event. It takes the event from the queue
    // only if it is still the reader, so a cancelled one leaves it for the next.
    private func emit(_ filtered: FilteredOutput) {
        var event = filtered.event
        if case .copy(let text, _) = filtered.event {
            copyNumber += 1
            event = .copy(text, CopyOrigin(session: id, lease: current, number: copyNumber, moment: copies.now))
        }
        unread += event.cost
        events.append(FilteredOutput(event, query: filtered.query))
        reader?.wake()
    }

    func next() async -> SessionEvent? { await nextOutput()?.event }

    func nextTerminalDelivery() async -> TerminalDelivery? {
        guard let output = await nextOutput() else { return nil }
        return output.query ?? .event(output.event)
    }

    private func nextOutput() async -> FilteredOutput? {
        guard !Task.isCancelled else { return nil }
        reader?.wake() // The newest reading replaces the one before it.
        reader = nil
        if let event = take() { return event }
        let waiter = Waiter()
        reader = waiter
        await withTaskCancellationHandler { await waiter.wait() } onCancel: { waiter.wake() }
        guard reader === waiter else { return nil }
        reader = nil
        return Task.isCancelled ? nil : take()
    }

    private func take() -> FilteredOutput? {
        guard let event = events.pop() else { return ending.map { FilteredOutput(.ended($0)) } }
        let wasFull = unread >= Self.limit
        unread -= event.event.cost
        if wasFull && unread < Self.limit { capacity.continuation.yield() }
        return event
    }

    /// The reader reports the terminal reason after relaying final stderr.
    func end(_ reason: EndReason) {
        guard !closed else { return }
        ending = reason
        revoke()
        reader?.wake()
        capacity.continuation.finish()
        input.continuation.finish()
        life.continuation.finish()
    }

    func close() { end(.closedByOwner) }
}

private struct Paste {
    var bytes: [UInt8] = []
    var lines = 0

    init(_ text: String) {
        var previous: UInt8?
        for byte in text.utf8 {
            defer { previous = byte }
            switch byte {
            case 10 where previous == 13: continue
            case 10, 13:
                bytes.append(13)
                lines += 1
            case 0, 4, 5, 8, 27, 127: bytes.append(32)
            default: bytes.append(byte)
            }
        }
        if bytes.last != 13 { lines += 1 }
    }
}

private extension SessionEvent {
    var cost: Int {
        switch self {
        case .output(let bytes): 64 + bytes.count
        case .copy(let text, _): 64 + text.utf8.count
        case .ended: 0
        }
    }
}

// Release consumed payloads immediately even with a permanently busy reader.
private struct Queue<Element> {
    private var items: [Element?] = []
    private var head = 0
    var isEmpty: Bool { head == items.count }

    mutating func append(_ item: Element) { items.append(item) }

    mutating func pop() -> Element? {
        guard !isEmpty else { return nil }
        let item = items[head]
        items[head] = nil
        head += 1
        if head >= items.count / 2 {
            items.removeFirst(head)
            head = 0
        }
        return item
    }
}
