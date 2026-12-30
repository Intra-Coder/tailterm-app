import Foundation
import Machines
import Testing

struct ProtectionTests {
    @Test(arguments: [true, false])
    func failedResetKeepsRetiredKeyBlocked(ledger: Bool) async throws {
        let bytes = Memory<Data>()
        let memory = TrustMemory()
        let store = TrustStore(storage: memory, registrations: MachineRegistrations(store: bytes))
        try await store.publish([desk: [a, b]])
        let good = try #require(try bytes.load())
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([desk: [b, c]]) }
        if ledger { try bytes.save(Data([0])) } else { memory.fault = .authentication }
        let consent = try await store.requestReset(scene: UUID()) { _ in true }
        await #expect(throws: TrustError.writeFailed) { try await store.reset(consent) }
        memory.failWrites = false
        memory.fault = nil
        try bytes.save(good)
        await #expect(throws: TrustError.blocked) { try await store.check(desk, a) }
        await #expect(throws: TrustError.refreshRequired) { try await store.ticket(desk, a) }
    }

    @Test(arguments: [true, false])
    func readmissionKeepsAutomaticRecovery(conflict: Bool) async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        _ = try await store.ticket(other)
        let id = conflict ? first : desk
        let old = try await store.open(id)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([id: [b]], from: other) }
        memory.failWrites = false
        try await store.invalidateForRemoval(old)
        let next = try await store.open(id)
        #expect(next.epoch != old.epoch)
        if conflict {
            #expect(try await store.canRecoverSeed(next, key: a) == other)
            let consent = try await store.requestSeedConfirmation(next, key: a) { $0.key == a.display }
            try await store.confirmSeed(consent)
            try await store.check(id, a)
        } else {
            try await store.publish([id: [c]], from: other)
            await #expect(throws: TrustError.blocked) { try await store.check(id, c) }
            try await store.publish([id: [b]], from: other)
            try await store.check(id, b)
        }
    }
}

extension ProtectionTests {
    @Test(arguments: DurableFile.Step.allCases)
    func durableReplacementOrdersOperationsAndReportsCommit(_ fault: DurableFile.Step) throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("record")
        try Data([1]).write(to: url)
        var operations: [DurableFile.Step] = []
        do {
            try DurableFile.replace(Data([2]), at: url) { step, operation in
                operations.append(step)
                if step == fault { throw StorageFailure.save }
                try operation()
            }
            Issue.record("fault was ignored")
        } catch {
            #expect(error == (fault == .syncDirectory ? .published : .unchanged))
        }
        let order: [DurableFile.Step] = [.write, .syncFile, .rename, .syncDirectory]
        let index = try #require(order.firstIndex(of: fault))
        #expect(operations == Array(order.prefix(through: index)))
        #expect(try Data(contentsOf: url) == Data([fault == .syncDirectory ? 2 : 1]))
    }
}

extension ProtectionTests {
    @Test(arguments: ["success", "clear", "trust"])
    func resetDefeatsCacheAndSuspendedAnswer(_ fault: String) async throws {
        let stores = Stores()
        let memory = TrustMemory()
        let trust = TrustStore(testing: memory, registrations: stores.registrations, manual: stores.manual,
                               cache: stores.cache)
        let data = MachineStores(trust: trust, recent: stores.recent, options: stores.options, seeds: stores.seeds)
        await stores.list { _ in macAnswer }.refresh()
        let gate = Gate()
        let list = MachineList(stores: data, clock: Date.init, query: { _ in macAnswer }) {
            _ = await gate.suspendFirst()
        }
        #expect(await list.state.machines.first?.name == "desk")
        let older = Task { await list.refresh() }
        await gate.waitForRequest()
        _ = try await trust.ticket()
        memory.fault = .authentication
        stores.cache.failWrites.withLock { $0 = fault == "clear" }
        memory.failWrites = fault == "trust"
        let consent = try await trust.requestReset(scene: UUID()) { $0.scope == .trust }
        if fault == "success" {
            try await trust.reset(consent)
        } else {
            await #expect(throws: TrustError.writeFailed) { try await trust.reset(consent) }
            #expect(await trust.state() == .corrupt)
            if fault == "trust" { #expect(try stores.cache.load() == nil) }
            stores.cache.failWrites.withLock { $0 = false }
            memory.failWrites = false
            try await trust.reset(trust.requestReset(scene: UUID()) { _ in true })
        }
        await gate.answer(macAnswer)
        await older.value
        #expect(await list.state.phase != .loading)
        #expect(await list.state.machines.isEmpty)
        #expect(try stores.cache.load() == nil)
        let reopened = stores.list { _ in throw SeedQueryFailure.vpnOff }
        await reopened.refresh()
        #expect(await reopened.state.phase == .failed(.vpnOff(defaultSeeds), hasCache: false))
    }
}
