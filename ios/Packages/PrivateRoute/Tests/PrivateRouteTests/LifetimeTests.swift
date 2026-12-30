@_spi(PrivateRoute) import Access
import AccessTesting
import Dispatch
@_spi(RFB) @testable import PrivateRoute
import Synchronization
import Testing

func until(_ ready: () async -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(5)
    while !(await ready()) {
        try #require(ContinuousClock.now < end)
        await Task.yield()
    }
}

@Suite(.timeLimit(.minutes(1))) struct LifetimeTests {
    @Test func lossRetainedBehindGreetingAndQueuedWrites() async throws {
        for attached in [false, true] {
            let lab = ScreenLab()
            lab.transport.script.loopback = { $0.send("RFB 003.008\n") }
            let link = try await lab.open()
            let ssh = try #require(lab.transport.connections.first)
            let channel = try #require(ssh.channels.first)
            var writes: [Task<Void, any Error>] = []
            if attached {
                let stream = try #require(link.consume())
                channel.holdsWrites = true
                writes.append(Task { try await stream.write([1]) })
                try await until { ssh.blockedCalls == 3 }
                writes.append(Task { try await stream.write([2]) })
            }
            channel.finish(.eof)
            try await until { await link.loss != nil }
            #expect(await link.loss == .access(.dropped))
            if !attached {
                let late = try #require(link.consume())
                await #expect(throws: RouteError.access(.dropped)) { _ = try await late.read(upTo: 12) }
                await #expect(throws: RouteError.access(.dropped)) { try await late.write([3]) }
            }
            for write in writes {
                if case .success = await write.result { Issue.record("Accepted a lost write") }
            }
            await link.close()
            #expect(channel.written.isEmpty)
            #expect(ssh.closeCalls == 1 && channel.closeCalls == 1)
        }
    }

    @Test func cancelDialAndLateChannelCannotAffectRetry() async throws {
        for dialing in [true, false] {
            let lab = ScreenLab()
            let gate = DispatchSemaphore(value: 0)
            defer { gate.signal() }
            lab.transport.script.dial = { _ in dialing ? .hangs : .connects }
            lab.transport.script.opening = { _ in gate.wait() }
            let port = RemotePort("5999")!
            let old = Task { try await lab.open(port) }
            try await until {
                guard let ssh = lab.transport.connections.first else { return false }
                return dialing ? ssh.blockedCalls > 0 : ssh.openCalls == 1
            }
            let first = lab.transport.connections[0]
            old.cancel()
            await #expect(throws: RouteError.access(.cancelled)) { _ = try await old.value }
            #expect(first.closeCalls == 1)
            lab.transport.script = FakeTransport.Script()
            let retry = try await lab.open(port)
            gate.signal()
            if !dialing {
                try await until { first.channels.first?.isClosed == true }
                #expect(first.channels[0].written.isEmpty)
            }
            #expect(lab.transport.connections.map(\.forwardPort) == [5999, 5999])
            #expect(await retry.loss == nil)
            #expect(lab.transport.connections[1].closeCalls == 0)
            await retry.close()
        }
    }

    @Test func deadlineEndsEvenABlockedChannelOrUnclaimedLink() async throws {
        for blocked in [false, true] {
            let clock = TestNetworkClock()
            let lab = ScreenLab(clock: clock.access)
            let gate = DispatchSemaphore(value: 0)
            defer { gate.signal() }
            lab.transport.script.trusted = { _ in }
            if blocked { lab.transport.script.opening = { _ in gate.wait() } }
            let opening = Task { try await lab.open() }
            try await until { lab.transport.connections.first?.decisions == [true] }
            clock.advance(.seconds(27))
            let ssh = lab.transport.connections[0]
            ssh.emit(.loggedIn)
            try await until { ssh.openCalls == 1 }
            if blocked {
                try await until { clock.waits.contains(.seconds(3)) }
                clock.advance(.seconds(3))
                await #expect(throws: RouteError.timeout) { _ = try await opening.value }
            } else {
                let link = try await opening.value
                try await until { clock.waits.contains(.seconds(3)) }
                clock.advance(.seconds(3))
                try await until { await link.loss == .timeout }
                await link.close()
            }
            #expect(ssh.closeCalls == 1)
        }
    }
}

extension LifetimeTests {
    @Test func failedReadAndWriteAlreadyHaveACause() async throws {
        for writing in [true, false] {
            let lab = ScreenLab()
            let link = try await lab.open()
            let stream = try #require(link.consume())
            let channel = try #require(lab.transport.connections.first?.channels.first)
            do {
                if writing {
                    channel.failure = .eof
                    try await stream.write([7])
                } else {
                    channel.finish(.eof)
                    _ = try await stream.read(upTo: 1)
                }
                Issue.record("Operation succeeded after the channel ended")
            } catch {
                #expect(error as? RouteError == .access(.dropped))
                #expect(await link.loss == .access(.dropped))
            }
            await link.close()
        }
    }

    @Test func closingCannotEraseOrReplaceTheFirstLoss() async throws {
        let lab = ScreenLab()
        let link = try await lab.open()
        let ssh = try #require(lab.transport.connections.first)
        ssh.present(FakeKey.b, rekey: true)
        ssh.end(.dropped)
        try await until { await link.loss != nil }
        await link.close()
        await link.close()
        #expect(await link.loss == .access(.hostKeyMismatch(FakeKey.b.display)))
        #expect(ssh.closeCalls == 1)
    }

    @Test func lossInquiryDoesNotWaitForSSHRelease() async throws {
        let lab = ScreenLab()
        let link = try await lab.open()
        let ssh = try #require(lab.transport.connections.first)
        ssh.holdsClosing = true
        defer { ssh.holdsClosing = false }
        ssh.present(FakeKey.b, rekey: true)
        try await until { ssh.closeCalls == 1 }
        let answered = Mutex(false)
        let inquiry = Task {
            let loss = await link.loss
            answered.withLock { $0 = true }
            return loss
        }
        try await until { answered.withLock { $0 } }
        #expect(await inquiry.value == .access(.hostKeyMismatch(FakeKey.b.display)))
        ssh.holdsClosing = false
        await link.close()
    }
}

extension LifetimeTests {
    @Test func releaseAfterDeadlineKeepsTheOriginalFailure() async throws {
        let failures: [(SSHCode, RouteError)] = [
            (.hostKeyChanged, .access(.hostKeyMismatch(FakeKey.a.display))),
            (.loginRefused, .access(.loginRefused)), (.dropped, .access(.policyDenied)),
            (.portRefused, .portRefused), (.forwardingDenied, .forwardingDenied),
        ]
        for (code, expected) in failures {
            let clock = TestNetworkClock()
            let lab = ScreenLab(code == .hostKeyChanged ? .changed : .touched, clock: clock.access)
            lab.transport.script.login = { ssh in
                ssh.holdsClosing = true
                ssh.present(FakeKey.a)
            }
            if code == .dropped {
                lab.transport.script.trusted = { $0.banner("tailscale: access denied"); $0.end(code) }
            } else if code == .loginRefused {
                lab.transport.script.trusted = { $0.end(code) }
            }
            lab.transport.script.loopback = { _ throws(SSHCode) in throw code }
            let opening = Task { try await lab.open() }
            try await until { lab.transport.connections.first?.closeCalls == 1 }
            let ssh = lab.transport.connections[0]
            clock.advance(.seconds(30))
            ssh.holdsClosing = false
            await #expect(throws: expected) { _ = try await opening.value }
            #expect(expected.canRetry == (code == .portRefused) && ssh.closeCalls == 1)
        }
    }

    @Test func approvalRestartsDeadlineBeforeTheChannelOpens() async throws {
        let clock = TestNetworkClock()
        let lab = ScreenLab(clock: clock.access)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        lab.transport.script.trusted = { _ in }
        lab.transport.script.opening = { _ in gate.wait() }
        let opening = Task { try await lab.open() }
        defer { opening.cancel() }
        try await until { lab.transport.connections.first?.decisions == [true] }
        let ssh = lab.transport.connections[0]
        clock.advance(.seconds(29))
        ssh.banner("https://login.tailscale.com/a/test")
        try await until { !lab.ui.approvals.isEmpty }
        clock.advance(.seconds(300))
        ssh.emit(.loggedIn)
        try await until { ssh.openCalls == 1 && clock.waits.contains(.seconds(1)) }
        clock.advance(.seconds(1))
        try await until { ssh.closeCalls == 1 }
        await #expect(throws: RouteError.timeout) { _ = try await opening.value }
    }

    @Test func anUnclaimedLinkReleasesAllWatchers() async throws {
        let clock = TestNetworkClock()
        let lab = ScreenLab(clock: clock.access)
        var link: VerifiedLink? = try await lab.open()
        let ssh = try #require(lab.transport.connections.first)
        try await until { ssh.blockedCalls == 2 && clock.waits.contains(.seconds(30)) }
        #expect(await link?.loss == nil)
        link = nil
        try await until { ssh.closeCalls == 1 && ssh.blockedCalls == 0 && clock.waits.isEmpty }
        #expect(ssh.channels[0].closeCalls == 1)
    }
}

extension LifetimeTests {
    @Test func cancellingAReadReleasesTheStream() async throws {
        let lab = ScreenLab()
        let link = try await lab.open()
        let stream = try #require(link.consume())
        let reader = Task { try await stream.read(upTo: 1) }
        reader.cancel()
        let ssh = lab.transport.connections[0]
        try await until { ssh.closeCalls == 1 }
        await #expect(throws: RouteError.access(.cancelled)) { _ = try await reader.value }
        #expect(await link.loss == .access(.cancelled))
    }

    @Test func expiredDialDoesNotBlockCancellationOfTheNext() async throws {
        let clock = TestNetworkClock()
        let lab = ScreenLab(clock: clock.access)
        lab.resolver.set(["100.64.0.1", "100.64.0.2"])
        lab.transport.script.dial = { _ in .hangs }
        let login = Task { try await lab.open() }
        try await until { clock.waits.contains(.milliseconds(250)) && clock.waits.contains(.seconds(15)) }
        clock.advance(.milliseconds(250))
        try await until { lab.transport.connections.count == 2 && clock.waits.contains(.seconds(15)) }
        let first = lab.transport.connections[0]
        first.holdsClosing = true
        defer { first.holdsClosing = false }
        clock.advance(.milliseconds(14_750))
        try await until { first.closeCalls == 1 }
        login.cancel()
        try await until { lab.transport.connections[1].closeCalls == 1 }
        first.holdsClosing = false
        await #expect(throws: RouteError.access(.cancelled)) { _ = try await login.value }
        #expect(lab.transport.connections.map(\.closeCalls) == [1, 1])
    }
}

extension LifetimeTests {
    @Test func rekeyBeforeChannelConfirmationOutranksTheAlarm() async throws {
        let clock = TestNetworkClock()
        let lab = ScreenLab(clock: clock.access)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        lab.transport.script.opening = { _ in gate.wait() }
        let opening = Task { try await lab.open() }
        try await until { lab.transport.connections.first?.openCalls == 1 && clock.waits.contains(.seconds(30)) }
        let ssh = lab.transport.connections[0]
        ssh.present(FakeKey.b, rekey: true)
        try await until { ssh.closeCalls == 1 }
        clock.advance(.seconds(30))
        await #expect(throws: RouteError.access(.hostKeyMismatch(FakeKey.b.display))) { _ = try await opening.value }
        #expect(ssh.channels.isEmpty)
    }
}

extension LifetimeTests {
    private enum Phase: CaseIterable { case dns, dial, key, authentication, channel }

    @Test func cancellationAndDeadlineKeepTheirOriginInEveryPhase() async throws {
        for phase in Phase.allCases {
            for timedOut in [false, true] {
                for closeReason in [SSHCode.unreachable, .dropped] {
                    try await interrupt(phase, timedOut: timedOut, closeReason: closeReason)
                }
            }
        }
    }

    private func interrupt(_ phase: Phase, timedOut: Bool, closeReason: SSHCode) async throws {
        let clock = TestNetworkClock()
        let (dns, answer) = AsyncStream<Void>.makeStream()
        let channel = DispatchSemaphore(value: 0)
        defer { answer.finish(); channel.signal() }
        let lab = ScreenLab(clock: clock.access) {
            for await _ in dns { break }
        }
        lab.transport.script.closeReason = closeReason
        switch phase {
        case .dns: break
        case .dial: lab.transport.script.dial = { _ in .hangs }
        case .key: lab.transport.script.login = { _ in }
        case .authentication: lab.transport.script.trusted = { _ in }
        case .channel: lab.transport.script.opening = { _ in channel.wait() }
        }
        let login = Task { try await lab.open() }
        defer { login.cancel() }
        try await until { lab.resolver.calls.count == 1 && clock.waits.contains(.seconds(30)) }
        // At TCP there are ten seconds left overall, less than the per-dial cap.
        clock.advance(.seconds(20))
        if phase != .dns {
            answer.finish()
            try await until {
                guard let ssh = lab.transport.connections.first else { return false }
                switch phase {
                case .dial: return ssh.blockedCalls > 0
                case .key: return !ssh.loginUsers.isEmpty && ssh.blockedCalls > 0
                case .authentication: return ssh.decisions == [true]
                case .channel: return ssh.openCalls == 1
                case .dns: return false
                }
            }
        }
        try await until { clock.waits.contains(.seconds(10)) }
        let ssh = lab.transport.connections.first
        ssh?.holdsClosing = true
        defer { ssh?.holdsClosing = false }
        if timedOut { clock.advance(.seconds(10)) } else { login.cancel() }
        if let ssh {
            // The other interruption arrives while teardown is still pending.
            try await until { ssh.closeCalls == 1 }
            if timedOut { login.cancel() } else { clock.advance(.seconds(10)) }
            ssh.holdsClosing = false
        }
        let expected = timedOut ? RouteError.timeout : .access(.cancelled)
        await #expect(throws: expected) { _ = try await login.value }
        #expect(lab.transport.connections.map(\.closeCalls) == (phase == .dns ? [] : [1]))
        #expect(lab.transport.connections.allSatisfy { $0.channels.isEmpty })
    }
}

extension LifetimeTests {
    @Test func retainedReplyBeforeChannelEnd() async throws {
        for drop in [false, true] {
            let lab = ScreenLab()
            let link = try await lab.open()
            let stream = try #require(link.consume())
            let ssh = lab.transport.connections[0]
            let channel = ssh.channels[0]
            let losses = Mutex<[RouteError]>([])
            _ = await stream.attach { cause in losses.withLock { $0.append(cause) } }
            await stream.passwordSupplied()
            try await stream.writeResponse { $0.append(contentsOf: repeatElement(0, count: 16)) }
            let refusal: [UInt8] = [0, 0, 0, 1]
            if drop {
                channel.send(refusal)
                ssh.end(.dropped)
                try await until { await stream.observedEnd }
                #expect(await link.loss == .access(.dropped))
                #expect(try await stream.read(upTo: 4) == refusal)
            } else {
                // Leave a complete payload in front of EOF while the reader drains
                // the channel. Consume it in small pieces before asking for more.
                let payload = Array(repeating: UInt8(42), count: 4096)
                channel.send(payload)
                try await until { ssh.blockedCalls == 2 }
                channel.finish(.eof)
                try await until { await stream.eof && ssh.blockedCalls == 1 }
                var received: [UInt8] = []
                while received.count < payload.count {
                    received += try await stream.read(upTo: 16)
                    await Task.yield()
                }
                #expect(received == payload)
            }
            #expect(losses.withLock { $0.isEmpty })
            if !drop {
                let read = Task { try await stream.read(upTo: 1) }
                defer { read.cancel() }
                try await until { ssh.closeCalls == 1 }
                await #expect(throws: RouteError.access(.dropped)) { _ = try await read.value }
                #expect(losses.withLock { $0 } == [.access(.dropped)])
            }
            await stream.close()
        }
    }

    @available(macOS 26, iOS 26, *)
    @Test(arguments: [false, true])
    func ownerCloseWithPasswordWriteBlocked(_ queued: Bool) async throws {
        func submit(_ stream: isolated RouteStream) -> Task<Void, any Error> {
            Task.immediate {
                try await stream.writeResponse { $0.append(contentsOf: repeatElement(0, count: 16)) }
            }
        }

        let lab = ScreenLab()
        let losses = Mutex<[RouteError]>([])
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui) {
            _, cause in losses.withLock { $0.append(cause) }
        }
        let stream = try #require(link.consume())
        _ = await stream.attach { cause in losses.withLock { $0.append(cause) } }
        let ssh = lab.transport.connections[0]
        let channel = ssh.channels[0]
        channel.holdsWrites = true
        defer { channel.holdsWrites = false }
        let first = queued ? Task { try await stream.write([1]) } : nil
        if queued { try await until { ssh.blockedCalls == 3 } }
        await stream.passwordSupplied()
        let write = await submit(stream)
        try await until { ssh.blockedCalls == 3 }
        let close = Task { await stream.close() }
        try await until { channel.isClosed }
        channel.holdsWrites = false
        await close.value
        if let first {
            await #expect(throws: RouteError.access(.cancelled)) { try await first.value }
        }
        await #expect(throws: RouteError.access(.cancelled)) { try await write.value }
        #expect(await link.loss == nil)
        #expect(losses.withLock { $0.isEmpty })
        #expect(channel.written.isEmpty)
    }
}

extension LifetimeTests {
    @Test(arguments: [false, true]) func winnerLogsInWhileExpiredDialCloses(_ lateAlarm: Bool) async throws {
        let clock = TestNetworkClock()
        // Deliver only the expiry first, leaving the stagger alarm late.
        let lab = ScreenLab(clock: AccessClock(now: clock.access.now, sleep: { duration in
            try await clock.access.sleep(!lateAlarm && duration == .milliseconds(250) ? .seconds(29) : duration)
        }))
        lab.resolver.set(["100.64.0.1", "100.64.0.2"])
        lab.transport.script.dial = { address in
            if address == "100.64.0.1" { return .hangs }
            if lateAlarm { clock.advance(.milliseconds(14_750), wakeSleepers: false) }
            return .connects
        }
        let login = Task { try await lab.open() }
        defer { login.cancel() }
        try await until {
            lab.transport.connections.first?.blockedCalls == 1 && clock.waits.contains(.seconds(15))
        }
        let first = lab.transport.connections[0]
        first.holdsClosing = true
        defer { first.holdsClosing = false }
        if lateAlarm { try await until { clock.waits.contains(.milliseconds(250)) } }
        clock.advance(lateAlarm ? .milliseconds(250) : .seconds(15))
        try await until { first.closeCalls == 1 && lab.transport.connections.last?.openCalls == 1 }
        let link = try await login.value
        #expect(first.loginUsers.isEmpty)
        await link.close()
    }
}
