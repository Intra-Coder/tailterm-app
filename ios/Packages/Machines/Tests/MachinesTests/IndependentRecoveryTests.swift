import Foundation
@testable import Machines
import Synchronization
import Testing

private final class Names: RecoverableNames {
    let damage = Mutex<Data?>(Data([1]))
    let values = Memory<[String]>()
    let pending = Mutex(false)
    let blocked = Mutex(false)
    func load() throws -> [String]? {
        if blocked.withLock({ $0 }) { throw StorageFailure.load }
        if let bytes = damage.withLock({ $0 }) { throw ManualDamage(identity: bytes) }
        return try values.load()
    }
    func save(_ value: [String]) throws {
        try values.save(value)
        if pending.withLock({ $0 }) { throw DurableFile.Failure.published }
    }
    func replace(_ evidence: ManualDamage, with name: String) throws {
        guard damage.withLock({ $0.map { ManualDamage(identity: $0) } }) == evidence else { throw TrustError.stale }
        damage.withLock { $0 = nil }
        try save([name])
    }
    func synchronizeManual() throws {
        if pending.withLock({ $0 }) { throw DurableFile.Failure.published }
    }
}

private func browser(_ owner: TrustStore) -> MachineList {
    let s = Stores()
    return MachineList(stores: MachineStores(trust: owner, recent: s.recent, options: s.options, seeds: s.seeds),
                       clock: Date.init, query: { _ in nil })
}

struct IndependentRecoveryTests {
    @Test func resetQuestionRechecksBothNeighbours() async throws {
        let memory = TrustMemory()
        let names = Names()
        let owner = TrustStore(testing: memory, registrations: memory.registrations, manual: names)
        memory.fault = .authentication
        memory.draftCondition.withLock { $0 = .damaged }
        await #expect(throws: TrustError.stale) {
            try await owner.requestReset(scene: UUID()) { question in
                #expect(question.scope == .trust && question.manual == .damaged && question.drafts == .damaged)
                names.blocked.withLock { $0 = true }
                return true
            }
        }
        let consent = try await owner.requestReset(scene: UUID()) { $0.manual == .unavailableNow }
        memory.draftCondition.withLock { $0 = .unavailableNow }
        await #expect(throws: TrustError.stale) { try await owner.reset(consent) }
        #expect(memory.writes == 0)
        try await owner.reset(owner.requestReset(scene: UUID()) { $0.drafts == .unavailableNow })
        #expect(memory.writes == 1)
        #expect(names.damage.withLock { $0 } == Data([1]))
    }

    @Test func damagedManualIsEvidenceAndResetLeavesItAlone() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let names = Names()
        let memory = TrustMemory()
        let owner = TrustStore(adapter: memory, directory: root, manual: names, unlocked: { true }, hasDrafts: { false })
        #expect(await owner.recoveryStatus().problem == .damaged(.trustAndRegistrations))
        let list = browser(owner)
        await #expect(throws: TrustError.corrupt) {
            try await list.addManual("box") { _ in Issue.record("premature question"); return true }
        }
        try await owner.reset(owner.requestReset(scene: UUID()) { $0.manual == .damaged })
        #expect(names.damage.withLock { $0 } == Data([1]))
        #expect(await list.state.manualCondition == .damaged)
        try await list.addManual("box") { $0 == "box" }
        #expect(try names.load() == ["box"])
        #expect(memory.writes == 1)
    }

    @Test func secondWindowCannotReplaceFirstAnswer() async throws {
        let memory = TrustMemory()
        let names = Names()
        let owner = TrustStore(testing: memory, registrations: memory.registrations, manual: names)
        let list = browser(owner)
        await #expect(throws: TrustError.stale) {
            try await list.addManual("left") { _ in
                do { try await list.addManual("right") { _ in true } }
                catch { Issue.record("first replacement failed") }
                return true
            }
        }
        #expect(try names.load() == ["right"])
    }

    @Test func aReplacementCannotBecomeAnOrdinaryAddition() async throws {
        let memory = TrustMemory(), names = Names()
        names.damage.withLock { $0 = nil }
        try names.values.save(["left"])
        let list = browser(TrustStore(testing: memory, registrations: memory.registrations, manual: names))

        await #expect(throws: TrustError.stale) {
            try await list.addManual("right", requireReplacement: true) { _ in
                Issue.record("The readable list does not need a replacement question")
                return true
            }
        }
        #expect(try names.load() == ["left"])
    }

    @Test func manualRetryMustCompleteBarrier() async throws {
        let memory = TrustMemory()
        let names = Names()
        names.damage.withLock { $0 = nil }
        names.pending.withLock { $0 = true }
        let list = browser(TrustStore(testing: memory, registrations: memory.registrations, manual: names))
        let settled = await list.states()
        #expect(await firstWithinDeadline(settled) { $0.phase != .loading } != nil)
        let states = await list.states()
        for _ in 0..<2 {
            await #expect(throws: DurableFile.Failure.published) { try await list.addManual("box") }
        }
        // It was written, so the window shows it even before the barrier.
        #expect(await firstWithinDeadline(states) { $0.machines.map(\.name) == ["box"] } != nil)
        names.pending.withLock { $0 = false }
        try await list.addManual("box")
        #expect(try names.load() == ["box"])
    }

    @Test func publishedReplacementReachesTheWindow() async throws {
        let memory = TrustMemory()
        let names = Names()
        names.pending.withLock { $0 = true }
        let list = browser(TrustStore(testing: memory, registrations: memory.registrations, manual: names))
        let settled = await list.states()
        #expect(await firstWithinDeadline(settled) { $0.phase != .loading } != nil)
        let states = await list.states()
        await #expect(throws: (any Error).self) { try await list.addManual("box") { _ in true } }
        #expect(await firstWithinDeadline(states) { $0.machines.map(\.name) == ["box"] } != nil)
    }

    /// Nobody saw the damage, so no event asks for the list again. Rereading does, once.
    @Test func rereadAsksAgainAfterAnUnseenReset() async throws {
        let stores = Stores()
        let memory = TrustMemory()
        let owner = TrustStore(testing: memory, registrations: stores.registrations, manual: stores.manual,
                               cache: stores.cache)
        let data = MachineStores(trust: owner, recent: stores.recent, options: stores.options, seeds: stores.seeds)
        let count = Mutex(0)
        let list = MachineList(stores: data, clock: Date.init, query: { _ in
            count.withLock { $0 += 1 }
            return macAnswer
        })
        let states = await list.states()
        #expect(await firstWithinDeadline(states) { $0.phase == .ready } != nil)
        // The window stays open. A new one would search by itself.
        let window = await list.states()
        await list.reread()
        #expect(count.withLock { $0 } == 1)
        memory.fault = .authentication
        try await owner.reset(owner.requestReset(scene: UUID()) { _ in true })
        await list.reread()
        for _ in 0..<2000 where count.withLock({ $0 }) < 2 { try await Task.sleep(for: .milliseconds(1)) }
        #expect(count.withLock { $0 } == 2)
        #expect(await firstWithinDeadline(window) { $0.phase == .ready && !$0.machines.isEmpty } != nil)
        await list.reread()
        #expect(count.withLock { $0 } == 2)
    }

    /// A query may report what the owner added. It is still theirs when the query cannot be verified.
    @Test func addedMachinesStayApartFromWhatAQueryReports() async throws {
        let stores = Stores()
        try stores.manual.save(["zeta", "desk.lab.ts.net"])
        let list = stores.list(query: { _ in macAnswer })
        await list.refresh()
        let state = await list.state
        #expect(state.machines.map(\.status) == [.online, .unknown])
        #expect(state.added.map(\.name) == ["desk", "zeta"])
        #expect(state.added.allSatisfy { $0.status == .unknown && $0.tailnetAddresses.isEmpty })
    }

    /// The same Machine typed by address, by whole name and by short name: each row shows what its
    /// Options edit, also while nobody can verify what the query reported.
    @Test func anAddedRowShowsTheOptionsThatItEdits() async throws {
        let stores = Stores()
        let users = ["100.64.0.7": "address", "desk.lab.ts.net": "whole", "desk": "short"]
        try stores.manual.save(Array(users.keys))
        try stores.options.save(Dictionary(uniqueKeysWithValues: users.map { (id($0), MachineOptions(loginUser: $1)) }))
        let list = stores.list(query: { _ in macAnswer })
        await list.refresh()
        let state = await list.state
        #expect(state.added.count == 3)
        for row in state.added + state.machines {
            let machine = try #require(row.id)
            #expect(row.loginUser == users[machine.name], "\(machine.name)")
            #expect(try await list.editOptions(for: machine).loginUser == row.loginUser)
        }
    }

    /// The trust is reset exactly while the list is being read again.
    @Test func aReadingAcrossTheResetForgetsTheRows() async throws {
        let stores = Stores()
        let options = Interrupting()
        let trust = TrustStore(testing: TrustMemory(), registrations: stores.registrations, manual: stores.manual,
                               cache: stores.cache)
        let list = MachineList(stores: MachineStores(trust: trust, recent: stores.recent, options: options,
                                                     seeds: stores.seeds),
                               clock: Date.init, query: { _ in macAnswer })
        await list.refresh()
        #expect(await list.state.machines.map(\.name) == ["desk"])
        let cache = await trust.cache
        options.next.withLock { $0 = { try? cache.clear() } }
        let state = await list.state
        #expect(state.machines.isEmpty && state.source == nil)
    }
}

/// Runs something once in the middle of a reading.
private final class Interrupting: MachineStore {
    let next = Mutex<(@Sendable () -> Void)?>(nil)
    func load() -> [MachineID: MachineOptions]? {
        next.withLock { let step = $0; $0 = nil; return step }?()
        return nil
    }
    func save(_ value: [MachineID: MachineOptions]) {}
}
