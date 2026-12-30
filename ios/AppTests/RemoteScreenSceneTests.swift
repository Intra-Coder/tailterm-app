import Access
import PrivateRoute
import RemoteControl
import RemoteScreen
import XCTest
@testable import Tailterm

@MainActor
final class RemoteScreenSceneTests: XCTestCase {
    func testBackAndWindowCloseClearPasswordWhileSceneIsRetained() async throws {
        for useBack in [true, false] {
            for holdClose in [true, false] {
                let lab = ScreenLab()
                let (scene, ssh) = try await opening(lab)
                ssh.holdsClosing = holdClose
                defer { ssh.holdsClosing = false }
                scene.password = String(repeating: "x", count: 3)
                if useBack { scene.leave() } else { scene.closeWindow() }

                XCTAssertEqual(scene.stage, .leaving)
                XCTAssertTrue(scene.password.isEmpty)
                XCTAssertNil(scene.frame)
                XCTAssertNil(scene.control)
                try await reaches { ssh.closeCalls == 1 }
                XCTAssertTrue(scene.password.isEmpty)
                ssh.holdsClosing = false
                try await reaches { lab.listeners == 0 }
                XCTAssertTrue(scene.password.isEmpty)
                XCTAssertEqual(scene.stage, .leaving)
            }
        }
    }

    func testBackAndWindowCloseClearLiveSurfaceWhileSSHCloses() async throws {
        for useBack in [true, false] {
            let lab = ScreenLab()
            let (scene, ssh) = try await opening(lab)
            try await showFrame(scene, ssh: ssh)
            ssh.holdsClosing = true
            defer { ssh.holdsClosing = false }
            if useBack { scene.leave() } else { scene.closeWindow() }

            XCTAssertEqual(scene.stage, .leaving)
            XCTAssertNil(scene.frame)
            XCTAssertNil(scene.control)
            try await reaches { ssh.closeCalls == 1 }
            XCTAssertNil(scene.frame)
            XCTAssertNil(scene.control)
        }
    }

    func testRouteDropOffersTailscaleOnlyWhenVPNIsOff() async throws {
        for vpn in [VPNRoute.absent, .present, .unknown] {
            let lab = ScreenLab()
            let (scene, ssh) = try await opening(lab, vpn: vpn)
            try await showFrame(scene, ssh: ssh)
            // After a key has been accepted, the transport reports a drop.
            ssh.end(.dropped)
            try await reaches { scene.stage == .ended }
            let ending = try XCTUnwrap(scene.ending)
            if case .absent = vpn {
                XCTAssertEqual(ending.title, "Tailscale indisponível")
                XCTAssertTrue(ending.tailscale)
            } else {
                XCTAssertEqual(ending.title, "Conexão caiu")
                XCTAssertFalse(ending.tailscale)
            }
        }
    }

    func testDropAndIdentityChangeClearLiveSurfaceBeforeSSHRelease() async throws {
        for rekey in [false, true] {
            let lab = ScreenLab()
            let (scene, ssh) = try await opening(lab)
            try await showFrame(scene, ssh: ssh)
            ssh.holdsClosing = true
            defer { ssh.holdsClosing = false }
            if rekey { ssh.present(FakeKey.b, rekey: true) } else { ssh.end(.dropped) }

            try await reaches { ssh.closeCalls == 1 && scene.stage == .ended }
            XCTAssertTrue(ssh.holdsClosing)
            XCTAssertNil(scene.frame)
            XCTAssertNil(scene.control)
            XCTAssertEqual(scene.ending?.title, rekey ? "A identidade de desk mudou" : "Conexão caiu")
            XCTAssertEqual(scene.ending?.retry, !rekey)
            XCTAssertEqual(scene.ending?.closeOnly, rekey)
        }
    }

    func testMachineRemovalClearsPasswordAndImageBeforeSSHRelease() async throws {
        for hasFrame in [false, true] {
            let lab = ScreenLab()
            let (scene, ssh) = try await opening(lab)
            if hasFrame {
                try await showFrame(scene, ssh: ssh)
            } else {
                scene.password = String(repeating: "x", count: 3)
            }
            ssh.holdsClosing = true
            defer { ssh.holdsClosing = false }

            try await lab.withdrawTrust()

            try await reaches { ssh.closeCalls == 1 && scene.stage == .ended }
            XCTAssertTrue(ssh.holdsClosing)
            XCTAssertTrue(scene.password.isEmpty)
            XCTAssertNil(scene.frame)
            XCTAssertNil(scene.control)
            XCTAssertEqual(scene.ending?.title, "desk foi removida")
            XCTAssertEqual(scene.ending?.retry, false)
        }
    }

    func testRekeyClearsImageWithInputAndSSHReleaseBlocked() async throws {
        let lab = ScreenLab()
        let (scene, ssh) = try await opening(lab)
        try await showFrame(scene, ssh: ssh)
        let displayed = try XCTUnwrap(scene.frame)
        let input = try XCTUnwrap(scene.control)
        let channel = try XCTUnwrap(ssh.channels.first)
        channel.holdsWrites = true
        ssh.holdsClosing = true
        defer {
            channel.holdsWrites = false
            ssh.holdsClosing = false
        }
        input.handle(.edit(.commit("abc")))
        try await reaches { ssh.blockedCalls == 3 }
        XCTAssertTrue(input.hasPendingText)

        ssh.present(FakeKey.b, rekey: true)

        try await reaches { ssh.closeCalls == 1 && scene.stage == .ended }
        XCTAssertTrue(ssh.holdsClosing)
        XCTAssertNil(displayed.pixels)
        XCTAssertNil(scene.frame)
        XCTAssertNil(scene.control)
        XCTAssertTrue(scene.unsentText.isEmpty)
        XCTAssertEqual(scene.ending?.title, "A identidade de desk mudou")
        XCTAssertEqual(scene.ending?.closeOnly, true)
    }

    private func opening(_ lab: ScreenLab, vpn: VPNRoute = .present) async throws -> (RemoteScreenScene, FakeConnection) {
        lab.transport.script.loopback = {
            $0.send(Array("RFB 003.008\n".utf8) + [1, 2] + Array(repeating: 0, count: 16))
        }
        let scene = RemoteScreenScene(machine: lab.machine, source: .init(route: PrivateRoute(access: lab.access)),
                                      actions: .init(back: {}, openSession: {}, openTailscale: {}, vpn: { vpn }, identity: { nil }))
        XCTAssertTrue(scene.applyPort("5900"))
        try await reaches { scene.stage == .password }
        return try (scene, XCTUnwrap(lab.transport.connections.first))
    }

    private func showFrame(_ scene: RemoteScreenScene, ssh: FakeConnection) async throws {
        let channel = try XCTUnwrap(ssh.channels.first)
        scene.password = String(repeating: "x", count: 3)
        scene.submit()
        try await reaches { channel.written.count == 29 }

        let accepted: [UInt8] = [0, 0, 0, 0]
        let serverInit: [UInt8] = [0, 1, 0, 1, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0, 0, 0, 0, 0]
        let frame: [UInt8] = [0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 1, 2, 3, 0]
        channel.send(accepted + serverInit + frame)
        try await reaches { scene.stage == .live && scene.frame != nil && scene.control != nil }
    }

    private func reaches(_ predicate: () -> Bool, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() && ContinuousClock.now < deadline { await Task.yield() }
        _ = try XCTUnwrap(predicate() ? true : nil, "A cena não chegou ao estado esperado", line: line)
    }
}
