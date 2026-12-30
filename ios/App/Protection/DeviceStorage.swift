import Foundation
import CryptoKit
import Drafts
import Machines
import Synchronization

final class LockedFlag: Sendable {
    private let current: Mutex<Bool>
    init(_ initial: Bool) { current = Mutex(initial) }
    var value: Bool {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }
}

enum DeviceCheckpoint: String, CaseIterable {
    case installed, writing, createdKey, published, written
}

/// The same lock covers installation bootstrap, trust and draft-key reservations.
/// Never call an actor from inside the lock, and wait for it only in a thread that no task shares:
/// the queues of the stores and `desk`. Whoever has it may be waiting for the disk. The vault contains only random keys.
final class DeviceStorage: TrustStorage, DraftStatusProviding, Sendable {
    let root: URL
    private let owners: DraftOwners
    let vault: AppleVault
    let unlocked: @Sendable () -> Bool
    /// What development builds left in the clear. It is never read, only noticed: see the contract.
    let previous: [URL]
    let checkpoint: @Sendable (DeviceCheckpoint) throws -> Void
    let markerOperation: @Sendable (DurableFile.Step) throws -> Void
    let operation: @Sendable (DurableFile.Step) throws -> Void
    // A cold reader must finish the directory barrier even if the previous
    // process died after rename, before its in-memory retry could run.
    private let lock = Mutex(false)
    /// The folder has its protection and is on the disk. Finding it there does not prove either.
    private let settled = Mutex(false)
    /// The files of a development build at the last reading. The owner agreed over these.
    private let compared = Mutex<Data?>(nil)
    private let desk = DiskDesk()
    let settling: @Sendable () throws -> Void

    init(root: URL, service: String, unlocked: @escaping @Sendable () -> Bool, previous: [URL] = [],
         owners: DraftOwners = .shared, checkpoint: @escaping @Sendable (DeviceCheckpoint) throws -> Void = { _ in },
         markerOperation: @escaping @Sendable (DurableFile.Step) throws -> Void = { _ in },
         settling: @escaping @Sendable () throws -> Void = {},
         operation: @escaping @Sendable (DurableFile.Step) throws -> Void = { _ in }) {
        self.root = root
        self.owners = owners
        vault = AppleVault(service: service)
        self.unlocked = unlocked
        self.previous = previous
        self.checkpoint = checkpoint
        self.markerOperation = markerOperation
        self.operation = operation
        self.settling = settling
    }

    func url(_ name: String) -> URL { root.appendingPathComponent(name) }

    /// The registrations expect the folder to exist. Without this, a clean device reads as a failure.
    func prepare() throws {
        guard unlocked() else { throw StorageFailure.load }
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try lock.withLock { _ in try contents() }
    }

    /// Which files a development build left, never what they say. Empty when there is none.
    private func previousMark() throws -> Data {
        var mark = ""
        for (index, file) in previous.enumerated() {
            guard let item = try stamp(file) else { continue }
            mark += "\(index):\(item)\n"
            // Rewriting a file changes nothing in the folder that has it.
            guard try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeDirectory
            else { continue }
            for name in try FileManager.default.subpathsOfDirectory(atPath: file.path).sorted() {
                guard let item = try stamp(file.appendingPathComponent(name)) else { throw StorageFailure.load }
                mark += "\(index):\(item):\(name)\n"
            }
        }
        return Data(mark.utf8)
    }

    /// nil when there is no such file. Any change sets the last date, and no app can set it back.
    private func stamp(_ file: URL) throws -> String? {
        var info = stat()
        guard lstat(file.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw StorageFailure.load
        }
        #if canImport(Darwin)
        let changed = info.st_ctimespec
        #else
        let changed = info.st_ctim
        #endif
        return "\(info.st_ino):\(info.st_size):\(changed.tv_sec):\(changed.tv_nsec)"
    }

    /// Such a build may run again after this one. What it leaves then is noticed too,
    /// until the owner resets the trust over exactly those files.
    private func unseenPrevious() throws -> Data? {
        let mark = try previousMark()
        guard !mark.isEmpty else { return nil }
        do { return try Data(contentsOf: url("previous")) == mark ? nil : mark }
        catch CocoaError.fileReadNoSuchFile { return mark }
    }

    private func present() throws { guard unlocked() else { throw StorageFailure.load } }

    /// The device may lock in the middle of a write. The file in use is not exchanged after that.
    private func exchange(_ check: @escaping (DurableFile.Step) throws -> Void) -> (DurableFile.Step) throws -> Void {
        { [self] step in
            try check(step)
            if step == .rename { try present() }
        }
    }

    private func swap(_ bytes: Data, at name: String) throws {
        let check = exchange { _ in }
        try DurableFile.replace(bytes, at: url(name)) { step, execute in
            try check(step)
            try execute()
        }
    }

    private func mark(_ item: Installation) throws {
        try item.write(to: url("installation"), check: exchange(markerOperation))
    }

    private func contents() throws -> Set<String> {
        try present()
        let manager = FileManager.default
        let parent = root.deletingLastPathComponent()
        let names = try manager.contentsOfDirectory(atPath: parent.path)
        let missing = !names.contains(root.lastPathComponent)
        if missing { try manager.createDirectory(at: root, withIntermediateDirectories: false) }
        let attributes = try manager.attributesOfItem(atPath: root.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw StorageFailure.load }
        try settled.withLock { done in
            guard missing || !done else { return }
            done = false
            try settling()
            try present()
            try DurableFile.protect(root, directory: true)
            try DurableFile.synchronize(parent, directory: true)
            done = true
        }
        let files = Set(try manager.contentsOfDirectory(atPath: root.path))
        try present()
        return files
    }

    private func write<T: Encodable>(_ value: T, _ name: String) throws {
        try swap(JSONEncoder().encode(value), at: name)
    }

    private func probe(_ file: String) throws {
        let marker = url(file)
        guard unlocked() else { throw StorageFailure.load }
        #if !DEBUG || !targetEnvironment(simulator)
        guard try FileManager.default.attributesOfItem(atPath: marker.path)[.protectionKey]
            as? FileProtectionType == .complete else { throw StorageFailure.load }
        #endif
        _ = try Data(contentsOf: marker)
    }

    private func key(_ name: String) throws -> Data? {
        try provenKey(probe: { try probe("installation") }, query: { try vault.read(name) })
    }

    private struct Evidence {
        let installation: Installation?
        let decision: InstallationDecision
        let record: Data?
        let identity: Data
        /// What a development build left and the owner did not see yet.
        let unseen: Data?
    }

    private func evidence() throws -> Evidence {
        let files = try contents()
        let marker = files.contains("installation") ? try Data(contentsOf: url("installation")) : nil
        let record = files.contains("trust") ? try Data(contentsOf: url("trust")) : nil
        var item = marker.flatMap { try? JSONDecoder().decode(Installation.self, from: $0) }
        let other = files.subtracting(["installation", "trust", "drafts"]).contains { !$0.hasSuffix(".staging") }
        let traces = try other || DraftFootprint.exists(in: url("drafts"))
        let unseen = try unseenPrevious()
        var decision = InstallationDecision.decide(item?.phase, record: record != nil, traces: traces || unseen != nil)
        if unseen != nil || (marker != nil && item == nil) { decision = .damage }
        if decision == .initialize {
            try present()
            do { try vault.remove() }
            catch { throw TrustError.orphanKey }
            let fresh = Installation(phase: .never)
            try mark(fresh)
            try checkpoint(.installed)
            item = fresh
            decision = .clean
        }
        var hash = SHA256()
        for part in [marker, record, unseen] {
            hash.update(data: Data([part == nil ? 0 : 1]))
            if let part { hash.update(data: Data(SHA256.hash(data: part))) }
        }
        return Evidence(installation: item, decision: decision, record: record, identity: Data(hash.finalize()),
                        unseen: unseen)
    }

    func read() throws -> TrustContainer {
        try lock.withLock { synchronized in
            let evidence = try evidence()
            compared.withLock { $0 = evidence.unseen }
            if !synchronized {
                try DurableFile.synchronize(root, directory: true)
                synchronized = true
            }
            func damaged(_ key: Bool = true) -> TrustContainer {
                TrustContainer(marker: true, record: .damaged, integrityKey: key,
                               matchesInstallation: false, contentIdentity: evidence.identity)
            }
            guard var item = evidence.installation, evidence.decision != .damage else { return damaged() }
            if evidence.decision == .clean {
                if item.phase == .writing {
                    do { try vault.remove("trust." + item.id.uuidString) }
                    catch { throw TrustError.orphanKey }
                }
                return TrustContainer(marker: false, record: .missing, integrityKey: false,
                                      matchesInstallation: true, contentIdentity: evidence.identity)
            }
            guard let bytes = evidence.record else { return damaged() }
            guard let material = try key("trust." + item.id.uuidString) else { return damaged(false) }
            guard bytes.count >= 28 else { return damaged() }
            let clear: Data
            do {
                clear = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: SymmetricKey(data: material),
                                         authenticating: Data(item.id.uuidString.utf8))
            } catch CryptoKitError.authenticationFailure { return damaged() }
            if evidence.decision == .finish {
                item.phase = .written
                try mark(item)
            }
            return TrustContainer(marker: true, record: .verified(clear), integrityKey: true,
                                  matchesInstallation: true, contentIdentity: evidence.identity)
        }
    }

    func synchronize() throws {
        try lock.withLock { _ in
            guard unlocked() else { throw StorageFailure.save }
            try operation(.syncDirectory)
            try DurableFile.synchronize(root, directory: true)
        }
    }

    func discardOrphan() throws { _ = try read() }

    func replace(_ value: Data) throws {
        try lock.withLock { _ in
            let evidence = try evidence()
            // Another file came after the last comparison. Nobody agreed to start again over it.
            guard compared.withLock({ $0 }) == evidence.unseen else { throw TrustError.stale }
            var item = evidence.installation ?? Installation(phase: .written)
            // Damage does not grant another first use. A reset repairing a
            // missing marker publishes an already-used marker before the key.
            if evidence.installation == nil { try mark(item) }
            let account = "trust." + item.id.uuidString
            if item.phase == .writing && evidence.record == nil { try vault.remove(account) }
            // Beside a trust file, this mark would accept the old identities if the write stopped here.
            if item.phase == .never && evidence.record == nil {
                item.phase = .writing
                try mark(item)
                try checkpoint(.writing)
            }
            let material: Data
            if let existing = try key(account) { material = existing }
            else {
                material = try vault.create(account)
                try checkpoint(.createdKey)
            }
            let box = try AES.GCM.seal(value, using: SymmetricKey(data: material),
                                       authenticating: Data(item.id.uuidString.utf8))
            guard let combined = box.combined else { throw StorageFailure.save }
            defer {
                Task { @MainActor in NotificationCenter.default.post(name: .deviceStorageChanged, object: nil) }
            }
            let check = exchange(operation)
            var late = false
            do {
                try DurableFile.replace(combined, at: url("trust")) { step, execute in
                    try check(step)
                    if step == .rename, try unseenPrevious() != evidence.unseen {
                        late = true
                        throw TrustError.stale
                    }
                    try execute()
                }
            } catch { throw late ? TrustError.stale : error }
            do {
                try checkpoint(.published)
                if item.phase != .written {
                    item.phase = .written
                    try mark(item)
                }
                // The owner has just agreed to start again over these files, and not over any that came later.
                if let unseen = evidence.unseen { try swap(unseen, at: "previous") }
                try checkpoint(.written)
            } catch { throw DurableFile.Failure.published }
        }
    }

    private var journal: DraftJournal { DraftJournal(root: root) }

    var draftStatus: RecordCondition {
        lock.withLock { _ in
            do {
                let files = try contents()
                guard try journal.damage() == nil else { return .damaged }
                // A good ledger says nothing about the folder of the texts, nor about each one.
                _ = try DraftFootprint.exists(in: url("drafts"))
                guard files.contains("drafts"), files.contains("draft-ledger"),
                      try FileManager.default.contentsOfDirectory(atPath: url("drafts").path)
                          .contains(where: { !$0.hasSuffix(".staging") }) else { return .intact }
                return try readsDrafts() ? .intact : .unavailableNow
            } catch { return .unavailableNow }
        }
    }

    /// Only looks: a missing key is not replaced here, and no copy is touched.
    private func readsDrafts() throws -> Bool {
        var ledger = try JSONDecoder().decode(DraftLedger.self, from: Data(contentsOf: url("draft-ledger")))
        return try DraftStore.allReadable(directory: url("drafts"), installation: ledger.installation) {
            try ledger.resolve(save: { _ in }, read: draftKey, create: { _ in
                SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            })
        }
    }

    private func draftKey(_ name: String) throws -> Data? {
        try provenKey(probe: { try probe("draft-ledger") }, query: { try vault.read(name) })
    }

    var draftChanges: AsyncStream<UUID> { owners.changes(directory: url("drafts")) }

    func separateDrafts(confirm: @Sendable () async -> Bool) async throws {
        let damage = try await desk.run {
            try lock.withLock { _ in
                _ = try contents()
                guard let damage = try journal.damage() else { throw TrustError.stale }
                return damage
            }
        }
        guard await confirm() else { throw TrustError.declined }
        try await owners.separate(directory: url("drafts"), spare: desk) { [self] in
            try lock.withLock { _ in
                _ = try contents()
                try journal.separate(damage)
                return try journal.open().installation
            }
        }
    }

    private func draftIdentity() throws -> UUID {
        try lock.withLock { _ in
            let files = try contents()
            if !files.contains("draft-ledger") && !files.contains("draft-transition") {
                if let error = try journal.damage() { throw error }
                // Bootstrap before creating a new ledger, never before reopening.
                guard try evidence().installation != nil else { throw StorageFailure.load }
            }
            return try journal.open().installation
        }
    }

    /// For a view or a task: `work` may wait for the disk, or for the lock, in the thread of the desk.
    func apart<Value: Sendable>(_ work: @Sendable () throws -> Value) async rethrows -> Value {
        try await desk.run(work)
    }

    /// Reads the disk in the thread of whoever calls: never the main one, nor one of a task. See `apart`.
    func drafts() throws -> DraftStore {
        try owners.open(directory: url("drafts"), installation: try draftIdentity()) { id in
            return try DraftStore.open(directory: url("drafts"), installation: id) { [self] in
                try lock.withLock { _ in
                    guard try !contents().contains("draft-transition") else { throw StorageFailure.load }
                    let path = url("draft-ledger")
                    var current = try JSONDecoder().decode(DraftLedger.self, from: Data(contentsOf: path))
                    guard current.installation == id else { throw StorageFailure.load }
                    try probe("draft-ledger")
                    return try current.resolve(save: { try write($0, "draft-ledger") }, read: draftKey, create: vault.create)
                }
            }
        }
    }

    func owner() -> TrustStore {
        owner(storage: self)
    }

    /// Whoever calls first, the folder, the manual Machines and the cache are the ones of this device.
    func owner(storage: any TrustStorage) -> TrustStore {
        TrustStore.shared(storage: storage, directory: root, manual: Names(storage: self),
                          cache: Cache(storage: self), unlocked: unlocked, hasDrafts: hasDrafts)
    }

    /// The same.
    @Sendable func hasDrafts() throws -> Bool {
        try lock.withLock { _ in
            _ = try contents()
            return try journal.hasTraces()
        }
    }

    var manualNames: any RecoverableNames { Names(storage: self) }

    /// The only way to read, extend or replace the added Machines.
    struct Names: RecoverableNames {
        let storage: DeviceStorage

        func load() throws -> [String]? {
            try storage.lock.withLock { _ in
                _ = try storage.contents()
                // Any list here would hide the one that a development build saved.
                if try storage.unseenPrevious() != nil { throw StorageFailure.load }
                return try ManualFile(root: storage.root).read(open: storage.openManual)
            }
        }

        func save(_ value: [String]) throws { try storage.saveLocal(value, name: "manual") }
        func synchronizeManual() throws { try storage.synchronize() }

        func replace(_ evidence: ManualDamage, with name: String) throws {
            try storage.lock.withLock { _ in
                _ = try storage.contents()
                try ManualFile(root: storage.root).replace(evidence, open: storage.openManual) {
                    try storage.writeLocal([name], name: "manual")
                }
            }
        }
    }

    private func openManual(_ bytes: Data) throws -> Data? {
        let material = try provenKey(probe: { try probe("manual") }, query: { try vault.read("local.manual") })
        guard let material else { return nil }
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: SymmetricKey(data: material),
                                    authenticating: Data("manual".utf8))
        } catch CryptoKitError.authenticationFailure { return nil }
    }

    struct Cache: MachineCacheStorage {
        let storage: DeviceStorage
        private static let invalidated = "cache-invalidated"

        // The archive tells Machines apart by full name and refuses a repeated one.
        func load() throws -> MachineCache? {
            try storage.lock.withLock { _ in
                let files = try storage.contents()
                if files.contains(Self.invalidated) {
                    // The preceding process may have stopped before confirming the marker.
                    try DurableFile.synchronize(storage.root, directory: true)
                    return nil
                }
                guard files.contains("cache") else { return nil }
                let bytes = try Data(contentsOf: storage.url("cache"))
                guard let clear = try storage.open(bytes, name: "cache") else { throw StorageFailure.load }
                return try MachineArchive.decode(JSONDecoder().decode(Data.self, from: clear))
            }
        }

        func save(_ value: MachineCache) throws {
            try storage.lock.withLock { _ in
                try storage.writeLocal(MachineArchive.encode(value), name: "cache")
                try clearInvalidation()
            }
        }

        func remove() throws {
            try storage.lock.withLock { _ in
                let files = try storage.contents()
                for name in ["cache", Self.invalidated] where files.contains(name) {
                    try storage.present()
                    try FileManager.default.removeItem(at: storage.url(name))
                }
                try DurableFile.synchronize(storage.root, directory: true)
            }
        }

        func invalidate() throws {
            try storage.lock.withLock { _ in
                _ = try storage.contents()
                try storage.swap(Data(), at: Self.invalidated)
            }
        }

        private func clearInvalidation() throws {
            guard try storage.contents().contains(Self.invalidated) else { return }
            try storage.present()
            try FileManager.default.removeItem(at: storage.url(Self.invalidated))
            try DurableFile.synchronize(storage.root, directory: true)
        }
    }

    private func open(_ bytes: Data, name: String) throws -> Data? {
        guard let material = try key("local." + name), bytes.count >= 28 else { return nil }
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: SymmetricKey(data: material),
                                    authenticating: Data(name.utf8))
        } catch CryptoKitError.authenticationFailure { return nil }
    }

    private func saveLocal<Value: Encodable & Sendable>(_ value: Value, name: String) throws {
        try lock.withLock { _ in try writeLocal(value, name: name) }
    }

    private func writeLocal<Value: Encodable>(_ value: Value, name: String) throws {
        let current = try evidence()
        guard current.decision != .damage else { throw StorageFailure.save }
        let account = "local." + name
        let material = try key(account) ?? vault.create(account)
        let box = try AES.GCM.seal(JSONEncoder().encode(value), using: SymmetricKey(data: material),
                                   authenticating: Data(name.utf8))
        guard let bytes = box.combined else { throw StorageFailure.save }
        try swap(bytes, at: name)
    }
}

extension DeviceStorage: RegistrationProtection {
    func sealRegistrations(_ bytes: Data) throws -> Data {
        try lock.withLock { _ in
            let current = try evidence()
            guard current.installation != nil, current.decision != .damage else { throw StorageFailure.save }
            let account = "local.epochs"
            let material = try key(account) ?? vault.create(account)
            let box = try AES.GCM.seal(bytes, using: SymmetricKey(data: material),
                                       authenticating: Data(account.utf8))
            guard let combined = box.combined else { throw StorageFailure.save }
            return combined
        }
    }

    func openRegistrations(_ bytes: Data) throws -> Data? {
        try lock.withLock { _ in
            let account = "local.epochs"
            // The trust marker may itself be missing. The protected epoch
            // file still proves availability without coupling the two resets.
            let proof = try contents().contains("installation") ? "installation" : "registrations/epochs"
            let material = try provenKey(probe: { try probe(proof) }, query: { try vault.read(account) })
            guard let material, bytes.count >= 28 else { return nil }
            do {
                return try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: SymmetricKey(data: material),
                                        authenticating: Data(account.utf8))
            } catch CryptoKitError.authenticationFailure { return nil }
        }
    }
}
