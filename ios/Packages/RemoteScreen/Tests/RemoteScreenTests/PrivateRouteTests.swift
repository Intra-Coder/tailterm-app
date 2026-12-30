import AccessTesting
import PrivateRoute
@testable import RemoteScreen
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1))) struct PrivateRouteTests {
    @Test func aRekeyOutranksADropThroughoutTheVisit() async throws {
        for stage in 0...2 {
            let lab = ScreenLab()
            lab.transport.script.loopback = { $0.send(success + setup(1, 1)) }
            let attempt = RouteAttempt(lab.machine)
            let losses = Mutex<[RouteError]>([])
            let link = try await PrivateRoute(access: lab.access).connect(attempt, ui: lab.ui) { source, cause in
                #expect(source === attempt)
                losses.withLock { $0.append(cause) }
            }
            let ssh = try #require(lab.transport.connections.first)
            let channel = try #require(ssh.channels.first)
            let mismatch = RouteError.access(.hostKeyMismatch(FakeKey.b.display))
            func rekey() async {
                ssh.present(FakeKey.b, rekey: true)
                ssh.end(.dropped)
                while losses.withLock({ $0.isEmpty }) { await Task.yield() }
            }
            if stage == 0 { await rekey() }
            let screen = try #require(await RemoteScreen.open(link))
            try #require(await RemoteScreen.open(link) == nil)
            if stage > 0 { #expect(await screen.next() == .passwordRequired) }
            if stage == 2 {
                await submit(screen)
                #expect(await screen.next() == .connected(width: 1, height: 1))
                channel.send(update(raw(1, 1, [0xabcdef])))
                #expect(await screen.next() == frame(1, 1, [0xabcdef]))
                #expect(channel.written.starts(with: authenticated))
            }
            if stage > 0 { await rekey() }
            #expect(await screen.next() == .closed(.hostKeyMismatch))
            #expect(await screen.next() == nil)
            #expect(await link.loss == mismatch)
            #expect(losses.withLock { $0 } == [mismatch])
            #expect(!mismatch.canRetry && !ScreenEnd.hostKeyMismatch.canRetry)
            if stage == 0 { #expect(channel.written.isEmpty) }
            if stage == 1 {
                await submit(screen)
                #expect(channel.written == choice)
            }
            // The loss is announced while SSH may still be closing. Its report proves that the
            // visit has started closing, so this only joins that release and starts no other.
            await link.close()
            let closes = (ssh: ssh.closeCalls, channel: channel.closeCalls)
            #expect(closes == (ssh: 1, channel: 1), "stage \(stage)")
        }
    }
}

@Test(.timeLimit(.minutes(1))) func oneNetworkBudgetAcrossApprovalChannelAndPassword() async throws {
    let clock = TestNetworkClock()
    let lab = ScreenLab(clock: clock.access)
    lab.transport.script.trusted = { _ in }
    lab.transport.script.loopback = { $0.send(greeting) }
    let login = Task { try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui) }
    while lab.transport.connections.first?.decisions != [true] { await Task.yield() }
    let ssh = lab.transport.connections[0]
    clock.advance(.seconds(23))
    ssh.banner("https://login.tailscale.com/a/test")
    while lab.ui.approvals.isEmpty { await Task.yield() }
    clock.advance(.seconds(300))
    ssh.emit(.loggedIn)
    let link = try await login.value
    clock.advance(.seconds(4))
    let screen = try #require(await RemoteScreen.open(link))
    #expect(await screen.next() == .passwordRequired)
    clock.advance(.seconds(300))
    await submit(screen)
    while !clock.waits.contains(.seconds(3)) { await Task.yield() }
    clock.advance(.seconds(2))
    #expect(ssh.closeCalls == 0)
    clock.advance(.seconds(1))
    #expect(await screen.next() == .closed(.timeout))
    #expect(lab.transport.connections.count == 1)
}

@Test(.timeLimit(.minutes(1))) func unreadPaddingCannotHideChannelLossDuringPassword() async throws {
    let lab = ScreenLab()
    lab.transport.script.loopback = { $0.send(greeting) }
    let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
    let screen = try #require(await RemoteScreen.open(link))
    #expect(await screen.next() == .passwordRequired)
    let channel = try #require(lab.transport.connections.first?.channels.first)
    channel.send(Array(repeating: 0, count: 128 * 1024))
    channel.finish(.eof)
    let end = ContinuousClock.now + .seconds(3)
    while await link.loss == nil, ContinuousClock.now < end { await Task.yield() }
    try #require(await link.loss == .access(.dropped))
    #expect(await screen.next() == .closed(.routeLost))
    #expect(channel.written == choice)
}

@Test(.timeLimit(.minutes(1))) func retainedLossBeforeTheMotorHasOneTerminalCause() async throws {
    let lab = ScreenLab()
    lab.transport.script.loopback = { $0.send(greeting) }
    let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
    let ssh = try #require(lab.transport.connections.first)
    ssh.end(.dropped)
    while await link.loss == nil { await Task.yield() }
    let screen = try #require(await RemoteScreen.open(link))
    #expect(await screen.next() == .closed(.routeLost))
    #expect(await screen.next() == nil)
    #expect(await link.loss == .access(.dropped))
    #expect(ssh.channels[0].written.isEmpty)
}

private func withinVisit(_ ready: () async -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(3)
    while !(await ready()) {
        try #require(ContinuousClock.now < end)
        await Task.yield()
    }
}

extension PrivateRouteTests {
    @Test func cancelBeforeAndAfterLinkDelivery() async throws {
        let opening = ScreenLab()
        opening.transport.script.trusted = { _ in }
        let login = Task {
            try await PrivateRoute(access: opening.access).connect(RouteAttempt(opening.machine), ui: opening.ui)
        }
        try await withinVisit { opening.transport.connections.first?.decisions == [true] }
        login.cancel()
        let failure = await login.result
        guard case .failure(let error as RouteError) = failure else {
            Issue.record("Expected a cancelled route")
            return
        }
        #expect(error == .access(.cancelled))
        #expect(!error.canRetry)

        let lab = ScreenLab()
        lab.transport.script.loopback = { $0.send(greeting) }
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
        let screen = try #require(await RemoteScreen.open(link))
        try #require(await screen.next() == .passwordRequired)
        await screen.close()
        #expect(await screen.next() == .closed(.closedByOwner))
        #expect(ScreenEnd.closedByOwner.canRetry)
    }

    @Test func refusedPasswordFollowedByEOF() async throws {
        for index in 0..<100 {
            let lab = ScreenLab()
            lab.transport.script.loopback = { $0.send(greeting) }
            let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
            let screen = try #require(await RemoteScreen.open(link))
            try #require(await screen.next() == .passwordRequired)
            let channel = lab.transport.connections[0].channels[0]
            await submit(screen)
            try await withinVisit { channel.written.count == choice.count + 16 }
            let refusal = u32(1) + u32(5) + Array("wrong".utf8)
            if index.isMultiple(of: 2) {
                channel.send(Array(refusal.prefix(2)))
                channel.send(Array(refusal.dropFirst(2)))
            } else {
                channel.send(refusal)
            }
            channel.finish(.eof)
            try #require(await screen.next() == .closed(.authenticationFailed))
            #expect(await screen.next() == nil)
        }
    }

    @Test func refusedPasswordFollowedByADrop() async throws {
        for _ in 0..<100 {
            let lab = ScreenLab()
            lab.transport.script.loopback = { $0.send(greeting) }
            let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
            let screen = try #require(await RemoteScreen.open(link))
            try #require(await screen.next() == .passwordRequired)
            let ssh = lab.transport.connections[0]
            await submit(screen)
            try await withinVisit { ssh.channels[0].written.count == choice.count + 16 }
            ssh.channels[0].send(u32(1) + u32(5) + Array("wrong".utf8))
            ssh.end(.dropped)
            try #require(await screen.next() == .closed(.authenticationFailed))
            #expect(await screen.next() == nil)
        }
    }

    @Test func eofWithoutAPasswordResultIsALoss() async throws {
        let lab = ScreenLab()
        lab.transport.script.loopback = { $0.send(greeting) }
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
        let screen = try #require(await RemoteScreen.open(link))
        try #require(await screen.next() == .passwordRequired)
        let channel = lab.transport.connections[0].channels[0]
        await submit(screen)
        try await withinVisit { channel.written.count == choice.count + 16 }
        channel.finish(.eof)
        #expect(await screen.next() == .closed(.routeLost))
        #expect(await link.loss == .access(.dropped))
        #expect(await screen.next() == nil)
    }

    @Test func aLargeFrameResumesTheReaderAfterThePassword() async throws {
        let lab = ScreenLab()
        lab.transport.script.loopback = { $0.send(greeting) }
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
        let screen = try #require(await RemoteScreen.open(link))
        try #require(await screen.next() == .passwordRequired)
        let channel = lab.transport.connections[0].channels[0]
        await submit(screen)
        try await withinVisit { channel.written.count == choice.count + 16 }
        let pixels = [UInt32](repeating: 0xabcdef, count: 400 * 300)
        let data = u32(0) + setup(400, 300) + update(raw(400, 300, pixels))
        // Force the producer to reach its high water mark before the last byte.
        channel.send(Array(data.dropLast()))
        channel.send([data.last!])
        let done = Mutex(false)
        let consumer = Task {
            #expect(await screen.next() == .connected(width: 400, height: 300))
            #expect(await screen.next() == frame(400, 300, pixels))
            done.withLock { $0 = true }
        }
        defer { consumer.cancel() }
        try await withinVisit { done.withLock { $0 } }
        await screen.close()
    }

    private func leave(_ lab: ScreenLab, connected: Bool) async throws {
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
        let screen = try #require(await RemoteScreen.open(link))
        try #require(await screen.next() == .passwordRequired)
        if connected {
            await submit(screen)
            try #require(await screen.next() == .connected(width: 1, height: 1))
        }
    }

    @Test func abandoningTheVisitClosesSSH() async throws {
        for connected in [false, true] {
            let lab = ScreenLab()
            lab.transport.script.loopback = { $0.send(success + setup(1, 1)) }
            try await leave(lab, connected: connected)
            let ssh = lab.transport.connections[0]
            try await withinVisit { ssh.closeCalls == 1 && ssh.blockedCalls == 0 }
            #expect(ssh.channels[0].closeCalls == 1)
        }
    }

    @Test func cancellingTheEventConsumerClosesSSH() async throws {
        let lab = ScreenLab()
        lab.transport.script.loopback = { $0.send(greeting) }
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
        let screen = try #require(await RemoteScreen.open(link))
        try #require(await screen.next() == .passwordRequired)
        let ssh = lab.transport.connections[0]
        let consumer = Task { await screen.next() }
        consumer.cancel()
        try await withinVisit { ssh.closeCalls == 1 && ssh.blockedCalls == 0 }
        #expect(await consumer.value == nil)
        #expect(await screen.next() == .closed(.cancelled))
        #expect(await screen.next() == nil)
        #expect(ssh.channels[0].closeCalls == 1)
    }
}

extension PrivateRouteTests {
    @Test func rejectionPrecedesBlockedSSHRelease() async throws {
        for _ in 0..<20 {
            let lab = ScreenLab()
            lab.transport.script.loopback = { $0.send(greeting) }
            let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
            let screen = try #require(await RemoteScreen.open(link))
            try #require(await screen.next() == .passwordRequired)
            let ssh = lab.transport.connections[0]
            let channel = ssh.channels[0]
            ssh.holdsClosing = true
            defer { ssh.holdsClosing = false }
            await submit(screen)
            try await withinVisit { channel.written.count == choice.count + 16 }
            channel.send([0, 0])
            channel.send([0, 1])
            ssh.end(.dropped)
            let received = Mutex<ScreenEvent?>(nil)
            let consumer = Task {
                let event = await screen.next()
                received.withLock { $0 = event }
            }
            defer { consumer.cancel() }
            try await withinVisit { ssh.closeCalls == 1 && received.withLock { $0 != nil } }
            try #require(received.withLock { $0 } == .closed(.authenticationFailed))
            #expect(ssh.holdsClosing)
            ssh.holdsClosing = false
            await link.close()
            #expect(ssh.closeCalls == 1 && channel.closeCalls == 1)
        }
    }
}

extension PrivateRouteTests {
    /// A loss before the handoff starts the motor with that cause. Once open, the motor hears
    /// a loss on the same link even while release is blocked.
    @Test func theHandoffIsWhereTheMotorBeginsToDecide() async throws {
        // Before the reader runs, cancellation must preserve what arrived at the handoff.
        let engine = ScreenEngine(link: Peer())
        await engine.begin(after: .machineRemoved)
        await engine.cancel()
        #expect(await engine.next() == .closed(.machineRemoved))

        for before in [true, false] {
            for removed in [true, false] {
                let lab = ScreenLab()
                lab.transport.script.loopback = { $0.send(greeting) }
                let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
                let ssh = lab.transport.connections[0]
                ssh.holdsClosing = true
                defer { ssh.holdsClosing = false }
                func lose() async throws {
                    if removed { try await lab.withdrawTrust() } else { ssh.present(FakeKey.c, rekey: true) }
                    try await withinVisit { await link.loss != nil }
                }
                if before { try await lose() }
                let screen = try #require(await RemoteScreen.open(link))
                if !before {
                    try #require(await screen.next() == .passwordRequired)
                    try await lose()
                }
                let leaving = before ? Task { await screen.cancel() } : nil
                let received = Mutex<ScreenEvent?>(nil)
                let consumer = Task {
                    var end: ScreenEvent?
                    repeat { end = await screen.next() } while end == .passwordRequired
                    received.withLock { $0 = end }
                }
                defer { consumer.cancel() }
                try await withinVisit { ssh.closeCalls == 1 && received.withLock { $0 != nil } }
                let expected: ScreenEnd = removed ? .machineRemoved : .hostKeyMismatch
                #expect(received.withLock { $0 } == .closed(expected), "before \(before), removed \(removed)")
                #expect(await link.loss == .access(removed ? .machineRemoved : .hostKeyMismatch(FakeKey.c.display)))
                ssh.holdsClosing = false
                await leaving?.value
                await link.close()
                #expect(ssh.closeCalls == 1 && ssh.channels[0].written.count <= choice.count)
            }
        }
    }
}

extension PrivateRouteTests {
    @Test func sceneKeepsPasswordAndDictationAcrossViews() async throws {
        let lab = ScreenLab()
        lab.transport.script.loopback = { $0.send(success + setup()) }
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
        let screen = try #require(await RemoteScreen.open(link))
        let ssh = lab.transport.connections[0]
        let channel = ssh.channels[0]
        final class Scene: Sendable {
            let events = Mutex<[ScreenEvent]>([])
        }
        let state = Scene()
        let scene = Task {
            while let event = await screen.next() {
                state.events.withLock { $0.append(event) }
                if case .closed = event { break }
            }
        }
        defer { scene.cancel() }

        // Each view reads the scene's snapshot and waits for local callbacks.
        func recreate(_ expected: ScreenEvent) async throws {
            try await withinVisit { state.events.withLock { $0.last } == expected }
            let callbacks = AsyncStream<Void>.makeStream()
            let ready = AsyncStream<Void>.makeStream()
            let view = Task {
                let snapshot = state.events.withLock { $0.last }
                ready.continuation.yield()
                for await _ in callbacks.stream {}
                return snapshot
            }
            for await _ in ready.stream { break }
            view.cancel()
            #expect(await view.value == expected)
            let replacement = Task { state.events.withLock { $0.last } }
            #expect(await replacement.value == expected)
        }

        try await recreate(.passwordRequired)
        await submit(screen)
        let connected = ScreenEvent.connected(width: 4, height: 3)
        try await withinVisit { state.events.withLock { $0.last } == connected && ssh.blockedCalls == 2 }
        channel.holdsWrites = true
        defer { channel.holdsWrites = false }
        let pair: [RemoteInput] = [.key(keysym: 65, pressed: true), .key(keysym: 65, pressed: false)]
        let sending = Task { await screen.admit(Array(repeating: pair, count: 500).flatMap { $0 }) }
        try await withinVisit { ssh.blockedCalls == 3 }
        try await recreate(connected)
        channel.holdsWrites = false
        #expect(await sending.value)
        let packets = Array(repeating: hex("04010000000000410400000000000041"), count: 500).flatMap { $0 }
        try await withinVisit { channel.written.suffix(packets.count).elementsEqual(packets) }
        await screen.close()
        await scene.value
        #expect(state.events.withLock { $0 } == [.passwordRequired, connected, .closed(.closedByOwner)])
    }
}

extension PrivateRouteTests {
    @Test func closingWithPasswordResponseBlockedDoesNotReportCancellation() async throws {
        let lab = ScreenLab()
        lab.transport.script.loopback = { $0.send(greeting) }
        let losses = Mutex<[RouteError]>([])
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui) { _, error in
            losses.withLock { $0.append(error) }
        }
        let screen = try #require(await RemoteScreen.open(link))
        try #require(await screen.next() == .passwordRequired)
        let ssh = try #require(lab.transport.connections.first)
        let channel = try #require(ssh.channels.first)
        let writesBeforePassword = channel.sendCalls
        channel.holdsWrites = true
        ssh.holdsClosing = true
        defer {
            channel.holdsWrites = false
            ssh.holdsClosing = false
        }
        await submit(screen)
        try await withinVisit { channel.sendCalls == writesBeforePassword + 1 }
        let closing = Task { await screen.close() }
        defer { closing.cancel() }
        #expect(await screen.next() == .closed(.closedByOwner))
        try await withinVisit { ssh.closeCalls == 1 }
        #expect(await link.loss == nil)
        #expect(losses.withLock { $0.isEmpty })
        #expect(channel.written == choice)
        ssh.holdsClosing = false
        await link.waitForRelease()
        await closing.value
        #expect(losses.withLock { $0.isEmpty })
        #expect(ssh.blockedCalls == 0 && channel.closeCalls == 1)
    }
}

extension PrivateRouteTests {
    @Test(arguments: [false, true]) func liveFrameIsInvalidatedBeforeSSHRelease(_ rekey: Bool) async throws {
        let lab = ScreenLab()
        lab.transport.script.loopback = { $0.send(success + setup(1, 1)) }
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
        let screen = try #require(await RemoteScreen.open(link))
        try #require(await screen.next() == .passwordRequired)
        await submit(screen)
        try #require(await screen.next() == .connected(width: 1, height: 1))
        let ssh = try #require(lab.transport.connections.first)
        ssh.channels[0].send(update(raw(1, 1, [0xabcdef])))
        guard case .frame(let snapshot) = await screen.next() else {
            Issue.record("Expected an image")
            return
        }
        try #require(snapshot.pixels != nil)
        ssh.holdsClosing = true
        defer { ssh.holdsClosing = false }
        let received = Mutex<ScreenEvent?>(nil)
        let consumer = Task {
            let event = await screen.next()
            received.withLock { $0 = event }
        }
        defer { consumer.cancel() }

        if rekey { ssh.present(FakeKey.b, rekey: true) } else { ssh.end(.dropped) }
        try await withinVisit { ssh.closeCalls == 1 && received.withLock { $0 != nil } }
        #expect(received.withLock { $0 } == .closed(rekey ? .hostKeyMismatch : .routeLost))
        #expect(snapshot.pixels == nil)
        #expect(ssh.holdsClosing)

        ssh.holdsClosing = false
        await link.waitForRelease()
    }
}
