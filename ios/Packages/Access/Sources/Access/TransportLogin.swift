import Machines

/// The one login over the transport: a race between the Machine's addresses in TCP only, then
/// SSH on the winner. Nothing goes back to another address after the first SSH byte.
struct TransportLogin: SSHAdapter {
    let dialer: any SSHDialer
    let clock: AccessClock

    func login(_ peer: TailnetPeer, user: String, purpose: LoginPurpose, algorithms: HostAlgorithms,
               checks: any LoginChecks) async throws(AccessError) -> AuthenticatedLink {
        let record = purpose.ending ?? EndRecord()
        let connection = try await reach(peer, purpose: purpose, algorithms: algorithms, record: record)
        let core = LinkCore(connection, purpose: purpose, record: record)
        try await core.start(user: user, checks: checks)
        guard let key = core.key else { throw .dropped }
        return AuthenticatedLink(core, machine: peer.machine, epoch: peer.epoch, key: key)
    }

    private enum Step { case connected(Int), failed(Int), expired(Int), due(after: Int), cancelled }

    private func reach(_ peer: TailnetPeer, purpose: LoginPurpose, algorithms: HostAlgorithms, record: EndRecord)
        async throws(AccessError) -> any SSHConnection {
        let (steps, step) = AsyncStream<Step>.makeStream()
        var started: [(connection: any SSHConnection, timer: Task<Void, Never>)] = []
        var waiting = peer.addresses[...]
        var pending = Set<Int>()
        var expired: [Int: Task<Void, Never>] = [:]
        var limits: [Task<Void, Never>] = []
        var winner: Int?

        /// The last address failed. Whatever happens while the dials close comes after that.
        func lost() { if winner == nil, pending.isEmpty, !Task.isCancelled { record.record(.access(.unreachable)) } }

        func next() {
            // No other address for a login that is over.
            guard record.check() == nil else { return }
            while let address = waiting.popFirst() {
                guard let connection = try? dialer.connection(to: address.literal, forwardPort: purpose.forwardPort)
                else { continue }
                if purpose == .seed { connection.seedQuery() }
                for key in algorithms.keys { try? connection.preferHostKey(key.bytes) }
                let index = started.count
                pending.insert(index)
                let deadline = purpose.forwardPort == 0 ? nil : clock.now() + .seconds(15)
                if let until = deadline {
                    limits.append(Task { [clock] in
                        let left = until - clock.now()
                        if left > .zero { do { try await clock.sleep(left) } catch { return } }
                        step.yield(.expired(index))
                    })
                }
                Task {
                    let connected = await blocking {
                        // Its turn may come after the limit.
                        guard record.check() == nil else { return false }
                        return (try? connection.connect()) != nil
                    }
                    if let deadline, clock.now() >= deadline {
                        step.yield(.expired(index))
                    } else {
                        step.yield(connected ? .connected(index) : .failed(index))
                    }
                }
                started.append((connection, Task { [clock] in
                    if (try? await clock.sleep(.milliseconds(250))) != nil { step.yield(.due(after: index)) }
                }))
                return
            }
        }

        next()
        await withTaskCancellationHandler {
            guard !pending.isEmpty else { return }
            for await event in steps {
                switch event {
                case .connected(let index):
                    guard pending.contains(index) else { continue }
                    winner = index
                case .expired(let index):
                    guard pending.remove(index) != nil else { continue }
                    // A slow teardown must not delay cancellation of the other dials.
                    let connection = started[index].connection
                    next()
                    lost()
                    expired[index] = Task { await blocking { connection.close() } }
                case .failed(let index):
                    guard pending.remove(index) != nil else { continue }
                    next()
                case .due(let index): if index == started.count - 1 { next() }
                case .cancelled: return
                }
                if winner != nil || pending.isEmpty { return }
            }
        } onCancel: { step.yield(.cancelled) }

        for limit in limits { limit.cancel() }
        for (_, timer) in started { timer.cancel() }
        lost()
        if Task.isCancelled { winner = nil }
        // Every loser is gone before the first SSH byte.
        await withTaskGroup(of: Void.self) { group in
            for (index, (connection, _)) in started.enumerated() where index != winner && expired[index] == nil {
                group.addTask { await blocking { connection.close() } }
            }
        }
        for close in expired.values { await close.value }
        if let winner {
            let connection = started[winner].connection
            if !Task.isCancelled { return connection }
            await blocking { connection.close() }
        }
        throw Task.isCancelled ? .cancelled : .unreachable
    }
}

/// Time as the tests can move it.
public struct AccessClock: Sendable {
    @_spi(PrivateRoute) public let now: @Sendable () -> Duration
    @_spi(PrivateRoute) public let sleep: @Sendable (Duration) async throws -> Void

    public init(now: @escaping @Sendable () -> Duration, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.now = now
        self.sleep = sleep
    }

    public static let system: Self = {
        let clock = ContinuousClock()
        let start = clock.now
        return Self(now: { start.duration(to: clock.now) }, sleep: { try await clock.sleep(for: $0) })
    }()
}
