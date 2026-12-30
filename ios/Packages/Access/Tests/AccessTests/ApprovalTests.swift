@testable import Access
import AccessTesting
import Foundation
import Machines
import Synchronization
import Testing

private let page = "https://login.tailscale.com/a/1234abcd"

@Suite(.timeLimit(.minutes(1))) struct ApprovalTests {
    /// A login held after its key was accepted.
    private func held(_ ui: TestUI = TestUI(), _ purpose: LoginPurpose = .session) async -> (World, Task<AccessError?, Never>) {
        let world = World()
        world.transport.script.trusted = { _ in }
        let login = world.start(World.desk, purpose, ui)
        await until { world.transport.connections.first?.decisions == [true] }
        return (world, login)
    }

    @Test func theSameLoginContinuesOnceApproved() async {
        let ui = TestUI(), (world, login) = await held(ui)
        world.last.banner("# Tailscale SSH requires an additional check.\n# To authenticate, visit: \(page)\n")
        await until { ui.approvals.map(\.text) == [page] }
        world.last.emit(.loggedIn)
        #expect(await login.value == nil)
        #expect(world.transport.connections.count == 1 && world.last.loginUsers == ["demo"])
    }

    @Test func otherTextNeverHoldsOrFailsALogin() async {
        let ui = TestUI(), (world, login) = await held(ui)
        world.last.banner("Welcome\n")
        world.last.banner("tailscale: something new\n")
        world.last.banner("# Authentication checked with Tailscale SSH.\n")
        world.last.emit(.loggedIn)
        #expect(await login.value == nil)
        #expect(ui.approvals == [])
    }

    @Test func aWindowThatNeverReturnsHoldsNothing() async throws {
        final class Stuck: AccessUI {
            let scene = TestUI().scene
            let release = DispatchSemaphore(value: 0), reached = Mutex(false), onATask = Mutex(false)
            func confirm(_ key: HostKey, for machine: MachineID, attempt: AttemptID) async -> Bool { true }
            func confirmSeed(_ prompt: SeedPrompt, attempt: AttemptID) async -> Bool { true }
            func approval(_ url: ApprovalURL, attempt: AttemptID) {
                note()
                reached.withLock { $0 = true }
                release.wait()
            }
            func progress(_ stage: AccessStage, attempt: AttemptID) { note() }
            private func note() {
                let shared = withUnsafeCurrentTask { $0 != nil } || Thread.isMainThread
                if shared { onATask.withLock { $0 = true } }
            }
        }
        let world = World(), ui = Stuck()
        world.transport.script.trusted = { $0.banner(page) }
        let login = Task { try await world.access.connect(world.row(), purpose: .session, ui: ui) }
        await until { ui.reached.withLock { $0 } }
        world.last.emit(.loggedIn)
        await (try login.value).close()
        ui.release.signal()
        // There, one such window per core would stop every login of the app.
        #expect(!ui.onATask.withLock { $0 })
    }

    enum End: CaseIterable { case none, loggedIn, dropped }

    /// The page already waited for its turn when the login ended.
    @Test(arguments: End.allCases) func aWaitingPageNeverComesAfterTheEnd(_ end: End) async throws {
        let world = World(), ui = SlowUI(accepts: true)
        world.transport.script.trusted = { _ in }
        let login = Task { () -> Result<AuthenticatedLink, AccessError> in
            do throws(AccessError) {
                let target = world.row()
                return .success(try await world.access.connect(target, purpose: .session, ui: ui))
            } catch { return .failure(error) }
        }
        await until { world.transport.connections.first?.decisions == [true] }
        #expect(ui.isHeld)
        world.last.banner(page)
        world.last.banner(page + "2")
        // The second page waits its second, so the first one is in the queue.
        defer { login.cancel(); ui.release() }
        try await waitForSecondPageTimer(world.clock)
        switch end {
        case .none:
            // It is there: without an end it comes.
            ui.release()
            await until { ui.approvals == 1 }
            login.cancel()
            _ = await login.value
        case .loggedIn, .dropped:
            if end == .loggedIn { world.last.emit(.loggedIn) } else { world.last.end(.dropped) }
            let result = await login.value
            ui.release()
            await world.checks.delivered()
            #expect(ui.approvals == 0)
            if case .success(let link) = result { await link.close() }
        }
    }

    private func waitForSecondPageTimer(_ clock: TestNetworkClock) async throws {
        // The dial or login may still be removing its cancelled timer. The deadline only
        // ends a failed wait and never advances the test clock.
        let deadline = ContinuousClock.now + .seconds(2)
        while clock.waits != [.seconds(1)], ContinuousClock.now < deadline {
            await Task.yield()
        }
        try #require(clock.waits == [.seconds(1)])
    }

    @Test func aSecondPageWaitsOneSecond() async throws {
        let ui = TestUI(), (world, login) = await held(ui)
        defer { login.cancel() }
        world.last.banner(page)
        world.last.banner(page)
        world.last.banner(page + "2")
        try await waitForSecondPageTimer(world.clock)
        await until { ui.approvals.map(\.text) == [page] }
        world.clock.advance(.milliseconds(999))
        #expect(world.clock.waits == [.milliseconds(1)])
        #expect(ui.approvals.map(\.text).contains(page + "2") == false)
        world.clock.advance(.milliseconds(1))
        await until { ui.approvals.map(\.text) == [page, page + "2"] }
        world.last.emit(.loggedIn)
        #expect(await login.value == nil)

        // Tailscale names a page and closes: that is an end, not another Approval.
        let other = TestUI(), (closing, ended) = await held(other)
        closing.last.banner(page)
        closing.last.banner(page + "2")
        defer { ended.cancel() }
        try await waitForSecondPageTimer(closing.clock)
        await until { other.approvals.map(\.text) == [page] }
        closing.last.end(.dropped)
        #expect(await ended.value == .dropped)
        closing.clock.advance(.seconds(2))
        await closing.checks.delivered()
        #expect(other.approvals.map(\.text) == [page])
    }

    @Test func everyRefusalHasItsCause() async {
        let node = "tailscale: tailnet policy does not permit you to SSH to this node\n"
        let user = "tailscale: tailnet policy does not permit you to SSH as user \"alex\"\n"
        let missing = "tailscale: failed to look up local user \"alex\" \n"
        let denied = "tailscale: access denied"
        let fetch = "tailscale: failed to fetch next SSH action\n"
        let cases: [([String], SSHCode, AccessError)] = [
            ([node], .dropped, .policyDenied), ([user], .dropped, .policyDenied), ([missing], .dropped, .unknownLoginUser),
            ([denied], .dropped, .policyDenied), ([page, denied], .dropped, .approvalDenied),
            ([page, fetch], .dropped, .approvalExpired), ([fetch], .dropped, .dropped),
            // Text of an unknown policy, or around a known one, is never a denial of ours.
            (["Ask the admin"], .dropped, .dropped), ([page, "Ask the admin"], .dropped, .dropped),
            (["Note: " + denied], .dropped, .dropped), ([node + "Ask the admin"], .dropped, .dropped),
            ([], .dropped, .dropped), ([page], .dropped, .dropped),
            ([], .loginRefused, .loginRefused), ([page], .loginRefused, .approvalDenied),
            ([page], .loginTimeout, .approvalExpired), ([], .loginTimeout, .unreachable),
        ]
        for (banners, end, expected) in cases {
            let (world, login) = await held()
            for banner in banners { world.last.banner(banner) }
            world.last.end(end)
            #expect(await login.value == expected, "\(banners) \(end)")
        }
        let ui = TestUI(), (world, login) = await held(ui)
        world.last.banner(page)
        await until { !ui.approvals.isEmpty }
        login.cancel()
        #expect(await login.value == .cancelled)
        #expect(world.last.released)
    }

    @Test func aBannerBeforeTheKeyIsNotRead() async {
        let world = World(), ui = TestUI()
        world.transport.script.login = { connection in
            connection.banner(page)
            connection.banner("tailscale: access denied")
            connection.present(FakeKey.a)
        }
        #expect(await world.cause(World.desk, .session, ui) == nil)
        #expect(ui.approvals == [])
    }

    @Test func onlyTheTailscalePageIsAccepted() {
        for text in [page, "Visit <\(page)>.", "x\n\(page)?a=1&b=%20#top\n", "\"\(page)\""] {
            #expect(ApprovalURL(banner: Array(text.utf8))?.text.hasPrefix(page) == true, "\(text)")
        }
        for text in [
            "http://login.tailscale.com/a/1", "https://login.tailscale.com", "https://login.tailscale.com/",
            "https://login.tailscale.com./a/1", "https://login.tailscale.com:443/a/1", "https://login.tailscale.com:8443/a/1",
            "https://user@login.tailscale.com/a/1", "https://login.tailscale.com@evil.example/a/1",
            "https://login.tailscale.com.evil.example/a/1", "https://evil.example/login.tailscale.com/a/1",
            "HTTPS://login.tailscale.com/a/1", "https://LOGIN.tailscale.com/a/1", "https://login.tailscale.com/a/%zz",
            "https://login.tailscale.com/a\\1", "https://login.tailscale.com/a/\u{202e}1", "https://login.tailscale.com/a/\u{0}1",
            "https://l\u{043e}gin.tailscale.com/a/1", "https://login.tailscale.com/?a=1",
        ] {
            #expect(ApprovalURL(banner: Array(text.utf8)) == nil, "\(text)")
        }
    }
}
