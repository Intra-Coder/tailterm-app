@_spi(PrivateRoute) @testable import Access
import AccessTesting
import Dispatch
import Machines
import Testing

@Test(.timeLimit(.minutes(1))) func queuedAddressExpiresBeforeTCP() async {
    let world = World(), starts = Shared(0)
    world.transport.script.dial = { _ in
        starts.withLock { $0 += 1 }
        return .fails
    }
    let queue = DispatchQueue(label: "test.dial")
    queue.suspend()
    let submitted = Promise<Void>()
    let adapter = TransportLogin(dialer: world.transport, clock: world.clock.access, dialQueue: { queue })
    let access = SSHAccess(trust: world.trust, resolver: world.resolver, adapter: adapter,
                           networks: { nil }, clock: world.clock.access)
    let login = Submission.$queued.withValue({ if $0 === queue { submitted.resolve(()) } }) {
        Task { () -> AccessError? in
            do throws(AccessError) {
                let link = try await access.connect(Target(machine: World.desk, loginUser: "visitor"),
                                                    purpose: .remoteScreen(port: LoopbackPort(5900)!), ui: TestUI())
                await link.close()
                return nil
            } catch { return error }
        }
    }
    await until { submitted.current != nil && world.clock.waits.contains(.seconds(15)) }
    world.clock.advance(.seconds(16), wakeSleepers: false)
    queue.resume()
    #expect(await login.value == .unreachable)
    #expect(starts.withLock { $0 } == 0)
}
