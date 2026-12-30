@_spi(PrivateRoute) @testable import Access
import AccessTesting
import Dispatch
import Foundation
@testable import Machines
import Testing

// A marker on this queue runs after the current login job has returned or suspended.
// Only Swift jobs run here. The fake TCP and close calls use their own blocking queues.
private final class LoginExecutor: TaskExecutor {
    let queue = DispatchQueue(label: "test.login")

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }

    func checkpoint() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }
}

private struct NoKey: LoginChecks {
    func verify(_ presented: HostKeyBlob, over: @escaping @Sendable () -> AccessError?) async throws(AccessError) {
        throw .declined
    }
    func banner(_ raw: [UInt8]) {}
}

@Suite(.timeLimit(.minutes(1))) struct RemoteDialTests {
    private let world = World()
    private let executor = LoginExecutor()
    private let returned = Promise<AccessError>()
    private let submissions = Shared(0)

    private func start(_ addresses: [String]) -> Task<Void, Never> {
        let tcp = DispatchQueue(label: "test.tcp", attributes: .concurrent)
        let adapter = TransportLogin(dialer: world.transport, clock: world.clock.access, dialQueue: { tcp })
        let peer = TailnetPeer(addresses.map { IPAddress(literal: $0)! }, machine: World.desk,
                               epoch: MachineEpoch(persistentID: UUID()))!
        return Submission.$queued.withValue({ queue in
            if queue !== tcp { submissions.withLock { $0 += 1 } }
        }) {
            Task(executorPreference: executor) {
                do throws(AccessError) {
                    let purpose = LoginPurpose.remoteScreen(port: LoopbackPort(5900)!)
                    let link = try await adapter.login(peer, user: "visitor", purpose: purpose,
                                                       algorithms: HostAlgorithms(preferring: []), checks: NoKey())
                    Issue.record("Unexpected SSH login")
                    await link.close()
                } catch { returned.resolve(error) }
            }
        }
    }

    @Test func remoteLosersAreClosedBeforeSSHAndTheAddressStays() async {
        let transport = world.transport, closedAtLogin = Promise<Bool>()
        transport.script.dial = { $0 == World.deskAddress ? .hangs : .connects }
        transport.script.login = { [weak transport] connection in
            closedAtLogin.resolve(transport?.connections[0].closeCalls == 1)
            connection.end(.dropped)
        }
        let login = start([World.deskAddress, World.otherAddress])
        await until { world.clock.waits.contains(.milliseconds(250)) }
        let loser = world.last
        loser.holdsClosing = true
        world.clock.advance(.milliseconds(250))
        await until { loser.closeCalls == 1 && submissions.withLock { $0 > 0 } || closedAtLogin.current != nil }
        await executor.checkpoint()
        // Only close may have been submitted outside TCP, even if the SSH queue has not run yet.
        #expect(submissions.withLock { $0 } == 1)
        #expect(closedAtLogin.current == nil)
        loser.holdsClosing = false
        await login.value
        #expect(returned.current == .dropped)
        #expect(closedAtLogin.current == true)
        #expect(transport.connections.map(\.address) == [World.deskAddress, World.otherAddress])
        #expect(loser.loginUsers.isEmpty)
    }

    @Test func failedLoginWaitsForExpiredClose() async {
        world.transport.script.dial = { _ in .hangs }
        let login = start([World.deskAddress])
        await until { world.transport.connections.first?.blockedCalls == 1 && world.clock.waits.contains(.seconds(15)) }
        let expired = world.last
        expired.holdsClosing = true
        world.clock.advance(.seconds(15))
        await until { expired.closeCalls == 1 }
        await executor.checkpoint()
        #expect(returned.current == nil)
        expired.holdsClosing = false
        await login.value
        #expect(returned.current == .unreachable)
        #expect(expired.loginUsers.isEmpty)
    }
}
