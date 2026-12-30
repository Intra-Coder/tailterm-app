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
/// Never call an actor from inside the lock. The vault contains only random keys.
final class DeviceStorage: TrustStorage, Sendable {
    let root: URL
    let vault: AppleVault
    let unlocked: @Sendable () -> Bool
    /// What development builds left in the clear. It is never read, only noticed: see the contract.
    let previous: [URL]
    let checkpoint: @Sendable (DeviceCheckpoint) throws -> Void
    let operation: @Sendable (DurableFile.Step) throws -> Void
    // A cold reader must finish the directory barrier even if the previous
    // process died after rename, before its in-memory retry could run.
    private let lock = Mutex(false)

    init(root: URL, service: String, unlocked: @escaping @Sendable () -> Bool, previous: [URL] = [],
         checkpoint: @escaping @Sendable (DeviceCheckpoint) throws -> Void = { _ in },
         operation: @escaping @Sendable (DurableFile.Step) throws -> Void = { _ in }) {
        self.root = root
        vault = AppleVault(service: service)
        self.unlocked = unlocked
        self.previous = previous
        self.checkpoint = checkpoint
        self.operation = operation
    }

    func url(_ name: String) -> URL { root.appendingPathComponent(name) }

    /// The registrations expect the folder to exist. Without this, a clean device reads as a failure.
    func prepare() throws {
        guard unlocked() else { throw StorageFailure.load }
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try lock.withLock { _ in try contents() }
    }

    private func hasPrevious() throws -> Bool {
        try previous.contains { file in
            do { _ = try FileManager.default.attributesOfItem(atPath: file.path) }
            catch CocoaError.fileReadNoSuchFile { return false }
            return true
        }
    }

    private func contents() throws -> Set<String> {
        guard unlocked() else { throw StorageFailure.load }
        let manager = FileManager.default
        let parent = root.deletingLastPathComponent()
        let names = try manager.contentsOfDirectory(atPath: parent.path)
        if !names.contains(root.lastPathComponent) {
            try manager.createDirectory(at: root, withIntermediateDirectories: false)
            try DurableFile.protect(root, directory: true)
            try DurableFile.synchronize(parent, directory: true)
        }
        let attributes = try manager.attributesOfItem(atPath: root.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw StorageFailure.load }
        return Set(try manager.contentsOfDirectory(atPath: root.path))
    }

    private func write<T: Encodable>(_ value: T, _ name: String) throws {
        try DurableFile.replace(JSONEncoder().encode(value), at: url(name))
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
    }

    private func evidence() throws -> Evidence {
        let files = try contents()
        let marker = files.contains("installation") ? try Data(contentsOf: url("installation")) : nil
        let record = files.contains("trust") ? try Data(contentsOf: url("trust")) : nil
        var item = marker.flatMap { try? JSONDecoder().decode(Installation.self, from: $0) }
        let other = files.subtracting(["installation", "trust", "drafts"]).contains { !$0.hasSuffix(".staging") }
        let traces = try other || DraftFootprint.exists(in: url("drafts")) || (marker == nil && hasPrevious())
        var decision = InstallationDecision.decide(item?.phase, record: record != nil, traces: traces)
        if marker != nil && item == nil { decision = .damage }
        if decision == .initialize {
            do { try vault.remove() }
            catch { throw TrustError.orphanKey }
            let fresh = Installation(phase: .never)
            try write(fresh, "installation")
            try checkpoint(.installed)
            item = fresh
            decision = .clean
        }
        var hash = SHA256()
        for part in [marker, record] {
            hash.update(data: Data([part == nil ? 0 : 1]))
            if let part { hash.update(data: Data(SHA256.hash(data: part))) }
        }
        return Evidence(installation: item, decision: decision, record: record, identity: Data(hash.finalize()))
    }

    func read() throws -> TrustContainer {
        try lock.withLock { synchronized in
            let evidence = try evidence()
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
                try write(item, "installation")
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
            var item = evidence.installation ?? Installation(phase: .written)
            // Damage does not grant another first use. A reset repairing a
            // missing marker publishes an already-used marker before the key.
            if evidence.installation == nil { try write(item, "installation") }
            let account = "trust." + item.id.uuidString
            if item.phase == .writing && evidence.record == nil { try vault.remove(account) }
            if item.phase == .never {
                item.phase = .writing
                try write(item, "installation")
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
            try DurableFile.replace(combined, at: url("trust")) { step, execute in
                try operation(step)
                try execute()
            }
            do {
                try checkpoint(.published)
                if item.phase != .written {
                    item.phase = .written
                    try write(item, "installation")
                }
                try checkpoint(.written)
            } catch { throw DurableFile.Failure.published }
        }
    }

    private func ledger() throws -> DraftLedger {
        let files = try contents()
        if files.contains("draft-ledger") {
            return try JSONDecoder().decode(DraftLedger.self, from: Data(contentsOf: url("draft-ledger")))
        }
        guard try !DraftFootprint.exists(in: url("drafts")) else { throw StorageFailure.load }
        let fresh = DraftLedger()
        try write(fresh, "draft-ledger")
        return fresh
    }

    func drafts() throws -> DraftStore {
        let id = try lock.withLock { _ in
            if try !contents().contains("draft-ledger") {
                // Initial bootstrap must precede the UUID. Reopening an existing
                // draft ledger must not depend on reading the trust record.
                let current = try evidence()
                guard current.installation != nil else { throw StorageFailure.load }
            }
            return try ledger().installation
        }
        return try DraftStore.open(directory: url("drafts"), installation: id) { [self] in
            try lock.withLock { _ in
                let path = url("draft-ledger")
                var current = try JSONDecoder().decode(DraftLedger.self, from: Data(contentsOf: path))
                guard current.installation == id else { throw StorageFailure.load }
                try probe("draft-ledger")
                return try current.resolve(save: { try write($0, "draft-ledger") }, read: { name in
                    try provenKey(probe: { try probe("draft-ledger") }, query: { try vault.read(name) })
                }, create: vault.create)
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

    @Sendable func hasDrafts() throws -> Bool { try DraftFootprint.exists(in: url("drafts")) }

    struct Names: MachineStore {
        let storage: DeviceStorage

        func load() throws -> [String]? {
            guard let bytes = try storage.sealedNames() else { return nil }
            if PreferenceFiles.Damage.replaces(.manual, bytes) { return [] }
            guard let names = try storage.openNames(bytes) else { throw StorageFailure.load }
            return names
        }

        func save(_ value: [String]) throws {
            try PreferenceFiles.Damage.validate(.manual) { try storage.sealedNames() }
            try storage.saveLocal(value, name: "manual")
        }
    }

    /// The manual Machines as they are on the disk, to recognize the same damage later.
    func sealedNames() throws -> Data? {
        try lock.withLock { _ in
            let files = try contents()
            if files.contains("manual") { return try Data(contentsOf: url("manual")) }
            // An empty list here would hide the one that a development build saved.
            if try !files.contains("installation") && hasPrevious() { throw StorageFailure.load }
            return nil
        }
    }

    /// nil only for proved damage. A locked device or any other failure throws.
    func openNames(_ bytes: Data) throws -> [String]? {
        guard let clear = try lock.withLock({ _ in try open(bytes, name: "manual") }) else { return nil }
        return try? PreferenceFiles.names(clear, for: .manual)
    }

    struct Cache: MachineCacheStorage {
        let storage: DeviceStorage
        // The archive tells Machines apart by full name and refuses a repeated one.
        func load() throws -> MachineCache? {
            let bytes: Data? = try storage.readLocal("cache")
            return try bytes.map(MachineArchive.decode)
        }
        func save(_ value: MachineCache) throws {
            try storage.saveLocal(MachineArchive.encode(value), name: "cache")
        }
        func remove() throws {
            try storage.lock.withLock { _ in
                if try storage.contents().contains("cache") {
                    try FileManager.default.removeItem(at: storage.url("cache"))
                }
                try DurableFile.synchronize(storage.root, directory: true)
            }
        }
    }

    private func open(_ bytes: Data, name: String) throws -> Data? {
        guard let material = try key("local." + name), bytes.count >= 28 else { return nil }
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: SymmetricKey(data: material),
                                    authenticating: Data(name.utf8))
        } catch CryptoKitError.authenticationFailure { return nil }
    }

    private func readLocal<Value: Decodable & Sendable>(_ name: String) throws -> Value? {
        try lock.withLock { _ in
            guard try contents().contains(name) else { return nil }
            guard let clear = try open(Data(contentsOf: url(name)), name: name) else { throw StorageFailure.load }
            return try JSONDecoder().decode(Value.self, from: clear)
        }
    }

    private func saveLocal<Value: Encodable & Sendable>(_ value: Value, name: String) throws {
        try lock.withLock { _ in
            let current = try evidence()
            guard current.decision != .damage else { throw StorageFailure.save }
            let account = "local." + name
            let material = try key(account) ?? vault.create(account)
            let box = try AES.GCM.seal(JSONEncoder().encode(value), using: SymmetricKey(data: material),
                                       authenticating: Data(name.utf8))
            guard let bytes = box.combined else { throw StorageFailure.save }
            try DurableFile.replace(bytes, at: url(name))
        }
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
