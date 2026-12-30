import Foundation
import Machines
import Testing

struct RefreshTests {
    @Test func savingSeedsReturnsWhileQueryNeverAnswers() async throws {
        let stores = Stores()
        await stores.list { _ in macAnswer }.refresh()
        let started = AsyncStream<String>.makeStream()
        let saved = AsyncStream<Bool>.makeStream()
        let list = stores.list { seed in
            started.continuation.yield(seed.name)
            // No answer, even during cleanup. Only replacing the request can cancel it.
            while true { try await Task.sleep(for: .seconds(60)) }
        }
        var draft = try await list.editSeeds()
        draft.remove(at: 0)
        let saving = Task {
            try await list.save(draft)
            saved.continuation.yield(true)
        }
        #expect(await firstWithinDeadline(started.stream) == "pine")
        #expect(try stores.seeds.load() == ["pine", "elm"])
        #expect(await firstWithinDeadline(saved.stream) == true, "Saving waited for an unanswered Seed")
        saving.cancel()
        let pending = await list.state
        #expect(pending.phase == .loading)
        #expect(pending.machines.map(\.name) == ["desk"])
        #expect(pending.source?.seed == "acorn")
        try stores.seeds.save([])
        await list.refresh()
        try await saving.value
    }

    @Test func savingSeedsSupersedesAnOlderAnswer() async throws {
        let stores = Stores()
        let gate = Gate()
        let list = stores.list(query: gate.query)
        let old = Task { await list.refresh() }
        await gate.waitForRequest()
        var draft = try await list.editSeeds()
        draft.remove(at: 0)
        try await list.save(draft)
        let fresh = await firstWithinDeadline(list.states()) { $0.phase == .ready }
        #expect(fresh?.source?.seed == "pine")
        await gate.answer(emptyAnswer)
        await old.value
        #expect(await list.state == fresh)
        #expect(try stores.cache.load()?.source == fresh?.source)
        #expect(try stores.cache.load()?.machines.map(\.name) == ["desk"])
    }

    @Test func recoveredCacheAppearsWhileLoading() async throws {
        let stores = Stores()
        await stores.list { _ in macAnswer }.refresh()
        stores.cache.failReads.withLock { $0 = true }
        let gate = Gate()
        let list = stores.list(query: gate.query)
        #expect(await list.state.machines.isEmpty)
        try stores.now.save(Date(timeIntervalSince1970: 125))
        stores.cache.failReads.withLock { $0 = false }
        let updates = await list.states()
        await gate.waitForRequest()
        let loading = await firstWithinDeadline(updates)
        #expect(loading?.phase == .loading)
        #expect(loading?.machines.map(\.name) == ["desk"])
        #expect(loading?.age == .minutes(2))
        await gate.answer(emptyAnswer)
    }

    @Test func cacheRecoversDuringFailedDiscovery() async throws {
        let stores = Stores()
        await stores.list { _ in macAnswer }.refresh()
        stores.cache.failReads.withLock { $0 = true }
        let list = stores.list { _ in
            stores.cache.failReads.withLock { $0 = false }
            return nil
        }
        await list.refresh()
        let failed = await list.state
        #expect(failed.phase == .failed(.noAnswer(defaultSeeds), hasCache: true))
        #expect(failed.machines.map(\.name) == ["desk"])
        #expect(failed.source?.seed == "acorn")
    }

    @Test func olderCacheCannotReplaceUnsavedAnswer() async throws {
        let stores = Stores()
        await stores.list { _ in emptyAnswer }.refresh()
        stores.cache.failWrites.withLock { $0 = true }
        let answer = Memory<String?>()
        try answer.save(macAnswer)
        let list = stores.list { _ in try answer.load() ?? nil }
        await list.refresh()
        try answer.save(nil)
        await list.refresh()
        #expect(try stores.cache.load()?.machines.isEmpty == true)
        #expect(await list.state.machines.map(\.name) == ["desk"])
    }

    @Test func unreadableSeedsNeverUseDefaultsAndRetryReadsAgain() async throws {
        let stores = Stores()
        let calls = Memory<[String]>()
        let list = stores.list { seed in
            try calls.save((calls.load() ?? []) + [seed.name])
            return macAnswer
        }
        stores.seeds.failReads.withLock { $0 = true }
        await list.refresh()
        #expect(await list.state.phase == .failed(.seedsUnreadable, hasCache: false))
        #expect(try calls.load() == nil)
        stores.seeds.failReads.withLock { $0 = false }
        try stores.seeds.save(["desk"])
        await list.refreshIfIdle()
        #expect(try calls.load() == ["desk"])
        #expect(await list.state.phase == .ready)
        stores.seeds.failReads.withLock { $0 = true }
        await list.refresh()
        #expect(await list.state.phase == .failed(.seedsUnreadable, hasCache: true))
        #expect(await list.state.machines.map(\.name) == ["desk"])
        #expect(try calls.load() == ["desk"])
    }

    @Test func missingManualRowsDoNotImplyEmptyOrNoneOnline() async throws {
        let stores = Stores()
        stores.manual.failReads.withLock { $0 = true }
        let list = stores.list { _ in emptyAnswer }
        await list.refresh()
        let partial = await list.state
        #expect(partial.phase == .ready)
        #expect(partial.manualReadFailed)
        var browser = MachineBrowser()
        guard case let .groups(groups) = browser.content(for: partial) else {
            Issue.record("Expected unfiltered groups")
            return
        }
        #expect(groups.manualReadFailed)
        #expect(!groups.noneOnline)
        stores.manual.failReads.withLock { $0 = false }
        await list.refresh()
        #expect(await list.state.phase == .empty)
    }

    @Test func manualWarningCoexistsWithDiscoveryFailureAndClearsOnRetry() async throws {
        let stores = Stores()
        let offline = """
            {"Self":{},"Peer":{"a":{"DNSName":"desk.lab.ts.net.","OS":"linux","sshHostKeys":["a"]}}}
            """
        await stores.list { _ in offline }.refresh()
        try stores.manual.save(["lab"])
        stores.manual.failReads.withLock { $0 = true }
        let successful = stores.list { _ in offline }
        await successful.refresh()
        var browser = MachineBrowser()
        guard case let .groups(groups) = browser.content(for: await successful.state) else {
            Issue.record("Expected unfiltered groups")
            return
        }
        #expect(groups.offlineCount == 1)
        #expect(groups.manualReadFailed)
        #expect(!groups.noneOnline)
        let list = stores.list()
        await list.refresh()
        let failed = await list.state
        #expect(failed.machines.map(\.name) == ["desk"])
        #expect(failed.phase == .failed(.noAnswer(defaultSeeds), hasCache: true))
        #expect(failed.manualReadFailed)
        let updates = await list.states()
        stores.manual.failReads.withLock { $0 = false }
        await list.refreshIfIdle()
        let recovered = await firstWithinDeadline(updates) { !$0.manualReadFailed && $0.phase != .loading }
        #expect(recovered?.machines.map(\.name) == ["lab", "desk"])
        #expect(recovered?.phase == failed.phase)
    }

    @Test func queryCancellationStopsDiscovery() async throws {
        let calls = Memory<[String]>()
        let list = Stores().list { seed in
            try calls.save((calls.load() ?? []) + [seed.name])
            if seed.name == "acorn" { throw CancellationError() }
            return macAnswer
        }
        await list.refresh()
        #expect(try calls.load() == ["acorn"])
        #expect(await list.state.stopped?.reason == .cancelled)
        #expect(await list.state.source?.seed == nil)
    }

    @Test func minuteBoundaryPublishesWithoutAnotherAction() async throws {
        let stores = Stores()
        let list = stores.list { _ in macAnswer }
        await list.refresh()
        try stores.now.save(Date(timeIntervalSince1970: 59.95))
        let updates = await list.states()
        #expect(await list.state.age == .now)
        try stores.now.save(Date(timeIntervalSince1970: 60))
        let tick = await firstWithinDeadline(updates) { $0.age == .minutes(1) }
        #expect(tick?.phase == .ready)
        #expect(tick?.source?.seed == "acorn")
    }
}
