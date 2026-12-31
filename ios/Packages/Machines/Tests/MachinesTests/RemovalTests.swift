import Foundation
@testable import Machines
import Synchronization
import Testing

private let owner = MachineOptions(loginUser: "owner")
private let nobody = answer([(mac.name, nil, [a])])
private func noDrafts(_: MachineID, _: MachineEpoch?) {}

@Suite struct RemovalTests {
    /// desk typed by its full name, then found by a search with a key that nobody confirmed there.
    private func found(_ site: Site) async throws -> (TrustStore, MachineList, Memory<String>) {
        let stores = site.stores(), reply = Memory<String>()
        try site.seeds.save([first.name])
        let list = site.list(stores, reply: reply)
        try await list.addManual(desk.name)
        try site.options.save([desk: owner])
        try reply.save(answer([(desk.name, "n1", [a])]))
        await list.refresh()
        await list.opened(desk)
        return (stores.trust, list, reply)
    }

    @Test func theManualMarkGoesAloneAndNothingElse() async throws {
        let site = Site()
        let (store, list, reply) = try await found(site)
        let epoch = try await store.open(desk).epoch
        #expect(await list.state.machines.map(\.id) == [desk])
        #expect(await list.state.machines[0].status == .online)
        let shown = try await list.removal(of: desk)
        #expect(shown.presence == .reported && shown.isManual && !shown.isAllowed)
        await #expect(throws: TrustError.stale) { try await list.remove(shown, drafts: noDrafts) }
        try reply.save(nobody)
        await list.refresh()
        try await list.removeManualMark(list.removal(of: desk))
        #expect(try site.manual.load() == [])
        #expect(await !list.state.machines.map(\.id).contains(desk))
        try reply.save(answer([(desk.name, "n1", [a])]))
        await list.refresh()
        let row = try #require(await list.state.recent.first)
        #expect(row.id == desk && row.loginUser == "owner")
        #expect(try await store.open(desk).epoch == epoch)
        try await store.check(desk, a)
        // One that no search named has nothing but the mark: that is the whole removal.
        try await list.addManual("nas")
        await #expect(throws: TrustError.stale) { try await list.removeManualMark(list.removal(of: id("nas"))) }
        #expect(try await list.removal(of: id("nas")).presence == .neverReported)
    }

    /// Only a whole answer of a confirmed Seed shows an omission.
    @Test func onlyAConfirmedWholeAnswerShowsAnOmission() async throws {
        let site = Site(), store = site.store()
        try site.seeds.save([first.name])
        _ = try await store.ticket()
        try await store.commit(answer([(desk.name, nil, [a])]), from: other)
        #expect(try await store.removal(of: desk).presence == .reported)
        try await store.commit(nobody, from: other)
        try await store.commit(answer([], more: #","BackendState":"Starting""#))
        #expect(try await store.removal(of: desk).presence == .unknown)
        try await store.commit(nobody)
        var shown = try await store.removal(of: desk)
        #expect(shown.presence == .omitted && shown.isAllowed && shown.answer?.seed == first.name)
        // A Seed that nobody confirmed neither shows an omission nor ends one, unless it brings a key.
        try await store.commit(answer([(desk.name, nil, [])]), from: other)
        #expect(try await store.removal(of: desk).presence == .omitted)
        // Then it counts, even for a row without a way to connect.
        try await store.commit(answer([(desk.name, nil, [b]), (desk.name, nil, [])]), from: other)
        shown = try await site.store().removal(of: desk)
        #expect(shown.presence == .reported)
    }

    /// Named, by whom and with what: only a key, or a row that the list still shows, says who it is.
    @Test func namedWithoutAKeyIsNotInformed() async throws {
        let bare = answer([(desk.name, nil, [])])
        func after(_ steps: [(String, MachineID)]) async throws -> Removal {
            let site = Site(), stores = site.stores()
            try site.seeds.save([first.name])
            _ = try await stores.trust.ticket()
            for (json, seed) in steps { try await stores.trust.commit(json, from: seed) }
            // Typed only now: what was said before still counts.
            try await site.list(stores, reply: Memory()).addManual(desk.name)
            return try await site.store().removal(of: desk)
        }
        func row(_ more: String) -> String { "{\"Self\":{},\"Peer\":{\"a\":{\"DNSName\":\"\(desk.name)\"\(more)}}}" }
        let own = "{\"Self\":{\"DNSName\":\"\(desk.name)\",\"OS\":\"linux\"}}"
        let cases: [([(String, MachineID)], Removal.Presence)] = [
            ([], .neverReported), ([(nobody, first)], .neverReported),
            ([(bare, first)], .withoutIdentity), ([(nobody, first), (bare, first)], .withoutIdentity),
            // Nobody confirmed this Seed: neither never named nor left out.
            ([(bare, other)], .unknown), ([(bare, other), (nobody, first)], .omitted),
            // An answer that cannot be read whole shows no omission.
            ([(bare, other), (#"{"Self":{},"Peer":[]}"#, first)], .unknown),
            ([(bare, other), (#"{"Self":{},"Peer":{"a":{"OS":"linux"}}}"#, first)], .unknown),
            ([(bare, other), (#"{"Self":{},"BackendState":5}"#, first)], .unknown),
            // A key without a row, from anybody, and since the last whole answer.
            ([(nobody, first), (row(#","sshHostKeys":["k"]"#), other)], .reported),
            ([(row(#","sshHostKeys":["k"]"#), first), (nobody, first)], .omitted),
            // Its own answer lists it without a key. Another one ends that row.
            ([(own, first)], .reported), ([(own, first), (bare, first)], .withoutIdentity), ([(own, first), (nobody, other)], .withoutIdentity),
        ]
        for (index, (steps, expected)) in cases.enumerated() {
            let shown = try await after(steps)
            #expect(shown.presence == expected, "\(index)")
            #expect(shown.isAllowed == [.neverReported, .omitted, .withoutIdentity].contains(expected), "\(index)")
        }
    }

    /// Among the three that can be removed, and to the key that cannot, with the sheet open.
    @Test func anotherPresenceIsAChange() async throws {
        let bare = answer([(desk.name, nil, [])])
        for (before, next) in [(nobody, bare), (bare, nobody), (bare, answer([(desk.name, "n1", [a])]))] {
            let site = Site()
            let (store, list, reply) = try await found(site)
            try reply.save(before)
            await list.refresh()
            let shown = try await list.removal(of: desk)
            #expect(shown.isAllowed)
            try reply.save(next)
            await list.refresh()
            await #expect(throws: TrustError.stale) { try await list.remove(shown) { _, _ in Issue.record("Erased") } }
            #expect(try site.options.load() == [desk: owner] && site.manual.load() == [desk.name])
            try await store.check(desk, a)
        }
        // Without a key it goes like one that was left out, and the next key asks.
        let site = Site()
        let (store, list, reply) = try await found(site)
        try reply.save(bare)
        await list.refresh()
        try reply.remove()
        try await list.remove(list.removal(of: desk), drafts: noDrafts)
        #expect(try site.manual.load() == [] && site.options.load() == [:])
        await #expect(throws: TrustError.declined) { try await store.check(desk, b) }
    }

    @Test func aSearchThatNamesItBeforeTheLastTouchCancels() async throws {
        let site = Site()
        let (store, list, reply) = try await found(site)
        try reply.save(nobody)
        await list.refresh()
        let shown = try await list.removal(of: desk)
        #expect(shown.isAllowed && shown.hasOptions && shown.hasIdentity)
        await list.refresh()
        #expect(try await list.removal(of: desk).states(shown))
        let erased = Mutex(false)
        try reply.save(answer([(desk.name, "n1", [a])]))
        await list.refresh()
        await #expect(throws: TrustError.stale) {
            try await list.remove(shown) { _, _ in erased.withLock { $0 = true } }
        }
        // Left out again, and now with other Options than the ones shown.
        try reply.save(nobody)
        await list.refresh()
        try site.options.save([:])
        #expect(try await list.removal(of: desk).isAllowed)
        await #expect(throws: TrustError.stale) {
            try await list.remove(shown) { _, _ in erased.withLock { $0 = true } }
        }
        try site.options.save([desk: owner])
        #expect(!erased.withLock { $0 })
        #expect(try site.options.load() == [desk: owner])
        #expect(try site.manual.load() == [desk.name])
        try await store.check(desk, a)
    }

    @Test func removalErasesAllAndAsksAgainAsFirstContact() async throws {
        let site = Site()
        let (store, list, reply) = try await found(site)
        let old = try await store.open(desk)
        try reply.save(nobody)
        await list.refresh()
        let shown = try await list.removal(of: desk)
        await #expect(throws: CancellationError.self) { try await list.remove(shown) { _, _ in throw CancellationError() } }
        #expect(try site.options.load() == [desk: owner])
        let pending = try await store.ticket()
        let late = try await DiscoveryCandidate(answer([(desk.name, nil, [b])]), from: first, ticket: pending)
        // After removal, only the explicitly ordered publications below answer.
        try reply.remove()
        try await list.remove(shown) { id, epoch in #expect(id == desk && epoch == old.epoch) }
        #expect(try site.options.load() == [:])
        #expect(try site.recent.load() == [])
        #expect(try site.manual.load() == [])
        #expect(try await store.snapshot().pins[desk] == nil)
        await #expect(throws: TrustError.stale) { try await store.commit(late, ticket: pending) }
        // Until a touch, a key from a Seed that nobody confirmed is not accepted, also in a new process.
        try await list.addManual(desk.name)
        for store in [store, site.store()] {
            try await store.commit(answer([(desk.name, nil, [b])]), from: other)
            let attempt = try await store.open(desk)
            #expect(attempt.epoch != old.epoch)
            #expect(try await store.origin(of: b, for: attempt) == nil)
            await #expect(throws: TrustError.declined) { try await store.check(desk, b) }
        }
        // Nor by becoming a Seed: that asks as well.
        await #expect(throws: TrustError.declined) { try await store.verifySeed(store.open(desk), key: b) { _ in false } }
        try await store.acceptIfUnpinned(c, for: store.open(desk)) { _ in true }
        #expect(try JSONDecoder().decode(Ledger.self, from: site.ledger.load()!).removed.isEmpty)
    }

    @Test(arguments: [true, false])
    func removalFinishesWithoutTheRecentsAndTheNameStaysOut(_ unreadable: Bool) async throws {
        let site = Site()
        let (_, list, reply) = try await found(site)
        try reply.save(nobody)
        await list.refresh()
        #expect(try site.recent.load()?.map(\.id) == [desk])
        let shown = try await list.removal(of: desk)
        try reply.remove()
        func fail(_ value: Bool) {
            if unreadable { site.recent.failReads.withLock { $0 = value } }
            else { site.recent.failWrites.withLock { $0 = value } }
        }
        fail(true)
        try await list.remove(shown, drafts: noDrafts)
        #expect(try site.options.load() == [:])
        #expect(try site.manual.load() == [])
        #expect(await !list.state.machines.map(\.id).contains(desk))
        // Added again while the file still fails, and then the file works, also in a new process.
        try await list.addManual(desk.name)
        fail(false)
        #expect(try site.recent.load()?.map(\.id) == [desk])
        let reopened = site.list(site.stores(), reply: reply)
        #expect(await reopened.state.machines.map(\.id).contains(desk))
        #expect(await reopened.state.recent.isEmpty)
        #expect(try site.recent.load() == [])
    }

    /// The removal could not write the recents, so the old entry is still in them.
    private func removedLeavingTheRecent(_ site: Site, _ list: MachineList, _ reply: Memory<String>) async throws {
        try reply.save(nobody)
        await list.refresh()
        let shown = try await list.removal(of: desk)
        try reply.remove()
        site.recent.failWrites.withLock { $0 = true }
        try await list.remove(shown, drafts: noDrafts)
        site.recent.failWrites.withLock { $0 = false }
        #expect(try site.recent.load()?.map(\.id) == [desk])
    }

    private func isMarkedRemoved(_ site: Site) throws -> Bool {
        try JSONDecoder().decode(Ledger.self, from: #require(try site.ledger.load())).removed.contains(desk.name)
    }

    private func open(_ list: MachineList) async throws {
        try await list.opened(#require(await list.state.machines.first { $0.id == desk }))
    }

    /// No key is accepted on the way, as when the login fails: the mark of the removal stays.
    @Test func aRecentWrittenAfterTheRemovalShowsAlsoInANewProcess() async throws {
        let site = Site()
        let (_, list, reply) = try await found(site)
        try await removedLeavingTheRecent(site, list, reply)
        try await list.addManual(desk.name)
        try await open(list)
        #expect(try isMarkedRemoved(site))
        #expect(await list.state.recent.map(\.id) == [desk])
        let reopened = site.list(site.stores(), reply: reply)
        #expect(await reopened.state.recent.map(\.id) == [desk])
        #expect(try site.recent.load()?.map(\.id) == [desk])
    }

    @Test func aRecentWrittenAfterTheRemovalStaysWhenTheMarkCannotBeCleared() async throws {
        let site = Site()
        let (store, list, reply) = try await found(site)
        try await removedLeavingTheRecent(site, list, reply)
        try await list.addManual(desk.name)
        try await store.acceptIfUnpinned(c, for: store.open(desk)) { _ in
            site.ledger.failWrites.withLock { $0 = true }
            return true
        }
        site.ledger.failWrites.withLock { $0 = false }
        #expect(try isMarkedRemoved(site))
        try await open(list)
        #expect(await site.list(site.stores(), reply: reply).state.recent.map(\.id) == [desk])
    }

    private func acceptAKey(_ site: Site, _ store: TrustStore) async throws {
        try await store.acceptIfUnpinned(c, for: store.open(desk)) { _ in true }
        #expect(try !isMarkedRemoved(site))
    }

    @Test func aRecentWrittenAfterTheRemovalStaysWhenTheKeyIsAccepted() async throws {
        let site = Site()
        let (store, list, reply) = try await found(site)
        try await removedLeavingTheRecent(site, list, reply)
        try await list.addManual(desk.name)
        try await open(list)
        try await acceptAKey(site, store)
        #expect(await list.state.recent.map(\.id) == [desk])
        #expect(await site.list(site.stores(), reply: reply).state.recent.map(\.id) == [desk])
        #expect(try site.recent.load()?.map(\.id) == [desk])
    }

    /// The mark goes with the key, and the old entry is still older than the removal.
    @Test func acceptingAKeyDoesNotBringTheOldRecentBack() async throws {
        let site = Site()
        let (store, list, reply) = try await found(site)
        try await removedLeavingTheRecent(site, list, reply)
        try await list.addManual(desk.name)
        try await acceptAKey(site, store)
        #expect(await list.state.recent.isEmpty)
        #expect(await site.list(site.stores(), reply: reply).state.recent.isEmpty)
        #expect(try site.recent.load() == [])
    }

    @Test(arguments: [true, false])
    func anUnreadableLedgerDoesNotBringTheOldRecentBack(_ damaged: Bool) async throws {
        let site = Site()
        let (_, list, reply) = try await found(site)
        try await removedLeavingTheRecent(site, list, reply)
        try await list.addManual(desk.name)
        let ledger = try #require(try site.ledger.load())
        if damaged { try site.ledger.save(Data("invalid".utf8)) }
        else { site.ledger.failReads.withLock { $0 = true } }
        let blind = site.list(site.stores(), reply: reply)
        #expect(await blind.state.machines.map(\.id).contains(desk))
        #expect(await blind.state.recent.isEmpty)
        // Nothing was decided about the entry while nothing could tell what it is.
        #expect(try site.recent.load()?.map(\.id) == [desk])
        if damaged { try site.ledger.save(ledger) }
        else { site.ledger.failReads.withLock { $0 = false } }
        #expect(await site.list(site.stores(), reply: reply).state.recent.isEmpty)
        #expect(try site.recent.load() == [])
    }

    /// The bytes on the disk. A name that was never removed is written as before.
    @Test func theRemovalOfARecentIsSavedWithIt() throws {
        let removal = UUID()
        #expect(try MachineArchive.encode([RecentMachine(desk)]) == JSONEncoder().encode([desk.name]))
        let saved = [RecentMachine(desk, removal: removal), RecentMachine(other)]
        #expect(try MachineArchive.recents(MachineArchive.encode(saved)) == saved)
        #expect(throws: (any Error).self) {
            try MachineArchive.recents(MachineArchive.encode([RecentMachine(desk), RecentMachine(desk, removal: removal)]))
        }
    }

    @Test func aConfirmedSeedBringsTheKeyBack() async throws {
        let site = Site()
        let (store, list, reply) = try await found(site)
        try reply.save(nobody)
        await list.refresh()
        // The refresh started by removal is the next search to answer.
        try reply.save(answer([(desk.name, nil, [b])]))
        try await list.remove(list.removal(of: desk), drafts: noDrafts)
        for await state in await list.states() where state.phase != .loading {
            try #require(state.phase == .ready)
            break
        }
        try await store.check(desk, b)
        #expect(try JSONDecoder().decode(Ledger.self, from: site.ledger.load()!).removed.isEmpty)
    }

    @Test(arguments: ["options", "ledger", "trust", "evidence", "manual"])
    func interruptedRemovalIsFinishedByRemovingAgain(_ step: String) async throws {
        let site = Site()
        let (store, list, reply) = try await found(site)
        try reply.save(nobody)
        await list.refresh()
        func fail(_ value: Bool) {
            switch step {
            case "options": site.options.failWrites.withLock { $0 = value }
            case "ledger": site.ledger.failWrites.withLock { $0 = value }
            case "trust": site.memory.failWrites = value
            case "evidence": site.memory.refuses.withLock { $0 = value }
            default: site.manual.failWrites.withLock { $0 = value }
            }
        }
        let shown = try await list.removal(of: desk), old = try await store.open(desk)
        try reply.remove()
        fail(true)
        // Never `stale`: that says that nothing was erased.
        do {
            try await list.remove(shown, drafts: noDrafts)
            Issue.record("Not interrupted")
        } catch { #expect(error as? TrustError != .stale) }
        fail(false)
        #expect(await list.state.machines.map(\.id).contains(desk))
        // The old key never serves a new epoch.
        let next = site.store(), attempt = try await next.open(desk)
        #expect(try await next.origin(of: a, for: attempt) == nil || attempt.epoch == old.epoch)
        try await list.remove(list.removal(of: desk), drafts: noDrafts)
        #expect(try site.manual.load() == [] && site.options.load() == [:])
        #expect(try await store.snapshot().pins[desk] == nil)
    }

    @Test func aSeedLeavesTheSeedsFirst() async throws {
        let site = Site(), stores = site.stores(), store = stores.trust
        let list = site.list(stores, reply: Memory())
        try site.seeds.save(["desk", other.name])
        try await list.addManual("desk")
        #expect(try await store.removal(of: id("desk")).seed == .init(names: ["desk"], isOnlySeed: false))
        #expect(try await store.removal(of: desk).seed == nil)
        // Linked: the short name in the Seeds is this Machine.
        _ = try await store.ticket(id("desk"))
        _ = try await store.ticket(other)
        try await store.confirmSeed(store.requestSeedConfirmation(store.open(other), key: a) { _ in true })
        try await store.commit(answer([(desk.name, nil, [a])]), from: other)
        try site.seeds.save(["desk"])
        try await store.commit(nobody, from: other)
        let shown = try await store.removal(of: desk)
        #expect(shown.seed == .init(names: ["desk"], isOnlySeed: true) && shown.presence == .omitted && !shown.isAllowed)
        await #expect(throws: TrustError.stale) { try await list.remove(shown, drafts: noDrafts) }
        try site.seeds.save([desk.name])
        #expect(try await store.removal(of: id("desk")).seed?.names == [desk.name])
        // Two names of the same Machine are still the only one, and both have to leave.
        try site.seeds.save(["desk", desk.name])
        #expect(try await store.removal(of: desk).seed == .init(names: ["desk", desk.name], isOnlySeed: true))
        try site.seeds.save([other.name])
        try await list.remove(store.removal(of: desk), drafts: noDrafts)
        #expect(try await store.snapshot().links.isEmpty)
    }
}
