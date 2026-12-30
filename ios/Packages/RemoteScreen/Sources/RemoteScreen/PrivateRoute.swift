@_spi(RFB) import PrivateRoute

/// A single visit with one event consumer. The engine never owns its caller.
public actor RemoteScreen: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public nonisolated var description: String { "<redacted>" }
    public nonisolated var debugDescription: String { description }
    public nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }

    private let engine: ScreenEngine
    // Keep event admission and the visit on one serial executor.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { engine.unownedExecutor }
    private let visit: Task<Void, Never>?

    /// Returns nil for a second consumer. A lost first claim delivers only its final event.
    public static func open(_ verified: VerifiedLink) async -> RemoteScreen? {
        guard let stream = verified.consume() else { return nil }
        let adapter = RoutedRFB(stream: stream)
        let engine = ScreenEngine(link: adapter, clock: adapter, until: stream.deadline)
        let earlier = await stream.attach { [weak engine] cause in
            Task { await engine?.linkLost(LinkLoss(cause)) }
        }
        if let earlier { await engine.begin(after: LinkLoss(earlier)) }
        if Task.isCancelled { await verified.close() }
        return RemoteScreen(engine)
    }

    private init(_ engine: ScreenEngine) {
        self.engine = engine
        visit = Task { await engine.start() }
    }

    deinit { visit?.cancel() }

    // An in-memory caller supplies and owns the task itself.
    init(link: any RFBLink, clock: any HandshakeClock = MonotonicClock(), remaining: Duration = .seconds(30)) {
        engine = ScreenEngine(link: link, clock: clock, remaining: remaining)
        visit = nil
    }

    func start() async { await engine.start() }
    func linkLost(_ cause: LinkLoss) async { await engine.linkLost(cause) }

    public func next() async -> ScreenEvent? {
        await withTaskCancellationHandler {
            await engine.next()
        } onCancel: { visit?.cancel() }
    }

    public func submit(_ password: consuming SecretBuffer) async { await engine.submit(password) }
    public func send(_ input: RemoteInput) async { await engine.send(input) }
    public func admit(_ batch: [RemoteInput], waitForSpace: Bool = true) async -> Bool {
        await engine.admit(batch, waitForSpace: waitForSpace)
    }
    @_spi(Control)
    public func admit(_ batch: [RemoteInput], tracking progress: InputProgress) async -> Bool {
        await engine.admit(batch, progress: progress)
    }
    public func background() async { await engine.background() }
    public func close() async { await engine.close() }
    public func cancel() async { await engine.cancel() }
}

private struct RoutedRFB: RFBLink, HandshakeClock {
    let stream: RouteStream
    var loss: LinkLoss? { get async { await stream.loss.map(LinkLoss.init) } }
    func read(upTo limit: Int) async throws -> [UInt8] { try await stream.read(upTo: limit) }
    func write(_ message: [UInt8]) async throws { try await stream.write(message) }
    func writeResponse(_ response: AuthenticationResponse) async throws {
        await stream.passwordSupplied()
        try await stream.writeResponse { packet in
            try response.withBytes { packet.append(contentsOf: $0) }
        }
    }
    func close() async { await stream.close() }

    var now: Duration { stream.now }
    func schedule(at deadline: Duration, _ action: @escaping @Sendable () async -> Void) -> @Sendable () -> Void {
        let task = Task {
            do { try await stream.wait(until: deadline) } catch { return }
            if !Task.isCancelled { await action() }
        }
        return { task.cancel() }
    }
}

private extension LinkLoss {
    init(_ error: RouteError) {
        switch error {
        case .access(.hostKeyMismatch): self = .hostKeyMismatch
        case .access(.identityReplaced): self = .identityReplaced
        case .access(.machineRemoved): self = .machineRemoved
        case .access(.cancelled): self = .cancelled
        case .timeout: self = .timeout
        default: self = .routeLost
        }
    }
}
