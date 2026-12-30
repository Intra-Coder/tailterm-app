import Foundation
import Synchronization

/// Publish the first complete ledger with its directory. Once initialized,
/// absence of the file is positive evidence of damage.
final class RegistrationFolder: MachineStore {
    struct MissingFile: Error {}
    let directory: URL?
    let protection: (any RegistrationProtection)?
    struct KeyUnavailable: Error {}
    private let pending = Mutex(false)
    private let beforeSync: @Sendable () throws -> Void

    init(directory: URL?, protection: (any RegistrationProtection)?, beforeSync: @escaping @Sendable () throws -> Void) {
        self.beforeSync = beforeSync
        self.directory = directory
        self.protection = protection
    }

    private func synchronizeIfNeeded(_ root: URL) throws {
        try pending.withLock { required in
            guard required else { return }
            do {
                try beforeSync()
                try DurableFile.synchronize(root.appendingPathComponent("registrations"), directory: true)
                try DurableFile.synchronize(root, directory: true)
                try DurableFile.finishRegistrationMove(in: root)
                required = false
            } catch { throw TrustError.published }
        }
    }

    func open(_ raw: Data) throws -> Data? {
        if let protection {
            do { return try protection.openRegistrations(raw) }
            catch { throw KeyUnavailable() }
        }
        #if os(iOS)
        throw KeyUnavailable()
        #else
        return raw
        #endif
    }

    private func root() throws -> URL {
        if let directory { return directory }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: true)
    }

    private func initialized(_ root: URL) throws -> Bool {
        try FileManager.default.contentsOfDirectory(atPath: root.path).contains("registrations")
    }

    func load() throws -> Data? {
        let root = try root()
        try synchronizeIfNeeded(root)
        guard try initialized(root) else { return nil }
        let folder = root.appendingPathComponent("registrations")
        guard try FileManager.default.contentsOfDirectory(atPath: folder.path).contains("epochs") else {
            throw MissingFile()
        }
        return try Data(contentsOf: folder.appendingPathComponent("epochs"))
    }

    func save(_ clear: Data) throws {
        do { try publish(clear) }
        catch DurableFile.Failure.published {
            pending.withLock { $0 = true }
            throw DurableFile.Failure.published
        }
    }

    private func publish(_ clear: Data) throws {
        let value: Data
        if let protection { value = try protection.sealRegistrations(clear) }
        else {
            #if os(iOS)
            throw KeyUnavailable()
            #else
            value = clear
            #endif
        }
        let root = try root()
        let folder = root.appendingPathComponent("registrations")
        let manager = FileManager.default
        if try initialized(root) {
            try DurableFile.protect(folder, directory: true)
            try DurableFile.replace(value, at: folder.appendingPathComponent("epochs")) { step, execute in
                if step == .syncDirectory { try beforeSync() }
                try execute()
            }
        } else {
            // The registration lock excludes another first publication.
            // Never infer ownership from a bare UUID in a shared directory.
            let suffix = ".registration-staging"
            for name in try manager.contentsOfDirectory(atPath: root.path)
            where name.hasSuffix(suffix) && UUID(uuidString: String(name.dropLast(suffix.count))) != nil {
                let item = root.appendingPathComponent(name)
                guard try manager.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType == .typeDirectory
                else { continue }
                try manager.removeItem(at: item)
            }
            let stage = root.appendingPathComponent(UUID().uuidString + suffix)
            try manager.createDirectory(at: stage, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: stage) }
            try DurableFile.protect(stage, directory: true)
            do { try DurableFile.replace(value, at: stage.appendingPathComponent("epochs")) }
            catch { throw DurableFile.Failure.unchanged }
            try manager.moveItem(at: stage, to: folder)
            do { try DurableFile.synchronize(root, directory: true) }
            catch { throw DurableFile.Failure.published }
        }
        try DurableFile.finishRegistrationMove(in: root)
    }

    /// The original stays in place until the last atomic ledger replacement.
    /// A failed or interrupted copy can be retried from that same original.
    func archive(_ bytes: Data?) throws {
        let manager = FileManager.default
        let folder = try root().appendingPathComponent("recovery", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        try DurableFile.protect(folder, directory: true)
        try DurableFile.synchronize(folder.deletingLastPathComponent(), directory: true)
        // A crash between moving an unreadable original and installing the
        // new ledger leaves its only copy here. A retry must retain that copy.
        let pending: String?
        do { pending = try String(contentsOf: root().appendingPathComponent("registration-move"), encoding: .utf8) }
        catch CocoaError.fileReadNoSuchFile { pending = nil }
        for name in try manager.contentsOfDirectory(atPath: folder.path) where UUID(uuidString: name) != nil {
            if bytes == nil && pending == name { continue }
            try manager.removeItem(at: folder.appendingPathComponent(name))
        }
        try DurableFile.synchronize(folder, directory: true)
        guard let bytes else { return }
        try DurableFile.replace(bytes, at: folder.appendingPathComponent(UUID().uuidString))
    }

    /// Only type, inode, size and modification time. No names or file contents.
    func identity() -> Data {
        guard let base = try? root() else { return Data([0]) }
        let folder = base.appendingPathComponent("registrations")
        let path = folder.appendingPathComponent("epochs")
        for (index, item) in [path, folder].enumerated() {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: item.path) {
                let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
                let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
                let date = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                return Data("\(index):\(inode):\(size):\(date.bitPattern)".utf8)
            }
        }
        return Data([0])
    }

    func previousFailure() throws -> Data {
        let data = try Data(contentsOf: root().appendingPathComponent("registration-read"))
        guard !data.isEmpty else { throw StorageFailure.load }
        return data
    }

    func remember(_ value: Data?) throws {
        let path = try root().appendingPathComponent("registration-read")
        if let value { try DurableFile.replace(value, at: path) }
        else {
            // Invalidate before unlink. If deletion fails or the process dies,
            // this tombstone cannot count as a previous failed observation.
            let manager = FileManager.default
            guard try manager.contentsOfDirectory(atPath: path.deletingLastPathComponent().path)
                .contains(path.lastPathComponent) else { return }
            try DurableFile.replace(Data(), at: path)
            try? manager.removeItem(at: path)
        }
    }

    func recoverUnreadable() throws {
        let base = try root()
        let manager = FileManager.default
        if try initialized(base) {
            let folder = base.appendingPathComponent("registrations")
            let original = (try? manager.contentsOfDirectory(atPath: folder.path)) != nil
                ? folder.appendingPathComponent("epochs") : folder
            try archive(nil)
            let recovery = base.appendingPathComponent("recovery")
            let copy = recovery.appendingPathComponent(UUID().uuidString)
            try DurableFile.replace(Data(copy.lastPathComponent.utf8), at: base.appendingPathComponent("registration-move"))
            let type = try manager.attributesOfItem(atPath: original.path)[.type] as? FileAttributeType
            guard type == .typeDirectory || type == .typeRegular else { throw StorageFailure.load }
            try DurableFile.protect(original, directory: type == .typeDirectory)
            try manager.moveItem(at: original, to: copy)
            try DurableFile.synchronize(recovery, directory: true)
            try DurableFile.synchronize(original.deletingLastPathComponent(), directory: true)
        }
        try save(Data("{}".utf8))
    }
}
