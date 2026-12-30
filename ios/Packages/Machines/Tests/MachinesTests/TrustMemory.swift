import Foundation
import Machines
import Synchronization

final class TrustMemory: TrustStorage {
    enum Fault: CaseIterable { case locked, read, missingRecord, missingMarker, lostKey, authentication, restored }
    private struct Controls {
        var fault: Fault?
        var damageRevision = Data([1])
        var orphan = false
        var failWrites = false
        var failAfterPublish = false
        var writes = 0
        var syncs = 0
        var instant = ContinuousClock.now
    }
    private let controls = Mutex(Controls())
    private let record = Mutex<Data?>(nil)
    /// Runs after each read.
    let reading = Mutex<@Sendable () -> Void>({})
    var damageRevision: Data {
        get { controls.withLock { $0.damageRevision } }
        set { controls.withLock { $0.damageRevision = newValue } }
    }

    var fault: Fault? {
        get { controls.withLock { $0.fault } }
        set { controls.withLock { $0.fault = newValue } }
    }
    var orphan: Bool {
        get { controls.withLock { $0.orphan } }
        set { controls.withLock { $0.orphan = newValue } }
    }
    var failWrites: Bool {
        get { controls.withLock { $0.failWrites } }
        set { controls.withLock { $0.failWrites = newValue } }
    }
    let draftCondition = Mutex<RecordCondition>(.intact)
    let failReread = Mutex(false)
    /// The evidence on the disk is not the one of the last read.
    let refuses = Mutex(false)
    /// Each runs in the middle of the next replacement or reading, once.
    let onReplace = Mutex<(@Sendable () -> Void)?>(nil)
    let onRead = Mutex<(@Sendable () -> Void)?>(nil)
    var failAfterPublish: Bool {
        get { controls.withLock { $0.failAfterPublish } }
        set { controls.withLock { $0.failAfterPublish = newValue } }
    }
    var writes: Int { controls.withLock { $0.writes } }
    var now: Date { Date(timeIntervalSince1970: Double(writes)) }
    var instant: ContinuousClock.Instant { controls.withLock { $0.instant } }
    func advance() { controls.withLock { $0.instant += .seconds(3600) } }

    func read() throws -> TrustContainer {
        onRead.withLock { hook in defer { hook = nil }; return hook }?()
        defer { reading.withLock { $0 }() }
        let saved = record.withLock { $0 }
        if fault == .locked || fault == .read { throw StorageFailure.load }
        return TrustContainer(
            marker: saved != nil && fault != .missingMarker,
            record: fault == .missingRecord ? .missing : fault == .authentication ? .damaged : saved.map(TrustContainer.Record.verified) ?? .missing,
            integrityKey: (saved != nil || orphan) && fault != .lostKey,
            matchesInstallation: fault != .restored, contentIdentity: damageRevision
        )
    }

    var syncs: Int { controls.withLock { $0.syncs } }
    func synchronize() throws {
        controls.withLock { $0.syncs += 1 }
        if failAfterPublish { throw StorageFailure.save }
    }
    func discardOrphan() throws {
        if failWrites { throw StorageFailure.save }
        orphan = false
    }
    func replace(_ value: Data) throws {
        if failWrites { throw StorageFailure.save }
        if refuses.withLock({ $0 }) { throw TrustError.stale }
        onReplace.withLock { hook in defer { hook = nil }; return hook }?()
        record.withLock { $0 = value }
        controls.withLock { $0.writes += 1; $0.fault = nil }
        if failAfterPublish {
            if failReread.withLock({ $0 }) { fault = .read }
            throw DurableFile.Failure.published
        }
    }
    let registrations = MachineRegistrations(store: Memory<Data>())
}

extension TrustStore {
    init(storage: TrustMemory, registrations: MachineRegistrations? = nil) {
        self.init(testing: storage, registrations: registrations ?? storage.registrations, manual: Memory<[String]>())
        _ = MachineStores(trust: self, recent: Memory(), options: Memory(), seeds: Memory())
    }

    /// Without drafts, for what does not depend on them.
    func requestReplacement(
        _ attempt: TrustAttempt, ask: @Sendable (ReplacementPrompt) async -> Bool
    ) async throws(TrustError) -> ReplacementConsent {
        try await requestReplacement(attempt, drafts: { _, _ in false }, ask: ask)
    }

    func replaceIdentity(_ consent: ReplacementConsent) async throws(TrustError) {
        try await replaceIdentity(consent) { _, _ in false }
    }
}

extension MachineRegistrations {
    convenience init(directory: URL) { self.init(directory: directory, storage: TrustMemory(), manual: Memory<[String]>(), hasDrafts: { false }) }
}

extension TrustMemory: DraftStatusProviding {
    var draftStatus: RecordCondition { draftCondition.withLock { $0 } }
}
