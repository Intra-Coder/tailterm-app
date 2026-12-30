import Access
import AccessTesting
@_spi(RFB) import PrivateRoute
import Synchronization
import Testing

extension ScreenLab {
    func open(_ port: RemotePort = .standard) async throws(RouteError) -> VerifiedLink {
        try await PrivateRoute(access: access).connect(RouteAttempt(machine, port: port), ui: ui)
    }

    func failure() async -> RouteError? {
        do throws(RouteError) { await (try open()).close() } catch { return error }
        return nil
    }
}

@Suite(.timeLimit(.minutes(1))) struct RouteTests {
    @Test func decimalPortBeforeDNS() async throws {
        let lab = ScreenLab()
        for text in ["", " ", "0", "65536", "-1", "+1", "٥", "５", "5 900", "1.0", "5900x"] {
            if let port = RemotePort(text) {
                await (try lab.open(port)).close()
                Issue.record("Invalid port accepted")
            }
        }
        #expect(lab.resolver.calls.isEmpty)
        #expect(RemotePort.standard.number == 5900)
        #expect(RemotePort("  00001\n")?.number == 1)
        #expect(RemotePort("\t65535 ")?.number == 65535)
    }

    @Test func confirmedBlobBeforeAuthentication() async throws {
        let refusals: [(ScreenLab.Identity, AccessError)] = [
            (.missing, .identityRequired(.missing)), (.automatic, .identityRequired(.automaticOnly)),
            (.changed, .hostKeyMismatch(FakeKey.a.display)),
        ]
        for (identity, expected) in refusals {
            let lab = ScreenLab(identity)
            #expect(await lab.failure() == .access(expected))
            let ssh = try #require(lab.transport.connections.first)
            #expect(ssh.decisions.isEmpty && lab.ui.asked.isEmpty)
            #expect(ssh.openCalls == 0 && ssh.channels.isEmpty)
        }
        for identity in [ScreenLab.Identity.touched, .published] {
            let lab = ScreenLab(identity)
            let link = try await lab.open()
            let ssh = try #require(lab.transport.connections.first)
            #expect(ssh.decisions == [true] && lab.ui.asked.isEmpty)
            #expect(ssh.channels.map(\.kind) == [.loopback])
            await link.close()
        }
    }

    @Test func visitBindsPortMachineAndAttemptOnce() async throws {
        let lab = ScreenLab(name: "100.64.0.8")
        let route = PrivateRoute(access: lab.access)
        let attempt = RouteAttempt(lab.machine, port: RemotePort(" 5991 ")!)
        let link = try await route.connect(attempt, ui: lab.ui)
        #expect(link.attempt === attempt)
        #expect(lab.resolver.calls.isEmpty)
        let ssh = try #require(lab.transport.connections.first)
        #expect(ssh.address == "100.64.0.8" && ssh.forwardPort == 5991)
        #expect(ssh.loginUsers == ["visitor"] && ssh.openCalls == 1)
        await #expect(throws: RouteError.alreadyUsed) { _ = try await route.connect(attempt, ui: lab.ui) }
        #expect(lab.transport.connections.count == 1)
        await link.close()
        #expect(ssh.closeCalls == 1 && ssh.channels.first?.closeCalls == 1)
    }

    @Test func causesRemainDistinct() async {
        let codes: [(SSHCode, RouteError)] = [
            (.forwardingDenied, .forwardingDenied), (.portRefused, .portRefused),
            (.targetConnectFailed, .targetConnectFailed), (.forwardingUnsupported, .unsupported),
        ]
        for (code, expected) in codes {
            let lab = ScreenLab()
            lab.transport.script.opening = { _ throws(SSHCode) in throw code }
            #expect(await lab.failure() == expected)
            #expect(lab.transport.connections.count == 1 && lab.transport.connections.first?.channels.isEmpty == true)
        }
        let addresses: [([String], [ObservedNetwork]?, AccessError)] = [
            (["192.0.2.8"], nil, .outsideTailnet), ([], nil, .unreachable), ([], [], .vpnOff),
        ]
        for (answers, networks, cause) in addresses {
            let lab = ScreenLab(networks: networks)
            lab.resolver.set(answers)
            #expect(await lab.failure() == .access(cause))
            #expect(lab.transport.connections.isEmpty)
        }
        let refusals: [(Bool, SSHCode, AccessError)] = [
            (true, .loginRefused, .approvalDenied), (true, .loginTimeout, .approvalExpired),
            (false, .dropped, .policyDenied),
        ]
        for (approval, code, cause) in refusals {
            let lab = ScreenLab()
            lab.transport.script.trusted = {
                $0.banner(approval ? "https://login.tailscale.com/a/test" : "tailscale: access denied")
                $0.end(code)
            }
            #expect(await lab.failure() == .access(cause))
        }
    }
}

extension RouteTests {
    @Test func revokingTheResponseDoesNotRecordLostCancellation() async throws {
        let lab = ScreenLab()
        let losses = Mutex<[RouteError]>([])
        let link = try await PrivateRoute(access: lab.access).connect(RouteAttempt(lab.machine), ui: lab.ui) { _, error in
            losses.withLock { $0.append(error) }
        }
        let stream = try #require(link.consume())
        _ = await stream.attach { _ in }
        await stream.passwordSupplied()

        // Access represents a revoked response as a local cancellation. There is no SSH loss.
        await #expect(throws: RouteError.access(.cancelled)) {
            try await stream.writeResponse { _ in throw CancellationError() }
        }
        #expect(await link.loss == nil)
        #expect(losses.withLock { $0.isEmpty })
        #expect(lab.transport.connections.first?.closeCalls == 0)
        await stream.close()
        #expect(losses.withLock { $0.isEmpty })
    }
}
