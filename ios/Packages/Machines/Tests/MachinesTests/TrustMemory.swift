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
    var failAfterPublish: Bool {
        get { controls.withLock { $0.failAfterPublish } }
        set { controls.withLock { $0.failAfterPublish = newValue } }
    }
    var writes: Int { controls.withLock { $0.writes } }
    var now: Date { Date(timeIntervalSince1970: Double(writes)) }
    var instant: ContinuousClock.Instant { controls.withLock { $0.instant } }
    func advance() { controls.withLock { $0.instant += .seconds(3600) } }

    func read() throws -> TrustContainer {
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
        record.withLock { $0 = value }
        controls.withLock { $0.writes += 1; $0.fault = nil }
        if failAfterPublish { throw DurableFile.Failure.published }
    }
    let registrations = MachineRegistrations(store: Memory<Data>())
}

extension TrustStore {
    init(storage: TrustMemory, registrations: MachineRegistrations? = nil) {
        self.init(testing: storage, registrations: registrations ?? storage.registrations, manual: Memory<[String]>())
    }
}

extension MachineRegistrations {
    convenience init(directory: URL) { self.init(directory: directory, storage: TrustMemory(), manual: Memory<[String]>(), hasDrafts: { false }) }
}
