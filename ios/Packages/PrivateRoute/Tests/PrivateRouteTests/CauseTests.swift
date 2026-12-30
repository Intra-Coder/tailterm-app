import Access
import AccessTesting
@_spi(RFB) import PrivateRoute
import Synchronization
import Testing

/// Every pair of causes, in both orders. Nothing here depends on how fast a task runs: a cause that
/// the transport reports is on record once the connection starts to close, and the others are on
/// record when the call that produces them returns.
@Suite(.timeLimit(.minutes(1))) struct CauseTests {
    enum Phase: CaseIterable { case beforeTheKey, authenticating, closing }

    enum Cause: CaseIterable {
        case mismatch, withdrawn, routeLost, deadline, cancelled, refused, dropped

        /// How the connection itself ends. The others come from outside it.
        var code: SSHCode? {
            switch self {
            case .mismatch: .hostKeyChanged
            case .routeLost: .unreachable
            case .refused: .loginRefused
            case .dropped: .dropped
            case .withdrawn, .deadline, .cancelled: nil
            }
        }

        func matches(_ error: RouteError?) -> Bool {
            switch self {
            case .mismatch: if case .access(.hostKeyMismatch) = error { true } else { false }
            case .withdrawn: error == .access(.trustWithdrawn)
            case .routeLost: error == .access(.unreachable)
            case .deadline: error == .timeout
            case .cancelled: error == .access(.cancelled)
            case .refused: error == .access(.loginRefused)
            case .dropped: error == .access(.dropped)
            }
        }
    }

    static let pairs = Cause.allCases.flatMap { first in
        Cause.allCases.filter { $0 != first }.map { (first, $0) }
    }

    @Test(arguments: Phase.allCases) func theFirstCauseStaysExceptForAnotherKey(_ phase: Phase) async throws {
        for (first, second) in Self.pairs {
            for lateAlarm in first == .deadline && phase != .closing ? [false, true] : [false] {
                try await check(first, second, phase, lateAlarm: lateAlarm)
            }
        }
    }

    private func check(_ first: Cause, _ second: Cause, _ phase: Phase, lateAlarm: Bool) async throws {
        let clock = TestNetworkClock()
        // Before a key was accepted, only the first one presented can be another.
        let changed = phase == .beforeTheKey && (first == .mismatch || lateAlarm && second == .mismatch)
        let lab = ScreenLab(changed ? .changed : .touched, clock: clock.access)
        if phase == .beforeTheKey { lab.transport.script.login = { _ in } }
        lab.transport.script.trusted = { _ in }
        // What the connection reports of itself while it is being closed.
        lab.transport.script.closeReason = second.code ?? .closed
        let losses = Mutex(0)
        let login = Task {
            try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui) { _, _ in
                losses.withLock { $0 += 1 }
            }
        }
        defer { login.cancel() }
        try await until {
            guard let ssh = lab.transport.connections.first, clock.waits.contains(.seconds(30)) else { return false }
            return phase == .beforeTheKey ? !ssh.loginUsers.isEmpty : ssh.decisions == [true]
        }
        let ssh = lab.transport.connections[0]
        ssh.holdsClosing = phase == .closing
        defer { ssh.holdsClosing = false }

        func apply(_ cause: Cause, wake: Bool = true) async throws {
            switch cause {
            case .mismatch: phase == .beforeTheKey ? ssh.present(FakeKey.a) : ssh.present(FakeKey.b, rekey: true)
            case .withdrawn: try await lab.withdrawTrust()
            case .deadline: clock.advance(.seconds(30), wakeSleepers: wake)
            case .cancelled: login.cancel()
            case .routeLost, .refused, .dropped: ssh.end(cause.code!)
            }
        }

        try await apply(first, wake: !lateAlarm)
        if first.code != nil || phase == .closing { try await until { ssh.closeCalls == 1 } }
        // The closing connection reports its own causes, unless the alarm has yet to close it.
        if second.code == nil || lateAlarm { try await apply(second) }
        if phase == .closing { ssh.holdsClosing = false }

        var error: RouteError?
        do { _ = try await login.value } catch let thrown as RouteError { error = thrown }
        // A connection that ended by itself has no key left to present.
        let ended = first != .mismatch && first.code != nil
        let expected = second == .mismatch && !ended ? second : first
        let name = Comment(rawValue: "\(phase): \(first) → \(second), late alarm \(lateAlarm), got \(error.map(String.init(describing:)) ?? "a link")")
        #expect(expected.matches(error), name)
        #expect(ssh.closeCalls == 1 && ssh.blockedCalls == 0, name)
        #expect(ssh.decisions == (phase == .beforeTheKey ? [] : [true]) && ssh.channels.isEmpty, name)
        #expect(lab.transport.connections.count == 1 && lab.listeners == 0 && losses.withLock { $0 } == 0, name)
    }

    /// The owner of the link decides nothing that was on record before.
    @Test func theLinkKeepsItsFirstCauseUntilTheHandoff() async throws {
        for (first, second) in [(Cause.dropped, Cause.cancelled), (.withdrawn, .cancelled), (.deadline, .cancelled),
                                (.cancelled, .withdrawn), (.cancelled, .deadline), (.cancelled, .mismatch),
                                (.mismatch, .cancelled)] {
            let clock = TestNetworkClock()
            let lab = ScreenLab(clock: clock.access)
            lab.transport.script.closeReason = second.code ?? .closed
            let losses = Mutex<[RouteError]>([])
            let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui) { _, cause in
                losses.withLock { $0.append(cause) }
            }
            let ssh = lab.transport.connections[0]
            ssh.holdsClosing = true
            defer { ssh.holdsClosing = false }
            var closing: Task<Void, Never>?
            for cause in [first, second] {
                switch cause {
                case .cancelled:
                    closing = Task { await link.close() }
                    try await until { await link.loss != nil }
                case .withdrawn: try await lab.withdrawTrust()
                case .deadline: clock.advance(.seconds(30), wakeSleepers: false)
                case .mismatch where cause == first:
                    ssh.present(FakeKey.b, rekey: true)
                    try await until { await link.loss != nil }
                case .mismatch: try await until { ssh.closeCalls == 1 }
                default:
                    ssh.end(cause.code!)
                    try await until { await link.loss != nil }
                }
            }
            ssh.holdsClosing = false
            await closing?.value
            let loss = await link.loss
            let name = Comment(rawValue: "\(first) → \(second), got \(loss.map(String.init(describing:)) ?? "nothing")")
            if first == .withdrawn { #expect(loss == .access(.machineRemoved), name) }
            else { #expect((second == .mismatch ? second : first).matches(loss), name) }
            // A key found after the first news is news again. Nothing else is.
            #expect(losses.withLock { $0.last } == loss && losses.withLock { $0.count } == (second == .mismatch ? 2 : 1), name)
            #expect(ssh.closeCalls == 1, name)
            try await until { lab.listeners == 0 }
        }
    }

    /// The store calls the attempt while the owner cancels it from another thread.
    @Test func cancellingAndWithdrawingAtOnceNeverBlocks() async throws {
        for _ in 0..<100 {
            let lab = ScreenLab()
            lab.transport.script.trusted = { _ in }
            let login = Task { try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui) }
            try await until { lab.transport.connections.first?.decisions == [true] }
            async let withdrawn: Void = lab.withdrawTrust()
            async let cancelled: Void = Task.detached { login.cancel() }.value
            _ = try await (withdrawn, cancelled)
            var error: RouteError?
            do { _ = try await login.value } catch let thrown as RouteError { error = thrown }
            #expect(error == .access(.trustWithdrawn) || error == .access(.cancelled))
            #expect(lab.transport.connections[0].closeCalls == 1 && lab.listeners == 0)
        }
    }
}

extension CauseTests {
    @Test func lastFailedDialIsVisibleWhileTrustIsWithdrawnAndSSHCloses() async throws {
        let lab = ScreenLab()
        lab.transport.script.dial = { _ in .fails }
        lab.transport.script.closing = { $0.holdsClosing = true }
        let attempt = RouteAttempt(lab.machine)
        let opening = Task { try await PrivateRoute(access: lab.access).connect(attempt, ui: lab.ui) }
        try await until { lab.transport.connections.first?.closeCalls == 1 }
        let ssh = try #require(lab.transport.connections.first)
        defer { ssh.holdsClosing = false }
        #expect(attempt.failure == .access(.unreachable))
        try await lab.withdrawTrust()
        #expect(attempt.failure == .access(.unreachable))
        ssh.holdsClosing = false
        let result = await opening.result
        guard case .failure(let error as RouteError) = result else { Issue.record("Expected a failed dial"); return }
        #expect(error == .access(.unreachable))
        #expect(ssh.closeCalls == 1 && lab.listeners == 0)
    }

    @Test func pendingApprovalIsLocalAndAcceptanceExposesASingleProbe() async throws {
        let lab = ScreenLab()
        lab.transport.script.trusted = { _ in }
        let attempt = RouteAttempt(lab.machine)
        let opening = Task { try await PrivateRoute(access: lab.access).connect(attempt, ui: lab.ui) }
        defer { opening.cancel() }
        try await until { lab.transport.connections.first?.decisions == [true] }
        let ssh = try #require(lab.transport.connections.first)
        ssh.banner("https://login.tailscale.com/a/test")
        try await until { !lab.ui.approvals.isEmpty }
        #expect(attempt.approval == .pending && !attempt.canProbe && attempt.failure == nil)
        ssh.emit(.loggedIn)
        let link = try await opening.value
        #expect(attempt.approval == .accepted && attempt.canProbe)
        try await attempt.probe()
        await link.close()
        #expect(ssh.closeCalls == 1)
    }
}

extension CauseTests {
    @Test func machineRemovalIsReportedBeforeSSHRelease() async throws {
        let lab = ScreenLab()
        let losses = Mutex<[RouteError]>([])
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui) { _, cause in
            losses.withLock { $0.append(cause) }
        }
        let ssh = try #require(lab.transport.connections.first)
        ssh.holdsClosing = true
        defer { ssh.holdsClosing = false }

        try await lab.withdrawTrust()
        try await until { ssh.closeCalls == 1 && losses.withLock { !$0.isEmpty } }
        #expect(losses.withLock { $0 } == [.access(.machineRemoved)])
        #expect(await link.loss == .access(.machineRemoved))
        #expect(ssh.holdsClosing)

        ssh.holdsClosing = false
        await link.waitForRelease()
    }

    @Test func mismatchReplacesTheAnnouncedCauseBeforeSSHRelease() async throws {
        let lab = ScreenLab()
        lab.transport.script.closeReason = .hostKeyChanged
        let losses = Mutex<[RouteError]>([])
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui) { _, cause in
            losses.withLock { $0.append(cause) }
        }
        let stream = try #require(link.consume())
        let motorLosses = Mutex<[RouteError]>([])
        let earlier = await stream.attach { cause in motorLosses.withLock { $0.append(cause) } }
        try #require(earlier == nil)
        let ssh = try #require(lab.transport.connections.first)
        ssh.holdsEnd = true
        ssh.holdsClosing = true
        defer {
            ssh.holdsEnd = false
            ssh.holdsClosing = false
        }
        let closing = Task { await link.close() }

        let first = RouteError.access(.cancelled)
        let mismatch = RouteError.access(.hostKeyMismatch(nil))
        try await until { ssh.closeCalls == 1 && losses.withLock { $0 == [first] } }
        #expect(motorLosses.withLock { $0 } == [first])

        // Give the transport's final verdict to Access while close still cannot return.
        ssh.holdsEnd = false
        try await until { losses.withLock { $0 == [first, mismatch] } }
        #expect(motorLosses.withLock { $0 } == [first, mismatch])
        #expect(await link.loss == mismatch)
        #expect(ssh.holdsClosing)

        ssh.holdsClosing = false
        await closing.value
        #expect(losses.withLock { $0 } == [first, mismatch])
    }
}
