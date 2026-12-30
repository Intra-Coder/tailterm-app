@_spi(PrivateRoute) @testable import Access
import AccessTesting
import Dispatch
import Machines
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1))) struct RouteTests {
    @Test func eachScreenDialHasFifteenSeconds() async {
        let world = World()
        world.resolver["desk"] = ["100.64.0.1", "100.64.0.2"]
        world.transport.script.dial = { _ in .hangs }
        let login = world.start(World.desk, .remoteScreen(port: LoopbackPort(5900)!))
        defer { login.cancel() }
        await until { world.clock.waits.contains(.milliseconds(250)) }
        world.clock.advance(.milliseconds(250))
        await until { world.transport.connections.count == 2 && world.clock.waits.contains(.milliseconds(250)) }
        let limit = ContinuousClock.now + .seconds(2)
        while !world.clock.waits.contains(.seconds(15)), ContinuousClock.now < limit { await Task.yield() }
        guard world.clock.waits.contains(.seconds(15)) else {
            Issue.record("Missing per-address TCP limit")
            return
        }
        world.clock.advance(.milliseconds(14_750))
        await until { world.transport.connections[0].closeCalls > 0 }
        #expect(world.last.closeCalls == 0)
        world.clock.advance(.milliseconds(250))
        #expect(await login.value == .unreachable)
        #expect(world.transport.connections.map(\.closeCalls) == [1, 1])

        // Completion can beat delivery of the timeout notification.
        let late = World()
        late.transport.script.dial = { [clock = late.clock] _ in
            clock.advance(.seconds(16), wakeSleepers: false)
            return .connects
        }
        #expect(await late.cause(World.desk, .remoteScreen(port: LoopbackPort(5900)!)) == .unreachable)
        #expect(late.last.loginUsers.isEmpty)
    }

    @Test func closingTheVisitReleasesSSHOnce() async throws {
        for screen in [false, true] {
            try await checkRelease(screen: screen, explicit: true)
        }
    }

    @Test func blockedIOCannotKeepAnAbandonedLoginAlive() async throws {
        for screen in [false, true] {
            try await checkRelease(screen: screen, explicit: false)
        }
    }

    private func checkRelease(screen: Bool, explicit: Bool) async throws {
        let access = TestAccess()
        let queue = try await abandon(access, screen: screen, explicit: explicit)
        let ssh = try #require(access.transport.connections.first)
        let channel = try #require(ssh.channels.first)
        let limit = ContinuousClock.now + .seconds(3)
        while !ssh.released, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        guard ssh.released else {
            Issue.record("Blocked login retained after dropping its last owner, screen=\(screen)")
            return
        }
        // The fence runs after both abandoned operations, even if they fail on a closed handle.
        await withCheckedContinuation { done in queue.async { done.resume() } }
        #expect(ssh.closeCalls == 1 && channel.closeCalls == 1)
        #expect(channel.holdsWrites && channel.written.isEmpty)
        #expect(channel.sendCalls == 1)
    }

    private func abandon(_ access: TestAccess, screen: Bool, explicit: Bool) async throws -> DispatchQueue {
        let purpose: LoginPurpose = screen ? .remoteScreen(port: LoopbackPort(5900)!) : .session
        let link = try await access.connect(Target(machine: World.desk, loginUser: "test", mark: nil), purpose: purpose, ui: TestUI())
        let ssh = access.transport.connections[0]
        let read: @Sendable () async -> ChannelOutput?
        let write: @Sendable () async throws -> Void
        let resize: (@Sendable () async throws -> Void)?
        let close: @Sendable () -> Void
        if screen {
            let channel = try await link.openLoopback()
            read = { await channel.read() }
            write = { try await channel.write([1]) }
            close = { channel.close() }
            resize = nil
        } else {
            let channel = try await link.openPTY()
            read = { await channel.read() }
            write = { try await channel.write([1]) }
            close = { channel.close() }
            resize = { try await channel.resize(columns: 90, rows: 35) }
        }
        ssh.channels[0].holdsWrites = true
        let reader = Task { await read() }
        let writer = Task { try await write() }
        await until { ssh.blockedCalls == 3 }
        final class Queues: Sendable { let values = Mutex<[DispatchQueue]>([]) }
        let queues = Queues()
        var pending: [Task<Void, any Error>] = []
        var operations: [@Sendable () async throws -> Void] = [write]
        if let resize { operations.append(resize) }
        for operation in operations {
            pending.append(Task { @Sendable [operation, queues] in
                try await Submission.$queued.withValue({ queue in queues.values.withLock { $0.append(queue) } }) {
                    try await operation()
                }
            })
            let count = pending.count
            await until { queues.values.withLock { $0.count == count } }
        }
        reader.cancel()
        for call in [writer] + pending { call.cancel() }
        #expect(await reader.value == nil)
        for call in [writer] + pending {
            await #expect(throws: AccessError.cancelled) { try await call.value }
        }
        #expect(ssh.blockedCalls == 3)
        if explicit {
            close()
            close()
            await link.close()
            await link.close()
        }
        return queues.values.withLock { $0[0] }
    }

    @Test func onlyScreenDialsExpireAtFifteenSeconds() async {
        for purpose in [LoginPurpose.session, .files, .seed] {
            let world = World()
            world.transport.script.dial = { [clock = world.clock] _ in
                clock.advance(.seconds(16), wakeSleepers: false)
                return .connects
            }
            #expect(await world.cause(World.desk, purpose) == nil)
            #expect(world.last.loginUsers == ["demo"])
        }
    }
}

extension RouteTests {
    @Test func aQueuedResponseCanBeRevokedBeforeItsTurn() async throws {
        let access = TestAccess()
        let link = try await access.connect(Target(machine: World.desk, loginUser: "test", mark: nil),
                                            purpose: .remoteScreen(port: LoopbackPort(5900)!), ui: TestUI())
        let channel = try await link.openLoopback()
        let ssh = access.transport.connections[0]
        let transport = ssh.channels[0]
        transport.holdsWrites = true
        let first = Task { try await channel.write([1]) }
        await until { ssh.blockedCalls == 2 }
        let queued = Mutex(false)
        let revoked = Mutex(false)
        let response = Task {
            try await Submission.$queued.withValue({ _ in queued.withLock { $0 = true } }) {
                try await channel.writeResponse { packet in
                    guard !revoked.withLock({ $0 }) else { throw AccessError.cancelled }
                    Issue.record("Borrowed the response before the transport queue was ready")
                    packet = Array(repeating: 1, count: 16)
                }
            }
        }
        await until { queued.withLock { $0 } }
        revoked.withLock { $0 = true }
        transport.holdsWrites = false
        try await first.value
        await #expect(throws: AccessError.cancelled) { try await response.value }
        #expect(transport.written == [1])
        await link.close()
    }
}

/// A check of the key that is held until the test lets it answer.
private struct HeldCheck: LoginChecks {
    let started = Promise<Void>(), answer = Promise<AccessError?>()
    func verify(_ presented: HostKeyBlob, over: @escaping @Sendable () -> AccessError?) async throws(AccessError) {
        started.resolve(())
        if let error = await answer.wait() { throw error }
    }
    func banner(_ raw: [UInt8]) {}
}

extension RouteTests {
    /// The connection ends while the key is still being checked. The end waits for that check:
    /// another key still counts, any other verdict comes too late, and no key is accepted.
    @Test func aCheckUnderWayStillFindsAnotherKey() async throws {
        let mismatch = AccessError.hostKeyMismatch(FakeKey.a.display)
        for first in [AccessError.dropped, .unreachable, .loginRefused, .cancelled] {
            for verdict in [mismatch, .trustWithdrawn, nil] {
                let transport = FakeTransport()
                let connection = try transport.connection(to: "100.64.0.1", forwardPort: 5900)
                try connection.connect()
                let checks = HeldCheck(), record = EndRecord()
                let core = LinkCore(connection, purpose: .remoteScreen(port: LoopbackPort(5900)!), record: record)
                let login = Task { () -> AccessError? in
                    do throws(AccessError) { try await core.start(user: "alex", checks: checks) } catch { return error }
                    return nil
                }
                await checks.started.wait()
                let ssh = transport.connections[0]
                switch first {
                case .dropped: ssh.end(.dropped)
                case .unreachable: ssh.end(.unreachable)
                case .loginRefused: ssh.end(.loginRefused)
                default: login.cancel()
                }
                await until { record.cause != nil }
                #expect(record.cause == .access(first))
                checks.answer.resolve(verdict)
                #expect(await login.value == (verdict == mismatch ? mismatch : first))
                #expect(ssh.closeCalls == 1 && !ssh.decisions.contains(true))
            }
        }
    }
}
