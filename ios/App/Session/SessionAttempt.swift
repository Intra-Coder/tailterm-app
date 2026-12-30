import Shell

/// TerminalInput reads one stream for the life of its emulator. End belongs to
/// the attempt, so the tab can keep reading into that emulator after reconnect.
@MainActor
final class SessionAttempt: Session {
    private var connection: any Session
    private var generation = 0
    private var resetPending = false
    var ended: ((EndReason) -> Void)?

    init(_ connection: any Session) { self.connection = connection }

    func replace(with connection: any Session) {
        self.connection = connection
        generation += 1
        resetPending = true
    }

    func next() async -> SessionEvent? {
        if resetPending {
            resetPending = false
            // Cancel a partial sequence, return to the main buffer, and reset
            // presentation and input modes without erasing screen or history.
            return .output(Array("\u{18}\u{1B}[?1049;1047;47l\u{1B}[!p\u{1B}[?1000;1002;1003;1005;1006;1015;2004l\u{1B}[?1007h".utf8))
        }
        let attempt = generation
        let event = await connection.next()
        guard attempt == generation else { return nil }
        if case .ended(let reason) = event {
            ended?(reason)
            return nil
        }
        return event
    }

    func write(_ key: KeyStroke, lease: Lease) async throws(InputError) {
        try await connection.write(key, lease: lease)
    }

    func resize(_ size: Grid, lease: Lease) async throws(InputError) {
        try await connection.resize(size, lease: lease)
    }

    func preparePaste(_ text: String, lease: Lease) async throws(InputError) -> PasteDecision {
        try await connection.preparePaste(text, lease: lease)
    }

    func decide(_ request: PasteRequest, allow: Bool, lease: Lease) async throws(InputError) -> SafePaste? {
        try await connection.decide(request, allow: allow, lease: lease)
    }

    func paste(_ value: SafePaste, lease: Lease) async throws(InputError) {
        try await connection.paste(value, lease: lease)
    }

    func close() async { await connection.close() }
}
