@_spi(PrivateRoute) import Access
import AccessTesting
import Dispatch
@_spi(RFB) @testable import PrivateRoute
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

private let approvalBanner = "https://login.tailscale.com/a/test"

@Test(.timeLimit(.minutes(1))) func oneNetworkBudgetAcrossApprovalChannelAndPassword() async throws {
    let clock = TestNetworkClock()
    let lab = ScreenLab(clock: clock.access)
    lab.transport.script.trusted = { _ in }
    lab.transport.script.loopback = { $0.send(greeting) }
    let login = Task { try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui) }
    while lab.transport.connections.first?.decisions != [true] { await Task.yield() }
    let ssh = lab.transport.connections[0]
    clock.advance(.seconds(23))
    ssh.banner(approvalBanner)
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
        #expect(error.canRetry)
        #expect(!RouteError.access(.identityReplaced).canRetry)
        #expect(!RouteError.access(.machineRemoved).canRetry)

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

    @Test func refusalSurvivesSSHObserverBeforeRead() async throws {
        let lab = ScreenLab()
        lab.transport.script.loopback = { $0.send(greeting) }
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
        let ssh = lab.transport.connections[0]
        let opened = await RouteStream.$beforeResult.withValue({ stream in
            ssh.channels[0].send(u32(1) + u32(5) + Array("wrong".utf8))
            ssh.end(.dropped)
            try await withinVisit { await stream.observedEnd }
        }) {
            await RemoteScreen.open(link)
        }
        let screen = try #require(opened)
        try #require(await screen.next() == .passwordRequired)
        await submit(screen)
        #expect(await screen.next() == .closed(.authenticationFailed))
        #expect(await screen.next() == nil)
        #expect(ssh.closeCalls == 1)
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
    /// The same pair on both sides of the handoff. A loss on record before it is the cause, even if
    /// the motor accepts a cancellation first. After it, RL3 holds.
    @Test func theHandoffIsWhereTheMotorBeginsToDecide() async throws {
        // Cancel before the reader can rediscover the loss on its own.
        let peer = Peer()
        await peer.retainLoss(.machineRemoved)
        let engine = ScreenEngine(link: peer)
        await engine.begin(after: .machineRemoved)
        await engine.cancel()
        #expect(await engine.next() == .closed(.machineRemoved))

        for before in [true, false] {
            for removed in [true, false] {
                let lab = ScreenLab()
                lab.transport.script.loopback = { $0.send(greeting) }
                let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
                let ssh = lab.transport.connections[0]
                // The link cannot tell the motor of its loss before the release ends.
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
                let leaving = Task { await screen.cancel() }
                var end: ScreenEvent?
                repeat { end = await screen.next() } while end == .passwordRequired
                let expected: ScreenEnd = !removed ? .hostKeyMismatch : before ? .machineRemoved : .cancelled
                #expect(end == .closed(expected), "before \(before), removed \(removed)")
                #expect(await link.loss == .access(removed ? .machineRemoved : .hostKeyMismatch(FakeKey.c.display)))
                ssh.holdsClosing = false
                await leaving.value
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
    @Test func ownerLeavesDuringPasswordWrite() async throws {
        let lab = ScreenLab(), losses = Mutex<[RouteError]>([])
        lab.transport.script.loopback = { $0.send(greeting) }
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui) {
            _, error in losses.withLock { $0.append(error) }
        }
        let screen = try #require(await RemoteScreen.open(link))
        try #require(await screen.next() == .passwordRequired)
        let ssh = lab.transport.connections[0], channel = ssh.channels[0]
        channel.holdsWrites = true
        defer { channel.holdsWrites = false }
        await submit(screen)
        try await withinVisit { ssh.blockedCalls == 3 }
        let leaving = Task { await screen.close() }
        try await withinVisit { channel.isClosed }
        channel.holdsWrites = false
        await leaving.value
        #expect(await screen.next() == .closed(.closedByOwner))
        #expect(await screen.next() == nil)
        #expect(channel.written == choice)
        #expect(await link.loss == nil)
        #expect(losses.withLock { $0.isEmpty })
    }

    @Test func sceneCancelsReturningLinkWithoutWaitingForClosed() async throws {
        let lab = ScreenLab(), route = PrivateRoute(access: lab.access)
        let attempt = RouteAttempt(lab.machine, port: RemotePort("5999")!)
        let returned = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let action = Mutex<RouteError?>(nil)
        let scene = Task { () throws -> RouteError? in
            let link = try await route.connect(attempt, ui: lab.ui)
            returned.continuation.yield()
            // The scene has not yet handled the result of connect.
            for await _ in resume.stream {}
            if let end = action.withLock({ $0 }) {
                await link.close()
                #expect(await link.loss == .access(.cancelled))
                return end
            }
            Issue.record("Unexpected handoff to the motor")
            return nil
        }
        for await _ in returned.stream { break }
        action.withLock { $0 = .access(.cancelled) }
        scene.cancel()
        resume.continuation.finish()
        let end = try #require(try await scene.value)
        #expect(end == .access(.cancelled))
        try #require(end.canRetry)
        let first = lab.transport.connections[0]
        #expect(first.closeCalls == 1 && first.channels[0].written.isEmpty)
        let retry = RouteAttempt(lab.machine, port: attempt.port)
        let link = try await route.connect(retry, ui: lab.ui)
        #expect(lab.transport.connections.map(\.forwardPort) == [5999, 5999])
        await link.close()
    }
}

extension PrivateRouteTests {
    // The part of the scene before the first frame. The consumer outlives each opening task.
    private enum Exit: CaseIterable { case cancel, back, background, closeWindow, replace }
    private enum ReturnPoint: CaseIterable { case connect, open }

    private actor Scene {
        private var pause: ReturnPoint?
        private let resume = AsyncStream<Void>.makeStream()
        private(set) var waiting = false
        private var leaving: Exit?
        private(set) var port = RemotePort.standard

        init(pause: ReturnPoint? = nil) { self.pause = pause }

        private func returned(_ point: ReturnPoint) async {
            guard pause == point else { return }
            pause = nil
            waiting = true
            for await _ in resume.stream {}
            waiting = false
        }

        func proceed() { resume.continuation.finish() }

        let lab = ScreenLab()
        private var current: RouteAttempt?
        private var activeScreen: RemoteScreen?
        private var cancelOpening: (() -> Void)?
        private(set) var switchPending = false
        private(set) var events: [ScreenEvent] = []
        private(set) var ends: [RouteError] = []
        var idle: Bool { current == nil }

        func requestSwitch(port: RemotePort? = nil) async {
            if let port { self.port = port }
            guard current != nil else {
                start()
                return
            }
            await leave(.replace)
        }

        func leave(_ exit: Exit = .cancel) async {
            switchPending = exit == .replace
            guard let current else { return }
            if exit == .background && current.approval == .pending { return }
            leaving = exit
            if let activeScreen {
                if exit == .background { await activeScreen.background() }
                else { await activeScreen.close() }
            } else {
                cancelOpening?()
            }
        }

        private func start() {
            let attempt = RouteAttempt(lab.machine, port: port)
            current = attempt
            let login = Task { try await PrivateRoute(access: lab.access).connect(attempt, ui: lab.ui) }
            cancelOpening = { login.cancel() }
            Task {
                do {
                    let link = try await login.value
                    await returned(.connect)
                    if leaving == nil {
                        let opening = Task { await RemoteScreen.open(link) }
                        cancelOpening = { opening.cancel() }
                        let screen = try #require(await opening.value)
                        await returned(.open)
                        activeScreen = screen
                        if let leaving {
                            if leaving == .background { await screen.background() }
                            else { await screen.close() }
                        }
                        while let event = await screen.next() {
                            if case .closed = event {
                                events.append(event)
                                break
                            }
                            if leaving == nil { events.append(event) }
                            else {
                                Issue.record("Unexpected event after exit")
                                await screen.close()
                            }
                        }
                        await screen.close()
                    }
                    await link.close()
                } catch let error as RouteError {
                    ends.append(error)
                } catch {
                    Issue.record(error)
                }
                finish()
            }
        }

        private func finish() {
            let restart = switchPending
            leaving = nil
            current = nil
            activeScreen = nil
            cancelOpening = nil
            switchPending = false
            if restart { start() }
        }
    }

    @Test func leavingAtEitherReturnClosesSSH() async throws {
        for point in ReturnPoint.allCases {
            for exit in Exit.allCases {
                let scene = Scene(pause: point), lab = scene.lab
                lab.transport.script.loopback = { $0.send(greeting) }
                await scene.requestSwitch()
                try await withinVisit { await scene.waiting }
                let first = lab.transport.connections[0]
                lab.transport.script.trusted = { _ in
                    #expect(first.closeCalls == 1)
                }
                await scene.leave(exit)
                await scene.proceed()
                try await withinVisit {
                    if await scene.events.contains(.passwordRequired) { return true }
                    if exit == .replace { return lab.transport.connections.count == 2 }
                    return await scene.idle
                }
                let context = Comment(rawValue: "\(point), \(exit)")
                #expect(first.closeCalls == 1 && first.channels[0].closeCalls == 1, context)
                let expected: ScreenEnd = exit == .background ? .background : .closedByOwner
                #expect(await scene.events == (point == .connect ? [] : [.closed(expected)]), context)
                #expect(lab.transport.connections.count == (exit == .replace ? 2 : 1), context)
                await scene.leave()
                try await withinVisit { await scene.idle }
            }
        }
    }

    @Test func leavingDiscardsSwitchButKeepsPort() async throws {
        for exit in [Exit.back, .background, .closeWindow] {
            for change in [false, true] {
                let scene = Scene(pause: .connect), lab = scene.lab
                let selected = RemotePort("5999")!
                await scene.requestSwitch(port: change ? .standard : selected)
                try await withinVisit { await scene.waiting }
                await scene.requestSwitch(port: change ? selected : nil)
                await scene.leave(exit)
                await scene.proceed()
                try await withinVisit {
                    if lab.transport.connections.count > 1 { return true }
                    return await scene.idle
                }
                try #require(lab.transport.connections.count == 1)
                #expect(await scene.port == selected)
                lab.transport.script.loopback = { $0.send(greeting) }
                await scene.requestSwitch()
                try await withinVisit { await scene.events.last == .passwordRequired }
                #expect(lab.transport.connections.last?.forwardPort == selected.number)
                await scene.leave()
                try await withinVisit { await scene.idle }
            }
        }
    }

    @Test func switchingWhilePasswordIsPendingClosesSSH() async throws {
        let scene = Scene(), lab = scene.lab
        lab.transport.script.loopback = { $0.send(greeting) }
        await scene.requestSwitch()
        try await withinVisit { await scene.events == [.passwordRequired] }
        let first = lab.transport.connections[0]
        lab.transport.script.trusted = { _ in
            #expect(first.closeCalls == 1 && first.channels[0].closeCalls == 1)
        }
        // The switch arrives while next() has no more events to deliver.
        await scene.requestSwitch()
        try await withinVisit { lab.transport.connections.count == 2 }
        #expect(await scene.events == [.passwordRequired, .closed(.closedByOwner)])
        #expect(first.closeCalls == 1 && first.channels[0].closeCalls == 1)
        let second = lab.transport.connections[1]
        try await withinVisit { second.decisions == [true] }
        await scene.leave()
        try await withinVisit { await scene.idle }
        #expect(await scene.ends == [.access(.cancelled)])
        #expect(second.closeCalls == 1 && second.channels.isEmpty)
    }

    @Test func switchingFromFinishedVisitStartsLive() async throws {
        let scene = Scene(), lab = scene.lab
        lab.transport.script.loopback = { $0.send(greeting) }
        await scene.requestSwitch()
        try await withinVisit { await scene.events == [.passwordRequired] }
        await scene.leave()
        try await withinVisit { await scene.idle }
        await scene.requestSwitch()
        try await withinVisit { await scene.events.count >= 3 }
        #expect(await scene.events == [.passwordRequired, .closed(.closedByOwner), .passwordRequired])
        #expect(lab.transport.connections[1].closeCalls == 0)
        #expect(await !scene.switchPending)
        await scene.leave()
        try await withinVisit { await scene.idle }
        #expect(lab.transport.connections[1].closeCalls == 1)
    }

    private func displayedEnd(_ cause: ScreenEnd, action: ScreenEnd?) -> ScreenEnd {
        cause == .cancelled ? action ?? cause : cause
    }

    private func background(_ attempt: RouteAttempt, login: Task<VerifiedLink, Error>) -> ScreenEnd? {
        guard attempt.approval != .pending else { return nil }
        let action = ScreenEnd.background
        login.cancel()
        return action
    }

    private func awaitingApproval(_ lab: ScreenLab, _ attempt: RouteAttempt) async throws
        -> (Task<VerifiedLink, Error>, FakeConnection) {
        lab.transport.script.trusted = { _ in }
        let login = Task { try await PrivateRoute(access: lab.access).connect(attempt, ui: lab.ui) }
        do {
            try await withinVisit { lab.transport.connections.first?.decisions == [true] }
            let ssh = lab.transport.connections[0]
            ssh.banner(approvalBanner)
            try await withinVisit { !lab.ui.approvals.isEmpty }
            return (login, ssh)
        } catch {
            login.cancel()
            throw error
        }
    }

    @Test func backgroundKeepsPendingApproval() async throws {
        let clock = TestNetworkClock()
        let lab = ScreenLab(clock: clock.access)
        let attempt = RouteAttempt(lab.machine)
        let (login, ssh) = try await awaitingApproval(lab, attempt)
        defer { login.cancel() }
        #expect(background(attempt, login: login) == nil)
        clock.advance(.seconds(300))
        #expect(attempt.approval == .pending)
        #expect(background(attempt, login: login) == nil)
        ssh.emit(.loggedIn)
        let link = try await login.value
        #expect(link.attempt === attempt)
        #expect(attempt.approval == .inactive)
        #expect(lab.ui.approvals.count == 1 && lab.transport.connections.count == 1)
        #expect(ssh.closeCalls == 0 && ssh.channels.count == 1)
        await link.close()
    }

    @Test func backgroundAfterApprovalCancelsConnect() async throws {
        let lab = ScreenLab()
        let attempt = RouteAttempt(lab.machine)
        // Only the transport's external blocking queue waits here.
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        lab.transport.script.opening = { _ in gate.wait() }
        let (login, ssh) = try await awaitingApproval(lab, attempt)
        defer { login.cancel() }
        #expect(attempt.approval == .pending)
        #expect(background(attempt, login: login) == nil)
        ssh.emit(.loggedIn)
        try await withinVisit { ssh.openCalls == 1 }
        #expect(attempt.approval == .inactive)
        let action = background(attempt, login: login)
        try await withinVisit { ssh.closeCalls == 1 }
        await #expect(throws: RouteError.access(.cancelled)) { _ = try await login.value }
        let end = displayedEnd(.cancelled, action: action)
        #expect(end == .background && end.canRetry)
        #expect(ssh.channels.isEmpty)
    }

    @Test func dropOutsideApprovalIsInactive() async throws {
        let lab = ScreenLab(), route = PrivateRoute(access: lab.access)
        lab.transport.script.trusted = { $0.end(.dropped) }
        let before = RouteAttempt(lab.machine)
        await #expect(throws: RouteError.access(.dropped)) { _ = try await route.connect(before, ui: lab.ui) }
        #expect(before.approval == .inactive)

        let approved = ScreenLab(), after = RouteAttempt(approved.machine)
        approved.transport.script.opening = { ssh throws(SSHCode) in
            ssh.end(.dropped)
            throw .dropped
        }
        let (login, ssh) = try await awaitingApproval(approved, after)
        #expect(background(after, login: login) == nil)
        ssh.emit(.loggedIn)
        await #expect(throws: RouteError.access(.dropped)) { _ = try await login.value }
        #expect(ssh.openCalls == 1 && ssh.closeCalls == 1)
        #expect(after.approval == .inactive)
    }

    @Test func approvedInBackgroundWaitsForPassword() async throws {
        for end in [ScreenEnd.background, .routeLost, .timeout, .hostKeyMismatch] {
            let clock = TestNetworkClock(), lab = ScreenLab(clock: clock.access)
            let attempt = RouteAttempt(lab.machine)
            if end != .timeout { lab.transport.script.loopback = { $0.send(greeting) } }
            let (login, ssh) = try await awaitingApproval(lab, attempt)
            #expect(background(attempt, login: login) == nil)
            ssh.emit(.loggedIn)
            let link = try await login.value
            let screen = try #require(await RemoteScreen.open(link))
            #expect(attempt.approval == .inactive)
            if end == .timeout {
                clock.advance(.seconds(31))
            } else {
                try #require(await screen.next() == .passwordRequired)
                clock.advance(.seconds(7200))
                #expect(ssh.closeCalls == 0 && ssh.channels[0].written == choice)
                #expect(lab.ui.approvals.count == 1 && lab.transport.connections.count == 1)
                switch end {
                case .background: await screen.background() // A second trip after returning.
                case .routeLost: ssh.end(.dropped)
                default: ssh.present(FakeKey.b, rekey: true)
                }
            }
            #expect(await screen.next() == .closed(end))
            #expect(await screen.next() == nil)
            await screen.close()
            await link.close()
            #expect(ssh.closeCalls == 1)
        }
    }

    @Test func openingFailureAfterBackgroundApprovalKeepsCause() async throws {
        for (code, cause) in [(SSHCode.unreachable, RouteError.access(.unreachable)),
                              (.portRefused, .portRefused), (.forwardingDenied, .forwardingDenied)] {
            let lab = ScreenLab(), attempt = RouteAttempt(lab.machine)
            lab.transport.script.opening = { ssh throws(SSHCode) in
                if code == .unreachable { ssh.end(code) }
                throw code
            }
            let (login, ssh) = try await awaitingApproval(lab, attempt)
            #expect(background(attempt, login: login) == nil)
            ssh.emit(.loggedIn)
            await #expect(throws: cause) { _ = try await login.value }
            #expect(attempt.approval == .inactive)
        }
    }

    @Test func dropDuringApprovalSurvivesBackground() async throws {
        let lab = ScreenLab()
        let attempt = RouteAttempt(lab.machine)
        let (login, ssh) = try await awaitingApproval(lab, attempt)
        defer { login.cancel() }
        #expect(background(attempt, login: login) == nil)
        ssh.end(.dropped)
        await #expect(throws: RouteError.access(.dropped)) { _ = try await login.value }
        #expect(attempt.approval == .interrupted)
        #expect(RouteError.access(.dropped).canRetry)
        #expect(ssh.closeCalls == 1 && ssh.channels.isEmpty)
    }

    @TaskLocal private static var opening = false

    @Test func cancelDuringOpenKeepsOwnerAction() async throws {
        let action = Mutex<ScreenEnd?>(nil)
        // The opening task reads the deadline during the handoff, before open returns.
        let clock = AccessClock(now: {
            if Self.opening {
                action.withLock { $0 = .closedByOwner }
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return .zero
        }, sleep: AccessClock.system.sleep)
        let lab = ScreenLab(clock: clock)
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui)
        let opening = Task {
            await Self.$opening.withValue(true) { await RemoteScreen.open(link) }
        }
        let screen = try #require(await opening.value)
        try #require(opening.isCancelled)
        try #require(await link.loss == .access(.cancelled))
        // The event consumer belongs to the scene and was not cancelled with open.
        let event = await screen.next()
        try #require(event == .closed(.cancelled))
        guard case .closed(let cause) = event else { return }
        let recorded = action.withLock { $0 }
        let end = displayedEnd(cause, action: recorded)
        #expect(displayedEnd(.hostKeyMismatch, action: recorded) == .hostKeyMismatch)
        #expect(displayedEnd(.authenticationFailed, action: recorded) == .authenticationFailed)
        #expect(displayedEnd(cause, action: nil) == .cancelled)
        #expect(end == .closedByOwner && end.canRetry)
        #expect(!ScreenEnd.cancelled.canRetry)
        await screen.close()
        #expect(lab.transport.connections[0].closeCalls == 1)
    }
}
