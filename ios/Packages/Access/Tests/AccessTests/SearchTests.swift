@testable import Access
import AccessTesting
import Foundation
@testable import Machines
import Testing

let approvalPage = "https://login.tailscale.com/a/1"

func search(_ world: World, _ ui: any AccessUI, names: [String] = ["seed", "other"],
            queue: DiskQueue = DiskQueue("tailterm.machines"),
            window: MachineList.Window? = nil, query: MachineList.Query? = nil) -> MachineList {
    let seeds = Memory<[String]>()
    seeds.save(names.map(full))
    let stores = MachineStores(trust: world.trust, recent: Memory(), options: Memory(), seeds: seeds)
    return MachineList(stores: stores, clock: { Date(timeIntervalSince1970: 0) },
                       window: window ?? { ui }, query: query ?? world.access.listQuery(), queue: queue)
}

extension SeedTests {
    @Test func aDeferredSearchCanBeClaimedOnce() async throws {
        let world = World(), first = TestUI(), second = TestUI(), gate = Promise<Bool>()
        world.answers([:])
        await #expect(throws: AccessError.declined) { try await world.ask("seed", TestUI { false }) }
        let list = search(world, first, window: { _ = await gate.value(); return first })
        let task = Task { await list.refresh() }
        await until { await list.state.waiting == .deferred }
        let id = try #require(await list.state.search?.id)
        #expect(world.resolver.calls.count == 1)
        #expect(await list.touch(in: second) == id)
        gate.resolve(true)
        await task.value
        await until { await list.state.phase == .ready }
        let result = await list.state
        #expect(result.search?.scene == second.scene)
        #expect(result.search?.origin == .touch)
        #expect(first.asked.isEmpty && second.asked.count == 1)
        #expect(world.resolver.calls.count == 2)
    }

    @Test func cancellationBeforeWindowAndDuringResolution() async throws {
        let world = World(), first = TestUI(), second = TestUI(), gate = Promise<Bool>()
        let list = search(world, first, window: { _ = await gate.value(); return first })
        let task = Task { await list.refresh() }
        await until { await list.state.waiting == .deferred }
        let old = try #require(await list.state.search?.id)
        await list.cancel(old)
        gate.resolve(true)
        await task.value
        #expect(world.resolver.calls.isEmpty)
        world.resolver.hangs = true
        let live = try #require(await list.touch(in: first))
        await until { !world.resolver.calls.isEmpty }
        await list.cancel(old)
        #expect(await list.touch(in: second) == nil)
        #expect(await list.state.search?.scene == first.scene)
        await list.cancel(live)
        #expect(await list.state.stopped?.reason == .cancelled)
        #expect(world.transport.connections.isEmpty)
    }

    @Test func oneOwnerAcrossFallbackAndNoStoredTouch() async throws {
        let world = World(), a = TestUI(), b = TestUI(), gate = Promise<Bool>()
        let contexts = Shared<[SearchContext]>([])
        let list = search(world, a, query: { request in
            contexts.withLock { $0.append(request.context) }
            if request.name == World.seed.name { _ = await gate.value(); return nil }
            #expect(!request.retry)
            throw SearchFailure.loginRefused
        })
        let running = Task { await list.refresh() }
        await until { contexts.withLock { !$0.isEmpty } }
        #expect(await list.touch(in: b) == nil)
        gate.resolve(true)
        await running.value
        let context = try #require(await list.state.search)
        #expect(context.scene == a.scene && context.origin == .automatic)
        #expect(context.initial == World.seed.name)
        #expect(contexts.withLock { $0 } == [context, context])
    }

    @Test(arguments: [false, true])
    func savingWhileAsked(removing: Bool) async throws {
        let world = World(), tap = Tap(), ui = tap.ui
        world.answers([:])
        let list = search(world, ui)
        let running = Task { await list.refresh() }
        await until { !ui.asked.isEmpty }
        #expect(await list.state.waiting == .asking(World.seed.name, ui.scene))
        await list.refresh()
        var draft = try await list.editSeeds()
        if removing { draft.remove(at: 0) }
        try await list.save(draft)
        tap.answer.resolve(true)
        await running.value
        #expect(ui.asked.count == 1)
        #expect((await world.pins(World.seed) == nil) == removing)
        if removing { #expect(await list.state.stopped?.reason == .interrupted) }
        else { #expect(await list.state.phase == .ready) }
    }

    @Test(arguments: [false, true])
    func theNextSeedIsAName(removed: Bool) async throws {
        let world = World(), ui = TestUI { false }
        let list = search(world, ui, names: ["seed", "other", "desk"])
        await list.refresh()
        #expect(await list.state.stopped?.next == World.other.name)
        var draft = try await list.editSeeds()
        if removed { draft.remove(at: 1) } else { draft.move(from: 1, to: 0) }
        try await list.save(draft)
        _ = await list.touch(in: ui)
        await until { await list.state.stopped != nil }
        if removed {
            #expect(world.resolver.calls == [World.seed.name])
            #expect(await list.state.stopped?.reason == .seedsChanged)
        } else {
            #expect(world.resolver.calls == [World.seed.name, World.other.name])
            #expect(ui.asked.count == 2)
        }
    }

    @Test func aWriteThatUsesTheLastSecondConfirmsWithoutAList() async throws {
        let world = World(), listUI = TestUI()
        let list = search(world, listUI)
        world.storage.writing.withLock { $0 = { [clock = world.clock] in clock.advance(.seconds(30)) } }
        await list.refresh()
        #expect(await world.pins(World.seed)?[FakeKey.b]?.confirmedSeed == true)
        #expect(await list.state.stopped?.reason == .confirmedWithoutList)
        #expect(world.resolver.calls.count == 1)
    }

    @Test func silenceAndLateAnswersCannotSave() async throws {
        let world = World(), tap = Tap(), ui = tap.ui
        let list = search(world, ui)
        let running = Task { await list.refresh() }
        await until { !ui.asked.isEmpty && world.clock.waits == [.seconds(1800)] }
        world.clock.advance(.seconds(1800))
        await running.value
        #expect(await list.state.stopped?.reason == .unanswered)
        await list.refresh()
        #expect(ui.asked.count == 1)
        let next = Tap(), other = next.ui
        let id = try #require(await list.touch(in: other))
        await until { !other.asked.isEmpty }
        tap.answer.resolve(true)
        #expect(!tap.answer.resolve(true))
        await list.cancel(id, scene: other.scene)
        next.answer.resolve(true)
        await until { world.last.released }
        #expect(await world.pins(World.seed) == nil)
        #expect(await world.pins(World.other) == nil)
        #expect(await list.state.stopped?.reason == .interrupted)
    }

    @Test(arguments: [false, true], [SearchFailure.approvalDropped, .approvalDenied, .approvalExpired, .cancelled, .seedsChanged])
    func approvalNeedsAnotherTouch(known: Bool, end: SearchFailure) async throws {
        let world = World(), ui = TestUI()
        world.answers([:])
        if known { try await world.ask() }
        world.transport.script.trusted = { $0.banner(approvalPage) }
        let list = search(world, ui)
        let running = Task { await list.refresh() }
        await until { ui.approvals.count == 1 && world.clock.waits == [.seconds(1800)] }
        #expect(await list.state.waiting == .approval(World.seed.name, ui.scene))
        world.storage.fault = .locked
        await list.reread()
        world.storage.fault = nil
        await list.refresh()
        var draft = try await list.editSeeds()
        try await list.save(draft)
        let id = try #require(await list.state.search?.id)
        switch end {
        case .approvalExpired: world.clock.advance(.seconds(1800))
        case .approvalDenied: world.last.banner("tailscale: access denied")
        case .cancelled: await list.cancel(id)
        case .seedsChanged: draft.remove(at: 0); try await list.save(draft)
        default: world.last.end(.dropped)
        }
        await running.value
        let calls = world.resolver.calls
        await list.refresh()
        #expect(world.resolver.calls == calls)
        #expect(await list.state.stopped?.reason == end)
        #expect(await list.state.stopped?.next == World.other.name)
        #expect(ui.approvals.count == 1)
        let next = try #require(await list.touch(in: ui))
        await until { ui.approvals.count == 2 }
        #expect(world.resolver.calls.last == World.other.name)
        await list.cancel(next)
    }

    @Test func approvalBeforeNotificationStillStops() async throws {
        let world = World(), ui = SlowUI()
        defer { ui.release() }
        world.answers([:])
        try await world.ask()
        world.transport.script.trusted = { $0.banner(approvalPage) }
        let list = search(world, ui)
        let running = Task { await list.refresh() }
        await until { await list.state.waiting == .approval(World.seed.name, ui.scene) }
        world.last.end(.dropped)
        await running.value
        await list.refresh()
        #expect(ui.approvals == 0)
        #expect(world.resolver.calls.count == 2)
        #expect(await list.state.stopped?.reason == .approvalDropped)
    }

    @Test func removalAfterRecheckPreventsHandOver() async throws {
        let world = World(), reached = Promise<Bool>(), release = Promise<Bool>()
        let login = Task {
            await Submission.$beforeHandOver.withValue({
                reached.resolve(true)
                _ = await release.wait()
            }) { await world.cause() }
        }
        _ = await reached.wait()
        try await world.remove(World.desk)
        release.resolve(true)
        #expect(await login.value == .trustWithdrawn)
        #expect(world.last.released)
    }
}

extension SeedTests {
    @Test(arguments: [
        SearchFailure.unresolved, .resolutionFailed, .outsideTailnet, .vpnOff, .noAnswer,
        .policyDenied, .loginRefused, .unknownLoginUser, .unreadableKey, .trust(.writeFailed),
        .trust(.invalidAnswer), .trust(.declined), .trust(.mismatch(FakeKey.a.display))
    ])
    func theListKeepsTheCause(_ reason: SearchFailure) async throws {
        struct Broken: AddressResolver {
            func addresses(for name: String) async throws -> [IPAddress] { throw StorageFailure.load }
        }
        let world = World(), ui = TestUI { reason != .trust(.declined) }
        var query = world.access.listQuery()
        switch reason {
        case .unresolved: world.resolver["seed"] = []
        case .resolutionFailed:
            query = SSHAccess(trust: world.trust, resolver: Broken(), dialer: world.transport,
                              networks: { nil }, clock: world.clock.access).listQuery()
        case .outsideTailnet: world.resolver["seed"] = ["127.0.0.1"]
        case .vpnOff, .noAnswer:
            if reason == .vpnOff { world.networks.withLock { $0 = [] } }
            world.transport.script.dial = { _ in .fails }
        case .policyDenied: world.transport.script.trusted = { $0.banner("tailscale: access denied") }
        case .loginRefused: world.transport.script.trusted = { $0.end(.loginRefused) }
        case .unknownLoginUser:
            world.transport.script.trusted = { $0.banner(#"tailscale: failed to look up local user "alex""#) }
        case .unreadableKey: world.transport.script.login = { $0.present([1]) }
        case .trust(.writeFailed): world.storage.failWrites = true
        case .trust(.mismatch):
            world.answers([:])
            try await world.ask()
            world.keys.withLock { $0[World.seedAddress] = FakeKey.a }
        default: break
        }
        let list = search(world, ui, names: ["seed"], query: query)
        await list.refresh()
        let result = await list.state
        #expect(result.stopped?.context == result.search)
        #expect(result.stopped?.name == World.seed.name)
        #expect(result.stopped?.reason == reason)
    }

    /// Every Seed is asked as the same user: without one the search stops at the first, with that cause.
    @Test func withoutALoginUserTheSearchStopsWithThatCause() async throws {
        let world = World()
        let ask = world.access.listQuery()
        let list = search(world, TestUI(), names: ["seed", "other"], query: { request in
            try await ask(SeedRequest(seed: Seed(name: request.name, loginUser: ""), context: request.context,
                                      window: request.window, progress: request.progress))
        })
        await list.refresh()
        let result = await list.state
        #expect(result.stopped?.reason == .missingLoginUser)
        #expect(result.stopped?.name == World.seed.name)
        #expect(world.resolver.calls == [])
    }

    @Test func theTwoWaitsGiveBackOnlyUnusedSeconds() async throws {
        let world = World(), tap = Tap(), ui = tap.ui
        world.transport.script.login = { _ in }
        world.transport.script.trusted = { $0.banner(approvalPage) }
        world.transport.script.command = { _, _ in }
        let list = search(world, ui)
        let task = Task { await list.refresh() }
        await until { world.transport.connections.first?.loginUsers == ["alex"] }
        world.clock.advance(.seconds(7))
        world.last.present(FakeKey.b)
        await until { !ui.asked.isEmpty }
        world.clock.advance(.seconds(500))
        tap.answer.resolve(true)
        await until { ui.approvals.count == 1 }
        world.last.banner(approvalPage + "2")
        await until { world.clock.waits.contains(.seconds(1)) }
        world.clock.advance(.seconds(600))
        world.last.emit(.loggedIn)
        await until { !world.last.channels.isEmpty && world.clock.waits == [.seconds(23)] }
        world.clock.advance(.seconds(23))
        await task.value
        #expect(ui.approvals.count == 1)
        #expect(await list.state.stopped?.reason == .confirmedWithoutList)
        #expect(await list.state.stopped?.waitingAtEnd == nil)
    }

    @Test func droppingDuringTheCommandAfterConfirmationStopsTheSearch() async throws {
        let world = World()
        world.transport.script.command = { [transport = world.transport] _, _ in
            transport.connections.last?.end(.dropped)
        }
        let list = search(world, TestUI())
        await list.refresh()
        #expect(await list.state.stopped?.reason == .confirmedWithoutList)
        #expect(await list.state.stopped?.next == World.other.name)
        #expect(world.transport.connections.count == 1)
    }
}

extension SeedTests {
    @Test func aLateYesBeforeTheAlarmStillCountsAsSilence() async throws {
        let world = World(), tap = Tap(), ui = tap.ui
        let list = search(world, ui)
        let task = Task { await list.refresh() }
        await until { !ui.asked.isEmpty && world.clock.waits == [.seconds(1800)] }
        world.clock.advance(.seconds(1800), wakeSleepers: false)
        tap.answer.resolve(true)
        await task.value
        #expect(await list.state.stopped?.reason == .unanswered)
        #expect(await world.pins(World.seed) == nil)
        await list.refresh()
        #expect(ui.asked.count == 1)
    }

    @Test func unlockDuringAQuestionDoesNotTransferIt() async throws {
        let world = World(), tap = Tap(), ui = tap.ui
        let list = search(world, ui)
        let task = Task { await list.refresh() }
        await until { !ui.asked.isEmpty }
        let id = try #require(await list.state.search?.id)
        world.storage.fault = .locked
        await list.reread()
        world.storage.fault = nil
        await list.refresh()
        #expect(await list.touch(in: TestUI()) == nil)
        await list.cancel(id, scene: UUID())
        #expect(await list.state.waiting == .asking(World.seed.name, ui.scene))
        world.last.end(.dropped)
        await task.value
        #expect(await list.state.stopped?.reason == .interrupted)
        #expect(await list.state.stopped?.next == World.other.name)
        await list.refresh()
        #expect(ui.asked.count == 1)
        #expect(await world.pins(World.seed) == nil)
    }
}
