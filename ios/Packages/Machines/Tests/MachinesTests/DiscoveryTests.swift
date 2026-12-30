import Foundation
@testable import Machines
import Testing

struct DiscoveryTests {
    @Test func processOwnerIsSharedAcrossCompositions() async throws {
        let first = await MachineList.shared(stores: Stores().storage) { _ in macAnswer }
        let second = await MachineList.shared(stores: Stores().storage) { _ in nil }
        await first.refresh()
        #expect(await second.state.machines.first?.name == "desk")
        try await second.addManual("lab")
        #expect(await first.state.machines.map(\.name) == ["desk", "lab"])
    }

    @Test func legacyCacheOmitsSource() async throws {
        let stores = Stores()
        await stores.list { _ in macAnswer }.refresh()
        let cached = try #require(try stores.cache.load())
        try stores.cache.save(MachineCache(machines: cached.machines, source: nil))
        let list = stores.list()
        await list.refresh()
        let state = await list.state
        // The cache keeps no mark: whose the name is comes from the registrations.
        #expect(state.machines.map { row in var row = row; row.mark = nil; return row } == cached.machines)
        #expect(state.source == nil)
        #expect(state.age == nil)
        #expect(state.phase == .failed(.noAnswer(defaultSeeds), hasCache: true))
    }

    @Test func fixtureAndFallback() async throws {
        let fixture = try androidFixture()
        let calls = Memory<[String]>()
        let list = Stores().list { seed in
            try calls.save((calls.load() ?? []) + [seed.name])
            #expect(seed.loginUser == "alex")
            return seed.name == "acorn" ? "{}" : fixture
        }
        await list.refresh()
        let state = await list.state
        #expect(try calls.load() == ["acorn", "pine"])
        #expect(state.phase == .ready)
        #expect(state.source?.seed == "pine")
        #expect(state.machines.map(\.name) == [
            "acorn", "cedar", "pine", "spruce",
            "frost", "willow",
        ])
        #expect(state.machines.filter { $0.status == .online }.count == 4)
        #expect(state.machines.suffix(2).allSatisfy { $0.status == .offline })
        #expect(state.machines.first?.rowAddress == "100.65.0.1")
        #expect(state.machines.first?.loginUser == "alex")
        #expect(state.machines.last?.os == .macOS)
        #expect(state.machines.last?.loginUser == "macuser")
    }

    @Test func cacheAndAgeSurviveFailure() async throws {
        let stores = Stores()
        await stores.list { _ in macAnswer }.refresh()
        let list = stores.list { seed in
            if seed.name == "pine" { throw SeedQueryFailure.vpnOff }
            return nil
        }
        let cached = await list.state
        #expect(cached.phase == .loading)
        #expect(cached.machines.map(\.name) == ["desk"])
        #expect(cached.source?.seed == "acorn")
        #expect(cached.source?.answeredAt == Date(timeIntervalSince1970: 0))
        await list.refresh()
        let failed = await list.state
        #expect(failed.phase == .failed(.vpnOff(defaultSeeds), hasCache: true))
        #expect(failed.source == cached.source)
        #expect(failed.machines == cached.machines)
        for (elapsed, age) in [(-20, MachineSource.Age.now), (59, .now), (60, .minutes(1)),
                               (3599, .minutes(59)), (3600, .hours(1)), (86399, .hours(23)), (172801, .days(2))] {
            try stores.now.save(Date(timeIntervalSince1970: Double(elapsed)))
            #expect(await list.state.age == age)
        }
    }

    @Test func emptyAndFailureWithoutCache() async throws {
        let stores = Stores()
        stores.cache.failReads.withLock { $0 = true }
        let list = stores.list()
        await list.refresh()
        #expect(await list.state.phase == .failed(.noAnswer(defaultSeeds), hasCache: false))
        stores.cache.failReads.withLock { $0 = false }
        let empty = stores.list { _ in emptyAnswer }
        await empty.refresh()
        #expect(await empty.state.phase == .empty)
        let retry = stores.list()
        await retry.refresh()
        #expect(await retry.state.phase == .failed(.noAnswer(defaultSeeds), hasCache: true))
    }

    @Test func failedCacheWriteKeepsFreshRowsInMemory() async throws {
        let stores = Stores()
        stores.cache.failWrites.withLock { $0 = true }
        let answer = Memory<String?>()
        try answer.save(macAnswer)
        let list = stores.list { _ in try answer.load() ?? nil }
        await list.refresh()
        try answer.save(nil)
        await list.refresh()
        #expect(await list.state.phase == .failed(.noAnswer(defaultSeeds), hasCache: true))
        #expect(await list.state.machines.first?.name == "desk")
        #expect(try stores.cache.load() == nil)
    }

    @Test func latestRequestAlonePublishesAndPersists() async throws {
        let stores = Stores()
        let gate = Gate()
        let list = stores.list(query: gate.query)
        let old = Task { await list.refresh() }
        await gate.waitForRequest()
        #expect(await list.state.phase == .loading)
        try await list.addManual("lab")
        await list.refresh()
        let fresh = await list.state
        #expect(fresh.machines.map(\.name) == ["desk", "lab"])
        await gate.answer(emptyAnswer)
        await old.value
        #expect(await list.state == fresh)
        #expect(await stores.list().state.machines == fresh.machines)
    }

    @Test(.timeLimit(.minutes(1))) func twoWindowsShareOneStartupAndConcurrentEdits() async throws {
        let gate = Gate()
        let list = Stores().list(query: gate.query)
        var one = await list.states().makeAsyncIterator()
        var two = await list.states().makeAsyncIterator()
        await gate.waitForRequest()
        await list.refreshIfIdle()
        #expect(await gate.requests == 1)
        #expect(await one.next()?.phase == .loading)
        #expect(await two.next()?.phase == .loading)
        await gate.answer(macAnswer)
        let ready = await one.next()
        #expect(ready?.phase == .ready)
        #expect(await two.next() == ready)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask { try await list.addManual("box-\(index % 10)") }
            }
            try await group.waitForAll()
        }
        let edited = await one.next()
        #expect(edited?.machines.count == 11)
        #expect(await two.next() == edited)
        var late = await list.states().makeAsyncIterator()
        #expect(await late.next() == edited)
    }
}
