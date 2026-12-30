@testable import Access
import AccessTesting
import Foundation
@testable import Machines
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1))) struct SeedTests {
    @Test func theFirstSeedNeedsATapAndItsAnswerIsSavedFirst() async throws {
        let world = World(), tap = Tap(), ui = tap.ui
        world.answers(["desk": [FakeKey.a]])
        // A key the owner accepted by hand does not make it a Seed.
        #expect(await world.cause(World.seed) == nil)
        let query = Task { try await world.ask("seed", retry: false, ui) }
        await until { ui.asked == [FakeKey.b.display] }
        #expect(world.last.decisions == [])
        tap.answer.resolve(true)
        let snapshot = try await query.value
        #expect(snapshot.machines.map(\.name).sorted() == ["desk", "seed"])
        #expect(await world.trust.state() == .present(snapshot))
        #expect(world.last.channels.map(\.kind) == [.command(Array("tailscale status --json".utf8))])
        #expect(world.last.released && world.last.loginUsers == ["alex"])
        // The published key now serves without a question.
        let desk = TestUI()
        #expect(await world.cause(World.desk, .remoteScreen(port: LoopbackPort(5900)!), desk) == nil)
        #expect(desk.asked == [])
    }

    @Test func aRefusedFirstSeedAsksAgainOnlyWhenTheOwnerRetries() async throws {
        let world = World(), refusing = TestUI { false }, ui = TestUI()
        await #expect(throws: AccessError.declined) { try await world.ask("seed", retry: false, refusing) }
        await #expect(throws: AccessError.trust(.retryRequired)) { try await world.ask("other", retry: false, ui) }
        #expect(ui.asked == [])
        world.answers([:])
        try await world.ask("seed", retry: true, ui)
        #expect(ui.asked == [FakeKey.b.display])
    }

    @Test func aFirstSeedInAnotherWindowWaits() async throws {
        let world = World(), tap = Tap(), ui = tap.ui
        world.answers([:])
        let first = Task { try await world.ask("seed", retry: false, ui) }
        await until { !ui.asked.isEmpty }
        await #expect(throws: AccessError.trust(.waitingForDecision)) { try await world.ask("other") }
        tap.answer.resolve(true)
        _ = try await first.value
        world.answers([:], from: "other")
        try await world.ask("other")
        #expect(await world.pins(World.other)?[FakeKey.c]?.automaticSource == World.other)
    }

    @Test func onlyAWholeAnswerOfACommandThatEndedWellIsSaved() async throws {
        let whole = status(["desk": [FakeKey.a]], from: "seed")
        let cases: [(@Sendable (FakeChannel) -> Void, AccessError)] = [
            ({ $0.send(whole); $0.finish(.exited(1)) }, .trust(.invalidAnswer)),
            ({ $0.send(whole); $0.finish(.eof) }, .trust(.invalidAnswer)),
            ({ $0.send(whole); $0.finish(.signal) }, .trust(.invalidAnswer)),
            ({ $0.send(String(whole.dropLast(3))); $0.finish(.exited(0)) }, .trust(.invalidAnswer)),
            ({ $0.send(Array(whole.utf8), isError: true); $0.finish(.exited(0)) }, .trust(.invalidAnswer)),
            ({ $0.send([0xff]); $0.finish(.exited(0)) }, .trust(.invalidAnswer)),
            ({ $0.finish(.ended(.commandRefused)) }, .channelRefused),
        ]
        for (index, (command, expected)) in cases.enumerated() {
            let world = World()
            world.transport.script.command = { _, channel in command(channel) }
            await #expect(throws: expected, "\(index)") { try await world.ask() }
            #expect(await world.pins() == nil)
            #expect(world.last.released)
        }
        // Two writes of the Machine may cut a character.
        let world = World(), bytes = Array(whole.utf8)
        world.transport.script.command = { _, channel in
            for byte in bytes { channel.send([byte]) }
            channel.finish(.exited(0))
        }
        try await world.ask()
    }

    @Test func aDropOrAFailedWriteReturnsNoList() async throws {
        let world = World()
        world.transport.script.command = { [transport = world.transport] _, channel in
            channel.send(status(["desk": [FakeKey.a]], from: "seed"))
            transport.connections.last!.end(.dropped)
        }
        await #expect(throws: AccessError.dropped) { try await world.ask() }
        #expect(await world.pins() == nil)
        let storage = world.storage
        world.transport.script.command = { _, channel in
            storage.failWrites = true
            channel.send(status(["desk": [FakeKey.a]], from: "seed"))
            channel.finish(.exited(0))
        }
        await #expect(throws: AccessError.trust(.writeFailed)) { try await world.ask() }
        #expect(await world.pins() == nil)
    }

    @Test func aKeyThatChangesDuringTheQuerySavesNothing() async throws {
        let world = World()
        world.transport.script.command = { [transport = world.transport] _, channel in
            let connection = transport.connections.last!
            connection.present(FakeKey.c, rekey: true)
            // The whole answer is there, and it ended well, but Access already knows of the other key.
            while connection.closeCalls == 0 { Thread.sleep(forTimeInterval: 0.001) }
            channel.send(status(["desk": [FakeKey.a]], from: "seed"))
            channel.finish(.exited(0))
        }
        await #expect(throws: AccessError.hostKeyMismatch(FakeKey.c.display)) { try await world.ask() }
        #expect(await world.pins() == nil)
        #expect(await world.pins(World.seed)?.keys.map { $0 } == [FakeKey.b])
    }

    @Test func aQueryHasThirtySecondsWithoutTheOwnersTime() async {
        let world = World(), tap = Tap(), ui = tap.ui
        world.transport.script.command = { _, _ in }
        let over = Shared(false)
        let query = Task {
            defer { over.withLock { $0 = true } }
            return try await world.ask("seed", retry: false, ui)
        }
        await until { !ui.asked.isEmpty }
        world.clock.advance(.seconds(300))
        tap.answer.resolve(true)
        await until { over.withLock { $0 } || (world.last.channels.count == 1 && world.clock.waits == [.seconds(30)]) }
        guard !over.withLock({ $0 }) else {
            Issue.record("The owner's time counted")
            return
        }
        world.clock.advance(.seconds(30))
        await #expect(throws: AccessError.dropped) { try await query.value }
        #expect(world.last.released)

        // An Approval counts. The list must not hang on it, and the cause says why.
        world.transport.script.trusted = { $0.banner("https://login.tailscale.com/a/1") }
        let held = TestUI(), waiting = Task { try await world.ask("seed", retry: false, held) }
        await until { !held.approvals.isEmpty && world.clock.waits == [.seconds(30)] }
        world.clock.advance(.seconds(30))
        await #expect(throws: AccessError.approvalExpired) { try await waiting.value }
    }

    @Test func aReinstalledSeedReturnsThroughASecondOne() async throws {
        let world = World()
        world.answers([:])
        try await world.ask()
        world.keys.withLock { $0[World.seedAddress] = FakeKey.a }
        await #expect(throws: AccessError.hostKeyMismatch(FakeKey.a.display)) { try await world.ask() }
        // The owner confirms the second Seed, which publishes the new key of the first.
        world.answers(["seed": [FakeKey.a]], from: "other")
        try await world.ask("other")
        #expect(await world.pins(World.seed)?.keys.map { $0 } == [FakeKey.b])
        let attempt = try await world.trust.begin(for: World.other, scene: UUID())
        try await world.trust.confirmSeed(
            try await world.trust.requestSeedConfirmation(attempt, key: FakeKey.c) { _ in true })
        try await world.ask("other")
        await #expect(throws: AccessError.trust(.blocked)) { try await world.ask() }
        try await world.confirmReplacement(World.seed)
        world.answers([:])
        let ui = TestUI()
        try await world.ask("seed", retry: false, ui)
        #expect(ui.asked == [])
    }

    // MARK: Through the list

    private func list(_ world: World, _ seeds: [String], _ ui: TestUI = TestUI()) -> MachineList {
        let stores = MachineStores(trust: world.trust, recent: Memory(), options: Memory(), seeds: {
            let store = Memory<[String]>()
            store.save(seeds.map(full))
            return store
        }())
        return MachineList(stores: stores, clock: { Date(timeIntervalSince1970: 0) },
                           query: world.access.listQuery { (ui, false) })
    }

    @Test func aChangedSeedIsSkippedAndTheWarningStays() async throws {
        let world = World()
        world.answers([:])
        try await world.ask()
        world.answers(["desk": [FakeKey.a]], from: "other")
        world.keys.withLock { $0[World.seedAddress] = FakeKey.a }
        let list = list(world, ["seed", "other"])
        await list.refresh()
        let state = await list.state
        #expect(state.phase == .ready && state.source?.seed == World.other.name)
        #expect(state.seedIssues == [.init(name: World.seed.name, cause: .mismatch(FakeKey.a.display))])
        #expect(await world.pins(World.seed)?.keys.map { $0 } == [FakeKey.b])
        // The second Seed's answer was saved, as an automatic identity.
        #expect(await world.pins()?[FakeKey.a]?.allowsRemoteScreen == false)
    }

    @Test func anUnreachableSeedGivesWayAndARefusalDoesNot() async throws {
        let world = World()
        world.answers([:], from: "other")
        world.transport.script.dial = { $0 == World.seedAddress ? .fails : .connects }
        let found = list(world, ["seed", "other"])
        await found.refresh()
        #expect(await found.state.source?.seed == World.other.name)

        let refused = World(), ui = TestUI { false }
        let stopped = list(refused, ["seed", "other"], ui)
        await stopped.refresh()
        #expect(ui.asked.count == 1 && refused.transport.connections.count == 1)
        #expect(await stopped.state.phase == .failed(.trust(.declined), hasCache: false))
    }

    @Test func aDropWhileAskingAboutTheFirstSeedIsNotARefusal() async throws {
        for _ in 0..<100 {
            let world = World()
            world.answers(["desk": [FakeKey.a]], from: "other")
            // The first question stays open until the connection drops. The owner accepts the second.
            let asked = Shared(0)
            let ui = TestUI {
                guard asked.withLock({ $0 += 1; return $0 }) == 1 else { return true }
                world.last.end(.dropped)
                await until { Task.isCancelled }
                return false
            }
            let list = list(world, ["seed", "other"], ui)
            await list.refresh()
            let state = await list.state
            #expect(state.phase == .ready && state.source?.seed == World.other.name)
            #expect(state.seedIssues == [])
            #expect(ui.asked == [FakeKey.b.display, FakeKey.c.display])
            #expect(await world.pins(World.seed) == nil)
        }
        // A refusal after the drop still stops the next question.
        let world = World(), open = Tap().ui
        let dropped = Task { try await world.ask("seed", retry: false, open) }
        await until { !open.asked.isEmpty }
        world.last.end(.dropped)
        await #expect(throws: AccessError.dropped) { try await dropped.value }
        await #expect(throws: AccessError.declined) { try await world.ask("seed", retry: false, TestUI { false }) }
        await #expect(throws: AccessError.trust(.retryRequired)) { try await world.ask() }
    }

    @Test func theListKnowsThatTheVPNIsOff() async {
        let world = World()
        world.networks.withLock { $0 = [] }
        world.transport.script.dial = { _ in .fails }
        let list = list(world, ["seed"])
        await list.refresh()
        #expect(await list.state.phase == .failed(.vpnOff([World.seed.name]), hasCache: false))
    }
}
