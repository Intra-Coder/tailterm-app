import Foundation
import Machines
import Synchronization
import Testing

struct DeviceFailureTests {
    @Test func pendingRegistrationBarrierRevokesOldOpenings() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let memory = TrustMemory()
        let fail = Memory<Bool>()
        let ledger = MachineRegistrations(directory: root, storage: memory, manual: Memory<[String]>(),
                                          unlocked: { true }, beforeSync: {
            if try fail.load() == true { throw StorageFailure.save }
        }, hasDrafts: { false })
        let owner = TrustStore(storage: memory, registrations: ledger)
        let attempt = try await owner.open(first)
        let ticket = try await owner.verifySeed(attempt, key: a) { _ in true }
        let answer = try await DiscoveryCandidate(status([desk: [b]]), from: first, ticket: ticket)
        let count = memory.writes
        try fail.save(true)
        await #expect(throws: TrustError.published) { try await owner.commit(answer, ticket: ticket) }
        #expect(memory.writes == count)
        #expect(await owner.recoveryStatus().problem == .synchronizationPending)
        #expect(await owner.currentEpochs() == nil)
        try fail.save(false)
        await owner.protectedDataDidChange(retry: true)
        #expect(await owner.recoveryStatus().problem == nil)
        #expect(await owner.currentEpochs()?[desk] != nil)
        await #expect(throws: TrustError.stale) { try await owner.origin(of: a, for: attempt) }
    }

    @Test func failedReadMarkerInvalidationBlocksUse() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("registration-read")
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        let owner = TrustStore(adapter: TrustMemory(), directory: root, manual: Memory<[String]>(),
                               unlocked: { true }, hasDrafts: { false })
        #expect(await owner.recoveryStatus().problem == .unavailableNow)
        await #expect(throws: TrustError.unavailableNow) { try await owner.open(first) }
        try FileManager.default.removeItem(at: marker)
        #expect(await owner.recoveryStatus().problem == nil)
    }

    @Test func concurrentReplacementKeepsActiveStaging() throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        try DurableFile.replace(Data([1]), at: first) { step, execute in
            try execute()
            if step == .write { try DurableFile.replace(Data([2]), at: second) }
        }
        #expect(try Data(contentsOf: first) == Data([1]))
        #expect(try Data(contentsOf: second) == Data([2]))
    }

    @Test func discardedSearchRestartsInNewWindow() async throws {
        let stores = Stores()
        let memory = TrustMemory()
        let owner = TrustStore(testing: memory, registrations: stores.registrations, manual: stores.manual,
                               cache: stores.cache)
        let data = MachineStores(trust: owner, recent: stores.recent, options: stores.options, seeds: stores.seeds)
        let gate = Gate()
        let list = MachineList(stores: data, clock: Date.init, query: { _ in macAnswer }) {
            _ = await gate.suspendFirst()
        }
        let old = Task { await list.refresh() }
        await gate.waitForRequest()
        _ = try await owner.ticket()
        memory.fault = .authentication
        try await owner.reset(owner.requestReset(scene: UUID()) { _ in true })
        await gate.answer(macAnswer)
        await old.value
        #expect(await list.state.phase != .empty)
        var window = await list.states().makeAsyncIterator()
        let first = await window.next()
        #expect(first?.phase != .empty)
        if first?.phase == .loading {
            let next = await window.next()
            #expect(next?.machines.first?.name == "desk")
        } else { #expect(first?.machines.first?.name == "desk") }
    }
}

extension DeviceFailureTests {
    @Test func firstRereadFailureDoesNotStrandAutomaticConflict() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        _ = try await store.ticket(other)
        memory.failAfterPublish = true
        memory.failReread.withLock { $0 = true }
        await #expect(throws: TrustError.published) { try await store.publish([first: [b]], from: other) }
        memory.failAfterPublish = false
        memory.fault = nil
        let attempt = try await store.open(first)
        #expect(try await store.canRecoverSeed(attempt, key: a) == other)
        await #expect(throws: TrustError.blocked) { try await store.check(first, a) }
        try await store.confirmSeed(store.requestSeedConfirmation(attempt, key: a) { _ in true })
        _ = try await store.ticket()
    }

    @Test func successfulFileReadInvalidatesMarkerEvenWhenKeyIsBusy() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("registrations/epochs")
        let preserved = root.appendingPathComponent("preserved")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let memory = BusyKey()
        func open() -> TrustStore {
            TrustStore(adapter: memory, directory: root, manual: Memory<[String]>(),
                       unlocked: { true }, hasDrafts: { false })
        }
        #expect(await open().recoveryStatus().problem == .unavailableNow)
        try FileManager.default.moveItem(at: url, to: preserved)
        try Data([1]).write(to: url)
        #expect(await open().recoveryStatus().problem == .unavailableNow)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: preserved, to: url)
        #expect(await open().recoveryStatus().problem == .unavailableNow)
    }
}

private final class BusyKey: TrustStorage, RegistrationProtection {
    func openRegistrations(_ bytes: Data) throws -> Data? { throw StorageFailure.load }
    func sealRegistrations(_ bytes: Data) throws -> Data { throw StorageFailure.save }
    func read() throws -> TrustContainer { try TrustMemory().read() }
    func replace(_ data: Data) throws { throw StorageFailure.save }
    func discardOrphan() {}
}

extension DeviceFailureTests {
    @Test func registrationOnlyPublicationDoesNotReportNewName() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let memory = TrustMemory()
        let stores = Stores()
        let ledger = MachineRegistrations(directory: root, storage: memory, manual: stores.manual,
                                          beforeSync: { throw StorageFailure.save }, hasDrafts: { false })
        let owner = TrustStore(testing: memory, registrations: ledger, manual: stores.manual)
        _ = try await owner.open(first)
        let data = MachineStores(trust: owner, recent: stores.recent, options: stores.options, seeds: stores.seeds)
        let list = MachineList(stores: data, clock: Date.init, query: { _ in nil })
        await #expect(throws: StorageFailure.save) { try await list.addManual("new") }
        #expect(try stores.manual.load() == nil)
    }

    @Test func activeWindowRefreshesOnceAfterReset() async throws {
        let stores = Stores()
        let memory = TrustMemory()
        let owner = TrustStore(testing: memory, registrations: stores.registrations, manual: stores.manual,
                               cache: stores.cache)
        let data = MachineStores(trust: owner, recent: stores.recent, options: stores.options, seeds: stores.seeds)
        let gate = Gate()
        let count = Mutex(0)
        let list = MachineList(stores: data, clock: Date.init, query: { _ in
            count.withLock { $0 += 1 }
            return macAnswer
        }) { _ = await gate.suspendFirst() }
        let states = await list.states()
        await gate.waitForRequest()
        _ = try await owner.ticket()
        memory.fault = .authentication
        try await owner.reset(owner.requestReset(scene: UUID()) { _ in true })
        await gate.answer(macAnswer)
        let result = await firstWithinDeadline(states) { $0.phase != .loading }
        #expect(result?.machines.first?.name == "desk")
        #expect(count.withLock { $0 } == 2)
    }
}

@Test func firstRegistrationReapsOnlyItsReservedStage() async throws {
    let root = try recoveryFolder()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let stage = root.appendingPathComponent(UUID().uuidString + ".registration-staging")
    let unknown = root.appendingPathComponent(UUID().uuidString)
    for url in [stage, unknown] {
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        try Data([1]).write(to: url.appendingPathComponent("epochs"))
    }
    let owner = TrustStore(storage: TrustMemory(), registrations: MachineRegistrations(directory: root))
    _ = try await owner.open(first)
    #expect(!fm.fileExists(atPath: stage.path))
    #expect(fm.fileExists(atPath: unknown.path))
}
