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

    @Test func cancellationFromTheWriteReportsTheSavedKey() async throws {
        let world = World(), tap = Tap(), ui = tap.ui
        world.transport.script.trusted = { _ in }
        let list = search(world, ui)
        let id = try #require(await list.touch(in: ui))
        await until { !ui.asked.isEmpty }
        let cancelled = Promise<Bool>()
        world.storage.writing.withLock { action in
            action = {
                Task {
                    await list.cancel(id, scene: ui.scene)
                    cancelled.resolve(true)
                }
            }
        }
        tap.answer.resolve(true)
        _ = await cancelled.wait()
        world.storage.writing.withLock { $0 = {} }
        await until { await list.state.stopped != nil }
        #expect(await world.pins(World.seed)?[FakeKey.b]?.confirmedSeed == true)
        #expect(await list.state.stopped?.reason == .confirmedWithoutList)
        #expect(await list.state.stopped?.next == World.other.name)
        #expect(world.resolver.calls.count == 1)
    }

    @Test func aTouchedLoginKeepsItsOnlyApprovalThroughTheCommand() async throws {
        let world = World(), ui = TestUI()
        let list = search(world, ui)
        world.transport.script.trusted = { $0.banner(approvalPage) }
        world.transport.script.command = { _, _ in }
        let id = try #require(await list.touch(in: ui))
        await until { !ui.approvals.isEmpty }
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
        try await world.reset()
        await list.reread()
        for await state in updates where state.machines.isEmpty {
            #expect(state.source == nil)
            #expect(state.stopped == stop)
            break
        }
        #expect(world.resolver.calls.count == 2)
    }
}

extension SeedTests {
    enum Event: Int, CaseIterable, Sendable {
        case touch, automatic, save, cancel, unlock, drop, answer
    }

    enum Effect {
        case keep, start, resume, claim, cancel, remove, interrupt, fallback, lost, approveLost, success
    }

    enum Stage: CaseIterable, Sendable {
        case idle, deferred, automatic, touched, question, approval, command, ready, stopped, blocked, warned

        // Save removes the first name. The identical save and reordering have separate tests.
        var effects: [Effect] {
            switch self {
            //               touch     automatic save        cancel    unlock  drop           answer
            case .idle:      [.start,  .start,   .start,     .keep,    .keep,  .keep,         .keep]
            case .deferred:  [.claim,  .keep,    .remove,    .cancel,  .keep,  .keep,         .success]
            case .automatic: [.keep,   .start,   .start,     .cancel,  .keep,  .fallback,     .success]
            case .touched:   [.keep,   .keep,    .keep,      .cancel,  .keep,  .fallback,     .success]
            case .question:  [.keep,   .keep,    .interrupt, .interrupt,.keep, .interrupt,    .success]
            case .approval:  [.keep,   .keep,    .remove,    .cancel,  .keep,  .approveLost,  .success]
            case .command:   [.keep,   .keep,    .keep,      .cancel,  .keep,  .lost,         .success]
            case .ready:     [.start,  .start,   .start,     .keep,    .keep,  .keep,         .keep]
            case .stopped:   [.resume, .start,   .keep,      .keep,    .keep,  .keep,         .keep]
            case .blocked:   [.resume, .keep,    .keep,      .keep,    .keep,  .keep,         .keep]
            case .warned:    [.start,  .keep,    .keep,      .keep,    .keep,  .keep,         .keep]
            }
        }
    }

    @Test(arguments: Stage.allCases, Event.allCases)
    func searchTransitions(stage: Stage, event: Event) async throws {
        let world = World(), a = TestUI(), b = TestUI()
        let arrival = Promise<Bool>(), finish = Promise<Bool>(), entered = Promise<Bool>()
        let calls = Shared<[String]>([])
        let answer = status([:], from: "seed")
        let list = search(world, a, window: {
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
            case .question: #expect(request.deliverQuestion())
            case .approval: #expect(request.requestApproval())
            case .command:
                #expect(request.requestApproval())
                request.answered()
            case .automatic, .touched: break
            }
            entered.resolve(true)
            guard let success = await finish.value() else { throw CancellationError() }
            if success { request.answered(); return answer }
            switch stage {
            case .question: throw SearchFailure.interrupted
            case .approval: throw SearchFailure.approvalDropped
            default: throw SearchFailure.noAnswer
            }
        })
        defer { arrival.resolve(true); finish.resolve(true) }
        switch stage {
        case .idle: break
        case .deferred, .automatic, .question, .approval:
            Task { await list.refresh() }
            await until {
                let state = await list.state
                switch stage {
                case .deferred: return state.waiting == .deferred
                case .question: return state.waiting == .asking(World.seed.name, a.scene)
                case .approval: return state.waiting == .approval(World.seed.name, a.scene)
                default: return calls.withLock { !$0.isEmpty }
                }
            }
        case .touched, .command:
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
        case .save:
            var draft = try await list.editSeeds()
            draft.remove(at: 0)
            try await list.save(draft)
            if stage == .deferred { arrival.resolve(true) }
        case .cancel: await list.cancel(before.search?.id ?? UUID())
        case .unlock: await list.reread()
        case .drop: finish.resolve(false)
        case .answer: arrival.resolve(true); finish.resolve(true)
        }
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
