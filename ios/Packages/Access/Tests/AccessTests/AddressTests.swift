@testable import Access
import AccessTesting
@testable import Directory
import Foundation
@testable import Machines
import Testing

@Suite(.timeLimit(.minutes(1))) struct AddressTests {
    private let two = ["100.64.0.8", "fd7a:115c:a1e0::9"]

    @Test func resolvesOnceAndDialsOnlyTheTailnet() async {
        let world = World()
        world.resolver["desk"] = ["192.0.2.8", "100.128.0.1", "100.63.255.255", "fd7a:115c:a1e1::1", "10.0.0.1"] + two
        world.transport.script.dial = { _ in .fails }
        #expect(await world.cause() == .unreachable)
        #expect(world.resolver.calls == [World.desk.name])
        #expect(world.transport.connections.map(\.address) == two)
        #expect(world.transport.connections.allSatisfy { $0.loginUsers.isEmpty })
    }

    @Test func withoutALoginUserNothingIsLookedUpOrDialled() async {
        let world = World()
        for machine in [World.desk, MachineID("100.64.0.9")!] {
            for purpose in [LoginPurpose.session, .files] {
                await #expect(throws: AccessError.missingLoginUser) {
                    _ = try await world.access.connect(Target(machine: machine, loginUser: "", mark: try? world.storage.registrations.mark(of: machine)),
                                                       purpose: purpose, ui: TestUI())
                }
            }
        }
        await #expect(throws: AccessError.missingLoginUser) {
            _ = try await world.access.status(Seed(name: World.seed.name, loginUser: ""), retry: false, ui: TestUI())
        }
        #expect(world.resolver.calls == [])
        #expect(world.transport.connections.isEmpty)
    }

    @Test func anAddressIsNotLookedUp() async {
        let world = World()
        #expect(await world.cause(MachineID("100.64.0.9")!) == nil)
        #expect(world.resolver.calls == [])
        #expect(world.last.address == "100.64.0.9")
        // Machines gives no identity to an address outside the tailnet.
        #expect(MachineID("192.168.0.9") == nil)
    }

    @Test func theNextAddressStartsAfter250MillisecondsOrAFailure() async {
        let world = World()
        world.resolver["desk"] = two + ["100.64.0.10"]
        world.transport.script.dial = { $0 == "100.64.0.10" ? .connects : .hangs }
        let login = world.start()
        await until { world.clock.waits.contains(.milliseconds(250)) }
        world.clock.advance(.milliseconds(249))
        #expect(world.clock.waits.contains(.milliseconds(1)))
        #expect(world.transport.connections.count == 1)
        world.clock.advance(.milliseconds(1))
        await until { world.clock.waits.contains(.milliseconds(250)) }
        #expect(world.transport.connections.count == 2)
        // A failure does not wait for the clock.
        world.transport.connections[1].end(.unreachable)
        #expect(await login.value == nil)
        #expect(world.transport.connections.map(\.address) == two + ["100.64.0.10"])
    }

    @Test func losersAreClosedBeforeSSHAndTheAddressStays() async {
        let world = World()
        world.resolver["desk"] = two
        world.transport.script.dial = { [two] in $0 == two[0] ? .hangs : .connects }
        let transport = world.transport
        world.transport.script.login = { connection in
            #expect(transport.connections[0].closeCalls == 1)
            connection.end(.dropped)
        }
        let login = world.start()
        await until { world.clock.waits.contains(.milliseconds(250)) }
        world.clock.advance(.milliseconds(250))
        #expect(await login.value == .dropped)
        #expect(world.transport.connections.count == 2)
        #expect(world.transport.connections[0].loginUsers == [])
    }

    @Test func eachCauseHasItsName() async {
        let vpn = ObservedNetwork(vpn: true, routes: [IPRoute("100.64.0.0", prefix: 10)!])
        let mobile = ObservedNetwork(vpn: false, routes: [IPRoute("0.0.0.0", prefix: 0)!])
        let unreported = ObservedNetwork(vpn: true, routes: nil)
        let cases: [([String], [ObservedNetwork]?, AccessError)] = [
            ([], [vpn], .unreachable), ([], [mobile], .vpnOff), ([], nil, .unreachable), ([], [mobile, unreported], .unreachable),
            (["192.0.2.8"], [vpn], .outsideTailnet), (["192.0.2.8"], [mobile], .vpnOff), (["192.0.2.8"], nil, .outsideTailnet),
            ([World.deskAddress], [vpn], .unreachable), ([World.deskAddress], [mobile], .vpnOff), ([World.deskAddress], nil, .unreachable),
        ]
        for (answers, networks, expected) in cases {
            let world = World()
            world.resolver["desk"] = answers
            world.networks.withLock { $0 = networks }
            world.transport.script.dial = { _ in .fails }
            #expect(await world.cause() == expected, "\(answers)")
        }
        // Once the Machine answered, the VPN is not the reason.
        let world = World()
        world.networks.withLock { $0 = [mobile] }
        world.transport.script.login = { $0.present(FakeKey.a); $0.end(.dropped) }
        #expect(await world.cause(World.desk, .session, Tap().ui) == .dropped)
    }

    @Test func thirtySecondsForNamesAndThirtyForTheFirstKey() async {
        let names = World()
        names.resolver.hangs = true
        let lookup = names.start()
        await until { !names.resolver.calls.isEmpty && names.clock.waits == [.seconds(30)] }
        names.clock.advance(.seconds(30))
        #expect(await lookup.value == .unreachable)

        let silent = World()
        silent.transport.script.login = { _ in }
        let login = silent.start()
        await until { silent.transport.connections.first?.loginUsers.isEmpty == false && silent.clock.waits == [.seconds(30)] }
        silent.clock.advance(.seconds(30))
        #expect(await login.value == .unreachable)
        #expect(silent.last.released)

        // A person has the time the transport gives, not this limit.
        let world = World(), tap = Tap(), ui = tap.ui
        let asked = world.start(World.desk, .session, ui)
        await until { !ui.asked.isEmpty }
        world.clock.advance(.seconds(60))
        tap.answer.resolve(true)
        #expect(await asked.value == nil)
    }

    /// Two Machines named nas, each in its tailnet. The device completes the short name as the wrong one.
    @Test func theFullNameIsDialledOnceItIsKnown() async throws {
        let one = "100.64.0.21", two = "100.64.0.22"
        func world() -> World {
            let world = World()
            world.resolver["nas.one.ts.net"] = [one]
            world.resolver["nas.two.ts.net"] = [two]
            world.keys.withLock { $0[one] = FakeKey.a; $0[two] = FakeKey.c }
            return world
        }
        let world = world()
        for (row, address) in [("nas.one.ts.net", one), ("nas.two.ts.net", two)] {
            var typed = Machine(manual: MachineID(row)!)
            typed.mark = world.row(MachineID(row)!).mark
            let target = try #require(Target(typed))
            await (try world.access.connect(target, purpose: .session, ui: TestUI())).close()
            #expect(world.resolver.calls.last == row && world.last.address == address)
        }
        // A Seed typed by its short name, before and after another one ties it to its full name.
        world.resolver.short("nas", [one])
        world.answers([:], from: "nas.one.ts.net")
        _ = try await world.access.status(Seed(name: "nas", loginUser: "alex"), retry: true, ui: TestUI())
        #expect(world.resolver.calls.last == "nas")
        try await world.ask("other")
        let open = try await world.trust.begin(for: World.other, scene: UUID())
        try await world.trust.confirmSeed(world.trust.requestSeedConfirmation(open, key: FakeKey.c) { _ in true })
        world.answers(["nas.one.ts.net": [FakeKey.a], "nas.two.ts.net": [FakeKey.c]], from: "other")
        try await world.ask("other")
        world.resolver.short("nas", [two])
        _ = try await world.access.status(Seed(name: "nas", loginUser: "alex"), retry: false, ui: TestUI())
        #expect(world.resolver.calls.last == "nas.one.ts.net" && world.last.address == one)
    }
}
