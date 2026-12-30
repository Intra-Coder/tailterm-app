import Shell

/// TerminalInput reads one stream for the life of its emulator. End belongs to
/// the attempt, so the tab can keep reading into that emulator after reconnect.
@MainActor
public final class SessionAttempt: Session {
    private var connection: any Session
    private var generation = 0

    public init(_ connection: any Session) { self.connection = connection }

    public func replace(with connection: any Session) {
        self.connection = connection
        generation += 1
    }

    public func next() async -> SessionEvent? {
        let attempt = generation
        let event = await connection.next()
        return attempt == generation ? event : nil
    }

    public func nextTerminalDelivery() async -> TerminalDelivery? {
        let attempt = generation
        let delivery = await connection.nextTerminalDelivery()
        return attempt == generation ? delivery : nil
    }

    public func write(_ key: KeyStroke, lease: Lease) async throws(InputError) {
        try await connection.write(key, lease: lease)
    }

    public func resize(_ size: Grid, lease: Lease) async throws(InputError) {
        try await connection.resize(size, lease: lease)
    }

    public func preparePaste(_ text: String, lease: Lease) async throws(InputError) -> PasteDecision {
        try await connection.preparePaste(text, lease: lease)
    }

    public func decide(_ request: PasteRequest, allow: Bool, lease: Lease) async throws(InputError) -> SafePaste? {
        try await connection.decide(request, allow: allow, lease: lease)
    }

    public func paste(_ value: SafePaste, lease: Lease) async throws(InputError) {
        try await connection.paste(value, lease: lease)
    }

    public func close() async { await connection.close() }
}
