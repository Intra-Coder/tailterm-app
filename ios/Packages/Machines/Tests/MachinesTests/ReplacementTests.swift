import Foundation
@testable import Machines
import Synchronization
import Testing

private let owner = MachineOptions(loginUser: "owner")

@Suite struct ReplacementTests {
    /// What the tailnet reported for desk before and after its key changed, and whether it is the same one.
    @Test(arguments: [("n1", "n1", true), ("n1", "n2", false), ("n1", nil, false), (nil, "n1", false), (nil, nil, false)] as [(String?, String?, Bool)])
    func onlyTheSameNodeKeepsTheEpoch(_ before: String?, _ after: String?, _ keeps: Bool) async throws {
        let site = Site(), store = site.store()
        try await store.commit(answer([(desk.name, before, [a])]))
        try site.options.save([desk: owner, mac: owner])
        let old = try await store.open(desk)
        try await store.commit(answer([(desk.name, after, [b])]))
        let consent = try await store.requestReplacement(old, drafts: { id, epoch in id == desk && epoch == old.epoch }) {
            $0.keepsEpoch == keeps && $0.hasOptions && $0.hasDrafts
        }
        let writes = site.memory.writes
        try await store.replaceIdentity(consent) { _, _ in true }
        #expect(site.memory.writes == writes + 1)
        for store in [store, site.store()] {
            #expect(try await (store.open(desk).epoch == old.epoch) == keeps)
            try await store.check(desk, b)
        }
        #expect(try site.options.load() == (keeps ? [desk: owner, mac: owner] : [mac: owner]))
        // The new identity starts with the node that came with its key.
        #expect(try site.node == after.flatMap(NodeWitness.init))
        if !keeps { await #expect(throws: TrustError.stale) { try await store.origin(of: b, for: old) } }
    }

    @Test func onlyAConfirmedSeedVouchesForANode() async throws {
        let site = Site(), store = site.store()
        _ = try await store.ticket()
        try await store.commit(answer([(desk.name, "n1", [a])]), from: other)
        #expect(try site.node == nil)
        // It opens nothing either: the same node with another key is a conflict like any other.
        try await store.commit(answer([(desk.name, "n1", [b])]), from: other)
        await #expect(throws: TrustError.blocked) { try await store.check(desk, b) }
        try await store.commit(answer([(desk.name, "n1", [])]))
        #expect(try site.node == nil)
        try await store.commit(answer([(desk.name, "n1", [a])]))
        #expect(try site.node == NodeWitness("n1"))
        // Nor does it take away what a confirmed one said.
        try await store.commit(answer([(desk.name, "n9", [a])]), from: other)
        #expect(try site.node == NodeWitness("n1"))
        // A key that waits for the person says nothing about who has the present one.
        try await store.commit(answer([(desk.name, "n2", [b])]))
        #expect(try site.node == NodeWitness("n1"))
        // Two nodes for the same key: neither is evidence again in this epoch.
        try await store.commit(answer([(desk.name, "n2", [a])]))
        try await store.commit(answer([(desk.name, "n1", [a])]))
        #expect(try site.node == nil)
        #expect(try await store.standing(of: store.open(desk)).isDisputed)
        #expect(await store.roster()?.standings[desk]?.isDisputed == true)
    }

    /// The node came with a key that was never saved. Whoever is accepted later is not that node.
    @Test func aNodeIsNotKeptWithoutTheKeyItCameWith() async throws {
        let site = Site(), store = site.store()
        _ = try await store.ticket()
        site.memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.commit(answer([(desk.name, "n1", [a])])) }
        site.memory.failWrites = false
        #expect(try site.node == nil)
        let next = site.store()
        try await next.acceptIfUnpinned(b, for: next.open(desk)) { _ in true }
        let old = try await next.open(desk)
        try await next.commit(answer([(desk.name, "n1", [a])]))
        try await next.replaceIdentity(next.requestReplacement(old) { !$0.keepsEpoch })
        #expect(try await next.open(desk).epoch != old.epoch)
        // What takes evidence away does not wait for the key.
        site.memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await next.commit(answer([(desk.name, "n2", [a])])) }
        #expect(try site.node == nil)
    }

    /// Every step after the one write fails or never runs. Before it nothing changed; after it nobody
    /// sees the old epoch or the old Options, and a new process finishes.
    @Test(arguments: ["trust", "options", "ledger"])
    func interruptedReplacementIsAllBeforeOrAllAfter(_ step: String) async throws {
        let site = Site(), stores = site.stores(), store = stores.trust
        try await store.commit(answer([(desk.name, nil, [a])]))
        try site.options.save([desk: owner])
        let old = try await store.open(desk)
        try await store.commit(answer([(desk.name, nil, [b])]))
        let consent = try await store.requestReplacement(old) { _ in true }
        let list = site.list(stores, reply: Memory())
        var draft = try await list.editOptions(for: desk)
        draft.autoTmux = true
        switch step {
        case "trust": site.memory.failWrites = true
        case "options": site.options.failWrites.withLock { $0 = true }
        default: site.ledger.failWrites.withLock { $0 = true }
        }
        if step == "trust" {
            await #expect(throws: TrustError.writeFailed) { try await store.replaceIdentity(consent) }
            site.memory.failWrites = false
            for store in [store, site.store()] { #expect(try await store.open(desk).epoch == old.epoch) }
            #expect(try site.options.load() == [desk: owner])
            return
        }
        try await store.replaceIdentity(consent)
        for store in [store, site.store()] {
            await #expect(throws: TrustError.self) { try await store.open(desk) }
            #expect(await store.currentEpochs() == nil)
        }
        await #expect(throws: StorageFailure.load) { try await list.editOptions(for: desk) }
        site.options.failWrites.withLock { $0 = false }
        site.ledger.failWrites.withLock { $0 = false }
        let next = site.store()
        #expect(try await next.open(desk).epoch != old.epoch)
        #expect(try site.options.load() == [:])
        // Even when the finished replacement cannot leave the record.
        site.memory.failWrites = true
        let stale = draft
        await #expect(throws: StorageFailure.self) { try await list.save(stale) }
        // Already finished: Options chosen for the new machine survive another start.
        var chosen = try await list.editOptions(for: desk)
        chosen.loginUser = "new"
        try await list.save(chosen)
        site.memory.failWrites = false
        let epoch = try await next.open(desk).epoch
        #expect(try await site.store().open(desk).epoch == epoch)
        #expect(try site.options.load()?[desk]?.loginUserOverride == "new")
    }

    @Test(arguments: ["options", "drafts", "unknown", "node"])
    func nothingIsWrittenWhenWhatWasShownChanged(_ change: String) async throws {
        let site = Site(), store = site.store()
        try await store.commit(answer([(desk.name, "n1", [a])]))
        try await store.commit(answer([(desk.name, "n1", [b])]))
        let consent = try await store.requestReplacement(store.open(desk)) { _ in true }
        switch change {
        case "options": try site.options.save([desk: owner])
        case "node": try await store.commit(answer([(desk.name, "n2", [b])]))
        default: break
        }
        let writes = site.memory.writes
        await #expect(throws: change == "unknown" ? TrustError.unavailableNow : .stale) {
            try await store.replaceIdentity(consent) { _, _ in change == "unknown" ? nil : change == "drafts" }
        }
        #expect(site.memory.writes == writes)
        await #expect(throws: TrustError.blocked) { try await store.check(desk, b) }
    }

    @Test func resetFinishesWhatAReplacementLeft() async throws {
        let site = Site(), store = site.store()
        try await store.commit(answer([(desk.name, nil, [a])]))
        try site.options.save([desk: owner, mac: owner])
        try await store.commit(answer([(desk.name, nil, [b])]))
        let consent = try await store.requestReplacement(store.open(desk)) { _ in true }
        site.ledger.failWrites.withLock { $0 = true }
        try site.options.save([desk: owner, mac: owner])
        try await store.replaceIdentity(consent)
        site.ledger.failWrites.withLock { $0 = false }
        try site.ledger.save(Data([0]))
        try site.options.save([desk: owner, mac: owner])
        let next = site.store()
        try await next.reset(next.requestReset(scene: UUID()) { $0.scope == .trustAndRegistrations })
        #expect(try site.options.load() == [mac: owner])
    }

    /// The Options chosen after a finished replacement belong to the new machine, also for a later reset.
    @Test func optionsOfTheNewMachineSurviveAReset() async throws {
        let site = Site(), stores = site.stores(), store = stores.trust
        try await store.commit(answer([(desk.name, nil, [a])]))
        try await store.commit(answer([(desk.name, nil, [b])]))
        try await store.replaceIdentity(store.requestReplacement(store.open(desk)) { _ in true })
        let list = site.list(stores, reply: Memory())
        var draft = try await list.editOptions(for: desk)
        draft.loginUser = "new"
        try await list.save(draft)
        try site.ledger.save(Data([0]))
        let next = site.store()
        try await next.reset(next.requestReset(scene: UUID()) { $0.scope == .trustAndRegistrations })
        #expect(try site.options.load()?[desk]?.loginUserOverride == "new")
    }

    /// The replacement is on disk, but its folder is not synchronized yet.
    @Test func aReplacementStillToSynchronizeIsFinishedLater() async throws {
        let site = Site(), store = site.store()
        try await store.commit(answer([(desk.name, nil, [a])]))
        try site.options.save([desk: owner])
        let old = try await store.open(desk)
        try await store.commit(answer([(desk.name, nil, [b])]))
        let consent = try await store.requestReplacement(old) { _ in true }
        site.memory.failAfterPublish = true
        await #expect(throws: TrustError.published) { try await store.replaceIdentity(consent) }
        await #expect(throws: TrustError.self) { try await store.open(desk) }
        #expect(try site.options.load() == [desk: owner])
        site.memory.failAfterPublish = false
        #expect(try await store.open(desk).epoch != old.epoch)
        #expect(try site.options.load() == [:])
        try await store.check(desk, b)
    }

    /// Two windows, one resetting and the other with the Options open, never wait for each other.
    @Test func resetAndOptionsDoNotWaitForEachOther() async throws {
        let site = Site(), stores = site.stores(), store = stores.trust
        let list = site.list(stores, reply: Memory())
        try await store.commit(answer([(desk.name, nil, [a])]))
        site.memory.fault = .authentication
        let consent = try await store.requestReset(scene: UUID()) { _ in true }
        let reached = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        // The reset stops while it holds the registrations, and the Options begin with their own lock.
        site.memory.onRead.withLock { $0 = { reached.signal(); Thread.sleep(forTimeInterval: 0.2) } }
        Task.detached { _ = try? await store.reset(consent); done.signal() }
        Thread.detachNewThread {
            reached.wait()
            Task.detached { _ = try? await list.editOptions(for: desk); done.signal() }
        }
        let finished = await withCheckedContinuation { result in
            Thread.detachNewThread {
                let all = (0..<2).allSatisfy { _ in done.wait(timeout: .now() + 10) == .success }
                result.resume(returning: all)
            }
        }
        try #require(finished)
        guard case .present = await store.state() else { Issue.record("The reset did not finish"); return }
    }

    /// The epoch stays, the key goes, and who answers next may be another machine.
    @Test(arguments: [true, false]) func aNodeNeverOutlivesItsKey(byReset: Bool) async throws {
        let site = Site(), store = site.store()
        try site.seeds.save([other.name])
        try await store.commit(answer([(desk.name, "n1", [a])]))
        let old = try await store.open(desk)
        #expect(try await store.standing(of: old).node == NodeWitness("n1"))
        if byReset {
            site.memory.fault = .authentication
            try await store.reset(store.requestReset(scene: UUID()) { $0.scope == .trust })
        } else {
            try await store.commit(answer([(mac.name, nil, [a])]))
            // The mark is written, the key goes and the end of the epoch fails.
            site.memory.onReplace.withLock { $0 = { site.ledger.failWrites.withLock { $0 = true } } }
            await #expect(throws: TrustError.writeFailed) { try await store.remove(store.removal(of: desk)) { _, _ in } }
            site.ledger.failWrites.withLock { $0 = false }
        }
        let next = site.store(), now = try await next.open(desk)
        #expect(now.epoch == old.epoch)
        try await next.acceptIfUnpinned(c, for: now) { _ in true }
        let standing = try await next.standing(of: now)
        #expect(standing.node == nil && standing.keys == [c])
    }

    @Test func ledgerRefusesWhatItDoesNotKnow() throws {
        func open(_ json: String) -> Ledger? { (try? JSONDecoder().decode(Ledger.self, from: Data(json.utf8))).flatMap { $0.valid ? $0 : nil } }
        let one = UUID().uuidString
        #expect(open("{}") == Ledger())
        #expect(open(#"{"desk.lab.ts.net":"\#(one)"}"#) == nil)
        func entry(_ name: String, _ extra: String = "") -> String {
            #""\#(name)":{"epoch":"\#(one)","disputed":false,"reported":true\#(extra)}"#
        }
        #expect(open("{\"machines\":{\(entry("desk"))}}")?.machines["desk"]?.reported == true)
        #expect(open("{\"machines\":{\(entry("desk")),\(entry("mac"))}}") == nil)
        #expect(open("{\"machines\":{\(entry("Desk"))}}") == nil)
        #expect(open("{\"machines\":{\(entry("desk", #","node":"""#))}}") == nil)
        #expect(open(#"{"removed":["bad_name"]}"#) == nil)
    }
}
