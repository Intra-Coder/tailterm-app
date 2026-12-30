import Foundation
import Machines
import Testing

struct DiscoveryRecoveryTests {
    private let affected = MachineID(fullSeeds[0])!
    private let healthy = MachineID(fullSeeds[1])!

    @Test(arguments: ["confirmation", "automatic", "publication"])
    func currentWriteFailureStopsDiscovery(_ step: String) async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        if step == "automatic" { _ = try await store.ticket(healthy) }
        if step == "publication" { _ = try await store.ticket(affected) }
        let calls = Memory<[String]>()
        let list = Stores.full().list { seed in
            try calls.save((calls.load() ?? []) + [seed.name])
            let id = MachineID(seed.name)!
            let ticket = try await store.verifySeed(store.open(id), key: a, retry: !memory.failWrites) { _ in true }
            let json = status([desk: [a]])
            try await store.commit(DiscoveryCandidate(json, from: id, ticket: ticket), ticket: ticket)
            return json
        }
        memory.failWrites = true
        await list.refresh()
        let failed = await list.state
        #expect(try calls.load() == [affected.name])
        #expect(failed.phase == .failed(.trust(.writeFailed), hasCache: false))
        #expect(failed.seedIssues.map(\.cause) == [.writeFailed])
        #expect(failed.changedSeeds.isEmpty)
        memory.failWrites = false
        await list.refresh()
        #expect(await list.state.phase == .ready)
        #expect(await list.state.source?.seed == affected.name)
        #expect(await list.state.seedIssues.isEmpty)
        try await store.check(desk, a)
    }

    @Test(arguments: [true, false])
    func previousFailureSurvivesUnavailableAlternatives(cached: Bool) async throws {
        let stores = Stores.full()
        if cached { await stores.list { _ in macAnswer }.refresh() }
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket(healthy)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) {
            try await store.publish([affected: [a]], from: healthy)
        }
        let online = Memory<Bool>()
        let list = stores.list { seed in
            let id = MachineID(seed.name)!
            if id != affected, try online.load() != true { return nil }
            let ticket = try await store.ticket(id)
            let json = status([affected: [a]])
            try await store.commit(DiscoveryCandidate(json, from: id, ticket: ticket), ticket: ticket)
            return json
        }
        await list.refresh()
        let failed = await list.state
        #expect(failed.phase == .failed(.trust(.refreshRequired), hasCache: cached))
        #expect(failed.seedIssues.map(\.cause) == [.refreshRequired])
        #expect(failed.machines.map(\.name) == (cached ? ["desk"] : []))

        try online.save(true)
        await list.refresh()
        let second = await list.state
        #expect(second.phase == .failed(.trust(.writeFailed), hasCache: cached))
        #expect(second.seedIssues.map(\.name) == [affected.name, healthy.name])
        #expect(second.seedIssues.map(\.cause) == [.refreshRequired, .writeFailed])
        #expect(second.changedSeeds.isEmpty)
        #expect(second.machines == failed.machines)
        #expect(try await store.snapshot().needsRefresh == [affected])

        memory.failWrites = false
        await list.refresh()
        #expect(await list.state.phase == .ready)
        try await store.check(affected, a)
    }

    @Test func allSeedsBlockedReportPreviousWriteInOrder() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket(other)
        let ids = fullSeeds.map { MachineID($0)! }
        let rows = Dictionary(uniqueKeysWithValues: ids.map { ($0, [a]) })
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish(rows, from: other) }
        memory.failWrites = false
        let list = Stores.full().list { seed in
            _ = try await store.ticket(MachineID(seed.name)!)
            Issue.record("blocked Seed issued a ticket")
            return macAnswer
        }
        await list.refresh()
        let failed = await list.state
        #expect(failed.phase == .failed(.trust(.refreshRequired), hasCache: false))
        #expect(failed.seedIssues.map(\.name) == fullSeeds)
        #expect(failed.seedIssues.allSatisfy { $0.cause == .refreshRequired })
        #expect(failed.changedSeeds.isEmpty)
        #expect(try await store.snapshot().needsRefresh == Set(ids))
    }
}

extension DiscoveryRecoveryTests {
    @Test(arguments: [true, false])
    func successfulFallbackDoesNotAuthorizeBlockedSeed(automatic: Bool) async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([affected: [a, b]], from: other)
        if !automatic { try await store.publish([healthy: [a]], from: other) }
        let oldTicket = try await store.ticket(affected)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) {
            try await store.publish([affected: [b, c]], from: other)
        }
        memory.failWrites = false
        let list = Stores.full().list { seed in
            let id = MachineID(seed.name)!
            let ticket = try await store.ticket(id)
            let json = status(automatic ? [affected: [a, b]] : [desk: [c]])
            try await store.commit(DiscoveryCandidate(json, from: id, ticket: ticket), ticket: ticket)
            return json
        }
        await list.refresh()
        #expect(await list.state.phase == .ready)
        #expect(await list.state.source?.seed == healthy.name)
        #expect(await list.state.seedIssues.map(\.cause) == [.refreshRequired])
        #expect(try await store.snapshot().needsRefresh == [affected])
        await #expect(throws: TrustError.blocked) { try await store.check(affected, a) }
        await #expect(throws: TrustError.refreshRequired) { try await store.ticket(affected) }
        await #expect(throws: TrustError.stale) {
            try await store.requestSeedConfirmation(store.open(affected), key: a) { _ in true }
        }
        let before = try await store.snapshot()
        let answer = try await DiscoveryCandidate(status([desk: [b]]), from: affected, ticket: oldTicket)
        await #expect(throws: TrustError.stale) { try await store.commit(answer, ticket: oldTicket) }
        #expect(try await store.snapshot() == before)
    }

    @Test(arguments: ["vpn", "declined", "corrupt"])
    func previousFailureDoesNotMaskOtherCauses(_ cause: String) async throws {
        let calls = Memory<[String]>()
        let list = Stores.full().list { seed in
            try calls.save((calls.load() ?? []) + [seed.name])
            if seed.name == affected.name { throw TrustError.refreshRequired }
            if cause == "declined" { throw TrustError.declined }
            if cause == "corrupt" { throw TrustError.corrupt }
            if seed.name == healthy.name { throw TrustError.mismatch(a.display) }
            throw SeedQueryFailure.vpnOff
        }
        await list.refresh()
        let result = await list.state
        if cause == "vpn" {
            #expect(result.phase == .failed(.vpnOff(fullSeeds), hasCache: false))
            #expect(result.changedSeeds == [healthy.name])
            #expect(result.seedIssues.map(\.cause) == [.refreshRequired, .mismatch(a.display)])
            #expect(try calls.load() == fullSeeds)
        } else {
            let error: TrustError = cause == "declined" ? .declined : .corrupt
            #expect(result.phase == .failed(.trust(error), hasCache: false))
            #expect(result.seedIssues.map(\.cause) == [.refreshRequired, error])
            #expect(try calls.load() == [affected.name, healthy.name])
        }
    }
}

extension DiscoveryRecoveryTests {
    @Test(.timeLimit(.minutes(1)))
    func supersededRefreshCannotEraseNewMismatch() async {
        let gate = Gate()
        let list = Stores.full().list { seed in
            if await gate.requests == 0 { return await gate.query(seed) }
            if seed.name == affected.name { throw TrustError.mismatch(b.display) }
            return macAnswer
        }
        let older = Task { await list.refresh() }
        await gate.waitForRequest()
        await list.refresh()
        let newer = await list.state
        #expect(newer.phase == .ready)
        #expect(newer.source?.seed == healthy.name)
        #expect(newer.changedSeeds == [affected.name])
        #expect(newer.seedIssues.map(\.cause) == [.mismatch(b.display)])

        await gate.answer(macAnswer)
        await older.value
        #expect(await list.state.seedIssues == newer.seedIssues)
        #expect(await list.state.changedSeeds == [affected.name])
    }

    @Test func previousWriteWarningBelongsOnlyToItsRefresh() async throws {
        let firstAttempt = Memory<Bool>()
        try firstAttempt.save(true)
        let gate = Gate()
        let list = Stores.full().list { seed in
            if try firstAttempt.load() == true {
                if seed.name == affected.name { throw TrustError.refreshRequired }
                return macAnswer
            }
            return await gate.query(seed)
        }
        await list.refresh()
        #expect(await list.state.seedIssues.map(\.cause) == [.refreshRequired])
        try firstAttempt.save(false)
        let refresh = Task { await list.refresh() }
        await gate.waitForRequest()
        #expect(await list.state.phase == .loading)
        #expect(await list.state.seedIssues.isEmpty)
        await gate.answer(macAnswer)
        await refresh.value
        #expect(await list.state.seedIssues.isEmpty)
    }
}
