@testable import Access
import AccessTesting
import Foundation
@testable import Machines
import Testing

extension SeedTests {
    @Test(arguments: [false, true])
    func aMissingNextNameIsConsumedOnce(approval: Bool) async throws {
        let world = World(), ui = TestUI { approval }
        let list = search(world, ui)
        if approval {
            world.transport.script.trusted = {
                $0.banner(approvalPage)
                $0.end(.dropped)
            }
        }
        await list.refresh()
        let stop = try #require(await list.state.stopped)
        #expect(stop.reason == (approval ? .approvalDropped : .trust(.declined)))
        #expect(stop.next == World.other.name)
        var draft = try await list.editSeeds()
        draft.remove(at: 1)
        try await list.save(draft)
        #expect(await list.state.stopped == stop)
        #expect(world.resolver.calls == [World.seed.name])

        _ = await list.touch(in: ui)
        #expect(await list.state.stopped?.reason == .seedsChanged)
        #expect(await list.state.stopped?.next == nil)
        #expect(world.resolver.calls == [World.seed.name])
        if approval {
            await list.refreshIfIdle()
            try await list.save(draft)
            #expect(world.resolver.calls.count == 1)
        }

        world.transport.script.trusted = { $0.emit(.loggedIn) }
        world.answers([:])
        let second = try #require(await list.touch(in: TestUI()))
        #expect(await list.state.search?.initial == World.seed.name)
        await until { await list.state.phase != .loading }
        #expect(await list.state.search?.id == second)
        #expect(await list.state.phase == .ready)
        #expect(world.resolver.calls.count == 2)
        await list.refreshIfIdle()
        #expect(world.resolver.calls.count == 3)
        try await list.save(draft)
        await until { await list.state.phase != .loading }
        #expect(world.resolver.calls.count == 4)
    }

    @Test(arguments: 1...2)
    func aDropAfterYesNeedsATouch(read: Int) async throws {
        let world = World(), reads = Shared(0)
        let ui = TestUI {
            let connection = world.last
            world.storage.reading.withLock { callback in
                callback = {
                    if reads.withLock({ $0 += 1; return $0 }) == read { connection.end(.dropped) }
                }
            }
            return true
        }
        await #expect(throws: AccessError.dropped) { try await world.ask("seed", ui) }
        world.storage.reading.withLock { $0 = {} }
        #expect(await world.pins(World.seed) == nil)
        let other = TestUI()
        await #expect(throws: AccessError.trust(.retryRequired)) { try await world.ask("seed", other) }
        #expect(other.asked.isEmpty)
        world.answers([:])
        try await world.ask("seed", retry: true, other)
        #expect(other.asked.count == 1)
    }

    @Test(arguments: [Event.cancel, .save, .saveSecond])
    func cancellationFromTheWriteReportsTheSavedKey(event: Event) async throws {
        let world = World(), tap = Tap(), ui = tap.ui
        world.answers([:])
        // Share the executor only here. The store can then cancel synchronously
        // inside replace, before it copies the key, without holding a thread.
        let list = search(world, ui, queue: world.trust.queue)
        let id = try #require(await list.touch(in: ui))
        await until { !ui.asked.isEmpty }
        let entered = Promise<Void>()
        world.storage.writing.withLock { action in
            action = {
                guard entered.resolve(()) else { return }
                list.assumeIsolated { isolated in
                    if event == .cancel {
                        isolated.cancel(id, scene: ui.scene)
                    } else {
                        do {
                            var draft = try isolated.editSeeds()
                            draft.remove(at: event == .save ? 0 : 1)
                            try isolated.saveSeeds(draft)
                        } catch { Issue.record(error) }
                    }
                    #expect(isolated.state.stopped == nil)
                    #expect(isolated.state.search?.id == id)
                }
            }
        }
        defer { world.storage.writing.withLock { $0 = {} } }
        tap.answer.resolve(true)
        await until { await list.state.phase != .loading }
        #expect(entered.current != nil)
        #expect(await world.pins(World.seed)?[FakeKey.b]?.confirmedSeed == true)
        #expect(await list.state.stopped?.reason == .confirmedWithoutList)
        #expect(await list.state.stopped?.next == (event == .cancel ? World.other.name : nil))
        #expect(world.resolver.calls.count == 1)
    }

    @Test(arguments: [0, 1])
    func removingASeedBeforeTheKeyStopsTheTouch(index: Int) async throws {
        let world = World(), ui = TestUI()
        if index == 1 {
            // A fallback to the withdrawn Seed would succeed without another question.
            world.answers(["desk": [FakeKey.a]], from: "other")
            try await world.ask("other")
        }
        let previous = world.resolver.calls
        let login = world.transport.script.login
        let waiting = Promise<FakeConnection>()
        world.transport.script.login = { waiting.resolve($0) }
        let list = search(world, ui)
        let id = try #require(await list.touch(in: ui))
        let first = await waiting.wait()
        world.transport.script.login = login
        var draft = try await list.editSeeds()
        draft.move(from: 1, to: 0)
        try await list.save(draft)
        #expect(await list.state.search?.id == id)
        #expect(await list.state.phase == .loading)
        draft = try await list.editSeeds()
        draft.remove(at: 1 - index)
        try await list.save(draft)
        if index == 0 { first.present(FakeKey.b) }
        else { first.end(.dropped) }
        await until { await list.state.phase != .loading }
        await until { first.released }
        #expect(ui.asked.isEmpty)
        #expect(await world.pins(World.seed) == nil)
        #expect(await list.state.stopped?.reason == .seedsChanged)
        #expect(await list.state.stopped?.next == nil)
        #expect(await list.state.source == nil)
        #expect(await list.state.machines.isEmpty)
        #expect(world.resolver.calls == previous + [World.seed.name])
        world.answers([:], from: index == 0 ? "other" : "seed")
        _ = await list.touch(in: ui)
        await until { await list.state.phase != .loading }
        #expect(world.resolver.calls == previous + [World.seed.name] + draft.names)
        #expect(await list.state.phase == .ready)
    }

    @Test(arguments: [false, true])
    func aTouchedLoginKeepsItsOnlyApprovalThroughTheCommand(automatic: Bool) async throws {
        let world = World(), ui = TestUI()
        let list = search(world, ui)
        world.transport.script.trusted = { $0.banner(approvalPage) }
        world.transport.script.command = { _, _ in }
        if automatic { Task { await list.refresh() } }
        else { _ = await list.touch(in: ui) }
        await until { !ui.approvals.isEmpty }
        let id = try #require(await list.state.search?.id)
        world.last.emit(.loggedIn)
        await until { !world.last.channels.isEmpty }
        let command = world.last.channels[0]
        // A replacement would fail immediately instead of waiting for another tap.
        world.transport.script.dial = { _ in .fails }
        await list.refresh()
        try await list.save(list.editSeeds())
        await list.reread()
        #expect(await list.state.search?.id == id)
        #expect(world.resolver.calls.count == 1)
        command.send(status([:], from: "seed"))
        command.finish(.exited(0))
        await until { await list.state.phase != .loading }
        #expect(await list.state.phase == .ready)
        #expect(ui.approvals.count == 1)
    }

    @Test func resetClearsEveryWindowWhileApprovalBlocksRefresh() async throws {
        let world = World(), ui = TestUI()
        let list = search(world, ui)
        world.answers(["desk": [FakeKey.a]])
        await list.refresh()
        #expect(await list.state.machines.isEmpty == false)
        world.transport.script.trusted = { $0.banner(approvalPage); $0.end(.dropped) }
        await list.refresh()
        let stop = try #require(await list.state.stopped)
        #expect(stop.reason == .approvalDropped)
        let updates = await list.states()
        var window = updates.makeAsyncIterator()
        #expect(await window.next()?.machines.isEmpty == false)
        // Drain the subscription handshake before reset. Leave the old rows buffered
        // in a second window so a missing publication fails without a timer.
        await until { await !world.trust.eventObservers.isEmpty }
        await world.trust.emit(.replaced(World.desk, confirmed: [FakeKey.a]))
        #expect(await window.next()?.machines.isEmpty == false)
        let second = await list.states()
        try await world.reset()
        for observer in await world.trust.eventObservers.values { observer.finish() }
        await list.finishFollowingTrustEvents()
        var latest = second.makeAsyncIterator()
        let state = try #require(await latest.next())
        #expect(state.machines.isEmpty)
        #expect(state.source == nil)
        #expect(state.stopped == stop)
        if state.machines.isEmpty { #expect(await window.next()?.machines.isEmpty == true) }
        #expect(world.resolver.calls.count == 2)
    }
}

extension SeedTests {
    enum Event: Int, CaseIterable, Sendable {
        case touch, automatic, save, saveSecond, cancel, unlock, drop, answer
    }

    enum Effect {
        case keep, start, resume, claim, cancel, remove, interrupt, fallback, lost, approveLost, success, confirmed
    }

    enum Stage: CaseIterable, Sendable {
        case idle, deferred, automatic, touched, question, approval, touchedQuestion, touchedApproval
        case command, automaticCommand, writing, ready, stopped, blocked, warned

        var effects: [Effect] {
            switch self {
            //                       touch    automatic first       second      cancel      unlock  drop          answer
            case .idle:             [.start,  .start,   .start,     .start,     .keep,      .keep,  .keep,        .keep]
            case .deferred:         [.claim,  .keep,    .remove,    .remove,    .cancel,    .keep,  .keep,        .success]
            case .automatic:        [.keep,   .start,   .start,     .start,     .cancel,    .keep,  .fallback,    .success]
            case .touched:          [.keep,   .keep,    .remove,    .remove,    .cancel,    .keep,  .fallback,    .success]
            case .question:         [.keep,   .keep,    .interrupt, .keep,      .interrupt, .keep,  .interrupt,   .success]
            case .approval:         [.keep,   .keep,    .remove,    .keep,      .cancel,    .keep,  .approveLost, .success]
            case .touchedQuestion:  [.keep,   .keep,    .remove,    .remove,    .interrupt, .keep,  .interrupt,   .success]
            case .touchedApproval:  [.keep,   .keep,    .remove,    .remove,    .cancel,    .keep,  .approveLost, .success]
            case .command:          [.keep,   .keep,    .remove,    .remove,    .cancel,    .keep,  .lost,        .success]
            case .automaticCommand: [.keep,   .keep,    .remove,    .keep,      .cancel,    .keep,  .lost,        .success]
            case .writing:          [.keep,   .keep,    .confirmed, .confirmed, .confirmed, .keep,  .confirmed,   .success]
            case .ready:            [.start,  .start,   .start,     .start,     .keep,      .keep,  .keep,        .keep]
            case .stopped:          [.resume, .start,   .keep,      .keep,      .keep,      .keep,  .keep,        .keep]
            case .blocked:          [.resume, .keep,    .keep,      .keep,      .keep,      .keep,  .keep,        .keep]
            case .warned:           [.start,  .keep,    .keep,      .keep,      .keep,      .keep,  .keep,        .keep]
            }
        }
    }

    @Test(arguments: Stage.allCases, Event.allCases)
    func searchTransitions(stage: Stage, event: Event) async throws {
        let world = World(), a = TestUI(), b = TestUI()
        let arrival = Promise<Bool>(), finish = Promise<Bool>(), entered = Promise<Bool>()
        let calls = Shared<[String]>([])
        let answer = status([:], from: "seed")
        let names = stage == .warned ? ["seed", "other", "desk"] : ["seed", "other"]
        let list = search(world, a, names: names, window: {
            if stage == .deferred { _ = await arrival.value() }
            return a
        }, query: { request in
            let count = calls.withLock { $0.append(request.name); return $0.count }
            if count > 1 { return answer }
            switch stage {
            case .idle, .deferred, .ready: return answer
            case .blocked, .warned:
                #expect(request.requestApproval())
                throw SearchFailure.approvalDropped
            case .stopped: throw SearchFailure.loginRefused
            case .question, .touchedQuestion: #expect(request.deliverQuestion())
            case .approval, .touchedApproval: #expect(request.requestApproval())
            case .writing:
                #expect(request.deliverQuestion())
                try request.beginConfirmation()
                entered.resolve(true)
                let success = await finish.wait()
                request.answered(confirmed: true)
                guard success else { throw SearchFailure.confirmedWithoutList }
                return answer
            case .command, .automaticCommand:
                #expect(request.requestApproval())
                request.answered()
            case .automatic, .touched: break
            }
            entered.resolve(true)
            guard let success = await finish.value() else { throw CancellationError() }
            if success { request.answered(); return answer }
            switch stage {
            case .question, .touchedQuestion: throw SearchFailure.interrupted
            case .approval, .touchedApproval: throw SearchFailure.approvalDropped
            default: throw SearchFailure.noAnswer
            }
        })
        defer { arrival.resolve(true); finish.resolve(true) }
        switch stage {
        case .idle: break
        case .deferred, .automatic, .question, .approval, .automaticCommand:
            Task { await list.refresh() }
            await until {
                let state = await list.state
                switch stage {
                case .deferred: return state.waiting == .deferred
                case .question: return state.waiting == .asking(World.seed.name, a.scene)
                case .approval: return state.waiting == .approval(World.seed.name, a.scene)
                default: return entered.current != nil
                }
            }
        case .touched, .command, .touchedQuestion, .touchedApproval, .writing:
            _ = await list.touch(in: a)
            _ = await entered.wait()
        case .ready, .stopped, .blocked, .warned:
            await list.refresh()
            if stage == .warned {
                var draft = try await list.editSeeds()
                draft.remove(at: 1)
                try await list.save(draft)
                _ = await list.touch(in: a)
                #expect(await list.state.stopped?.reason == .seedsChanged)
            }
        }
        let before = await list.state, count = calls.withLock { $0.count }
        let effect = stage.effects[event.rawValue]
        switch event {
        case .touch:
            let accepted = await list.touch(in: b)
            #expect((accepted == nil) == (effect == .keep))
        case .automatic: await list.refresh()
        case .save, .saveSecond:
            var draft = try await list.editSeeds()
            draft.remove(at: event == .save ? 0 : 1)
            try await list.save(draft)
            if stage == .deferred { arrival.resolve(true) }
        case .cancel: await list.cancel(before.search?.id ?? UUID())
        case .unlock: await list.reread()
        case .drop: finish.resolve(false)
        case .answer: arrival.resolve(true); finish.resolve(true)
        }
        if effect == .confirmed && event != .drop {
            #expect(await list.state.stopped == nil)
            finish.resolve(false)
        }
        if effect == .remove { finish.resolve(false) }
        if effect != .keep { await until { await list.state.phase != .loading } }
        let after = await list.state
        switch effect {
        case .keep:
            #expect(after.search == before.search)
            #expect(after.waiting == before.waiting)
            #expect(after.stopped == before.stopped)
            #expect(after.phase == before.phase)
            #expect(calls.withLock { $0.count } == count)
        case .start, .resume, .claim:
            #expect(after.phase == .ready)
            #expect(after.search?.scene == (event == .touch ? b.scene : a.scene))
            #expect((after.search?.id == before.search?.id) == (effect == .claim))
            #expect(calls.withLock { $0.count } == count + 1)
            #expect(calls.withLock { $0.last } == (effect == .resume || event == .save ? World.other.name : World.seed.name))
        case .confirmed:
            #expect(after.stopped?.reason == .confirmedWithoutList)
            #expect(after.waiting == nil)
            #expect(after.stopped?.next == (event == .save || event == .saveSecond ? nil : World.other.name))
        case .fallback:
            #expect(after.phase == .ready)
            #expect(after.search == before.search)
            #expect(calls.withLock { $0 } == [World.seed.name, World.other.name])
        case .success:
            #expect(after.phase == .ready)
            #expect(after.search?.id == before.search?.id)
        case .cancel, .remove, .interrupt, .lost, .approveLost:
            let expected: SearchFailure? = switch effect {
            case .remove: .seedsChanged
            case .interrupt: .interrupted
            case .lost: .noAnswer
            case .approveLost: .approvalDropped
            default: .cancelled
            }
            #expect(after.stopped?.reason == expected)
            #expect(after.waiting == nil)
            if effect == .remove && before.search?.origin == .touch {
                #expect(after.stopped?.next == nil)
                #expect(after.stopped?.name == (event == .save ? World.seed.name : World.other.name))
            }
            if stage == .deferred {
                arrival.resolve(true)
                #expect(calls.withLock { $0.isEmpty })
                _ = await list.touch(in: b)
                await until { await list.state.phase != .loading }
                #expect(calls.withLock { $0 } == [event == .save ? World.other.name : World.seed.name])
            }
        }
    }
}
