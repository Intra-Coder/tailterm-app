import Foundation
import Machines
import Testing

struct DeviceTrustTests {
    @Test func opaqueRoundTripPreservesAllFields() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        try await store.publish([desk: [a, b]])
        try await store.publish([mac: [c]], from: other)
        let damaged = try #require(MachineID("broken.lab.ts.net"))
        try await store.publish([desk: [c]], bad: [other, damaged])
        let snapshot = try await store.snapshot()
        #expect(snapshot.machines.count == 3)
        #expect(snapshot.source?.seed == first.name)
        #expect(snapshot.pins[mac]?[c]?.automaticSource == other)
        #expect(snapshot.pins[desk]?[b]?.publishedBy == first)
        #expect(snapshot.alerts[desk] == .replacement(first))
        #expect(snapshot.alerts[other] == .unreadable(first))
        #expect(snapshot.malformed.contains(damaged))
        #expect(snapshot.pins[first]?[a]?.confirmedSeed == true)
        #expect(snapshot.pins[first]?[a]?.touched == true)
        let reopened = TrustStore(storage: memory)
        #expect(try await reopened.snapshot() == snapshot)
        try memory.replace(Data([0]))
        #expect(await reopened.state() == .corrupt)
    }

    @Test func publishedFailureRevokesOldTicketAndConsent() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        let automatic = try await store.ticket(other)
        let answer = try await DiscoveryCandidate(status([desk: [b]]), from: other, ticket: automatic)
        let attempt = try await store.open(other)
        let consent = try await store.requestSeedConfirmation(attempt, key: a) { _ in true }
        let older = try await store.requestSeedConfirmation(attempt, key: a) { _ in true }
        memory.failAfterPublish = true
        await #expect(throws: TrustError.published) { try await store.confirmSeed(consent) }
        memory.failAfterPublish = false
        #expect(try await store.snapshot().pins[other]?[a]?.confirmedSeed == true)
        await #expect(throws: TrustError.stale) { try await store.commit(answer, ticket: automatic) }
        await #expect(throws: TrustError.stale) { try await store.confirmSeed(older) }
        await #expect(throws: TrustError.stale) { try await store.origin(of: a, for: attempt) }
        #expect(try await store.snapshot().pins[desk] == nil)
    }
}

extension DeviceTrustTests {
    @Test func postRenameResetFailureChangesVisitRevision() async throws {
        let bytes = PublishedLedger()
        let store = TrustStore(storage: TrustMemory(), registrations: MachineRegistrations(store: bytes))
        let before = await store.recoveryStatus()
        let consent = try await store.requestReset(scene: UUID()) { $0.scope == .trustAndRegistrations }
        await #expect(throws: TrustError.published) { try await store.reset(consent) }
        #expect(await store.currentEpochs() == [:])
        #expect(await store.recoveryStatus().revision != before.revision)
    }
}

private final class PublishedLedger: MachineStore {
    let bytes = Memory<Data>()
    func load() throws -> Data? { try bytes.load() ?? Data([1]) }
    func save(_ value: Data) throws {
        try bytes.save(value)
        throw DurableFile.Failure.published
    }
}

private final class ProtectedLedger: TrustStorage, RegistrationProtection {
    let unavailable = Memory<Bool>()
    private let memory = TrustMemory()
    func read() throws -> TrustContainer { try memory.read() }
    func replace(_ data: Data) throws { try memory.replace(data) }
    func discardOrphan() {}
    func sealRegistrations(_ bytes: Data) throws -> Data { Data(bytes.base64EncodedString().utf8) }
    func openRegistrations(_ bytes: Data) throws -> Data? {
        if try unavailable.load() == true { throw StorageFailure.load }
        return Data(base64Encoded: bytes)
    }
}

@Test func registrationEnvelopePreservesOpaqueDamageAndWaitsForKey() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let adapter = ProtectedLedger()
    let owner = TrustStore(adapter: adapter, directory: folder, manual: Memory<[String]>(),
                           unlocked: { true }, hasDrafts: { false })
    let attempt = try await owner.open(desk)
    let path = folder.appendingPathComponent("registrations/epochs")
    let raw = try Data(contentsOf: path)
    #expect(raw.range(of: Data(desk.name.utf8)) == nil)
    #expect(try adapter.openRegistrations(raw) != nil)
    try adapter.unavailable.save(true)
    await owner.protectedDataDidChange(retry: true)
    await owner.protectedDataDidChange(retry: true)
    #expect(await owner.recoveryStatus().problem == .unavailableNow)
    try adapter.unavailable.save(false)
    #expect(await owner.isCurrent(attempt.epoch, for: desk) == true)
    let damage = try adapter.sealRegistrations(Data([1, 2, 3]))
    try damage.write(to: path)
    let consent = try await owner.requestReset(scene: UUID()) { $0.scope == .trustAndRegistrations }
    try await owner.reset(consent)
    let copies = try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("recovery"),
                                                             includingPropertiesForKeys: nil)
    let copy = try #require(copies.first)
    #expect(try Data(contentsOf: copy) == damage)
    #expect(try adapter.openRegistrations(Data(contentsOf: path)) == Data("{}".utf8))
}
