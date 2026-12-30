@testable import Access
import AccessTesting
import Foundation
import Machines
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1))) struct LifetimeTests {
    enum Phase: CaseIterable { case resolving, dialling, waitingForKey, asking, approving, querying }

    @Test(arguments: Phase.allCases) func aHundredCancellationsLeaveNothing(_ phase: Phase) async {
        let world = World()
        for _ in 0..<100 {
            let ui = phase == .asking ? Tap().ui : TestUI(), before = world.transport.connections.count
            switch phase {
            case .resolving: world.resolver.hangs = true
            case .dialling: world.transport.script.dial = { _ in .hangs }
            case .waitingForKey: world.transport.script.login = { _ in }
            case .asking: break
            case .approving: world.transport.script.trusted = { $0.banner("https://login.tailscale.com/a/1") }
            case .querying: world.transport.script.command = { _, _ in }
            }
            let login = phase == .querying ? Task {
                do throws(AccessError) { try await world.ask("seed", retry: true, ui) } catch { return error }
                return AccessError?.none
            } : world.start(World.desk, .session, ui)
            let calls = world.resolver.calls.count
            await until {
                guard phase != .resolving else { return world.resolver.calls.count > 0 && calls >= 0 }
                guard world.transport.connections.count > before else { return false }
                return switch phase {
                case .resolving, .dialling: world.last.blockedCalls > 0
                case .waitingForKey: world.last.loginUsers.count == 1
                case .asking: !ui.asked.isEmpty
                case .approving: !ui.approvals.isEmpty
                case .querying: world.last.channels.count == 1
                }
            }
            login.cancel()
            login.cancel()
            #expect(await login.value == .cancelled)
        }
        await until { world.transport.connections.allSatisfy(\.released) }
        await until { world.clock.waits.isEmpty }
        #expect(phase == .resolving || world.transport.connections.count == 100)
    }

    @Test func aHundredOpenLinksCloseWithEverythingInThem() async throws {
        let world = World()
        for _ in 0..<100 {
            let link = try await world.connect()
            let pty = try await link.openPTY()
            let reading = Task { await pty.read() }
            world.last.channels[0].holdsWrites = true
            let writing = Task { () -> AccessError? in
                do throws(AccessError) { try await pty.write([1]) } catch { return error }
                return nil
            }
            await until { world.last.blockedCalls == 3 }
            async let first: Void = link.close()
            async let second: Void = link.close()
            _ = await (first, second)
            #expect(await link.end() == .closed)
            #expect(await reading.value == .ended(.closed))
            #expect(await writing.value == .cancelled)
            #expect(world.last.released)
            await link.close()
            await #expect(throws: AccessError.cancelled) { _ = try await link.openPTY() }
        }
    }

    @Test func aHundredForgottenLinksClose() async throws {
        let world = World()
        for _ in 0..<100 { _ = try await world.connect() }
        await until { world.transport.connections.allSatisfy(\.released) }
    }

    @Test func blockedCallsHoldNeitherThePoolNorTheMainThread() async {
        let world = World(), main = Mutex(false)
        world.transport.script.dial = { _ in
            if Thread.isMainThread { main.withLock { $0 = true } }
            return .hangs
        }
        // Many more than the cooperative pool has threads.
        let logins = (0..<64).map { _ in world.start() }
        await until { world.transport.connections.count == 64 && world.transport.connections.allSatisfy { $0.blockedCalls == 1 } }
        // The pool still runs this test, and the main thread its actor.
        #expect(await MainActor.run { true })
        #expect(!main.withLock { $0 })
        for login in logins { login.cancel() }
        for login in logins { #expect(await login.value == .cancelled) }
    }

    @Test func nothingPrivateReachesADescription() async throws {
        let world = World(), secret = "s3cret"
        let target = Target(machine: MachineID(secret)!, loginUser: secret, reportedAddresses: ["100.64.0.97"], mark: nil)
        let link = try await world.connect()
        let page = ApprovalURL(banner: Array("https://login.tailscale.com/a/s3cret".utf8))!
        let values: [Any] = [
            target, link, page, IPAddress(literal: "100.64.0.97")!, TailnetPeer([IPAddress(literal: "100.64.0.97")!],
            machine: target.machine, epoch: link.epoch)!, HostAlgorithms(preferring: [FakeKey.a]),
            AccessError.hostKeyMismatch(FakeKey.a.display), AccessError.trust(.mismatch(FakeKey.a.display)),
            ForwardError.access(.hostKeyMismatch(FakeKey.a.display)), LinkEnd.failed(.hostKeyMismatch(FakeKey.a.display)),
            ChannelEnd.lost(.hostKeyMismatch(FakeKey.a.display)), TrustEvent.removed(target.machine),
            TrustEvent.replaced(target.machine, confirmed: [FakeKey.a]),
        ]
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            for text in ["\(value)", String(reflecting: value), dumped] {
                for leak in [secret, "100.64", "SHA256", "desk", "ed25519", FakeKey.a.display.fingerprint] {
                    #expect(!text.contains(leak), "\(type(of: value))")
                }
            }
        }
        await link.close()
    }
}
