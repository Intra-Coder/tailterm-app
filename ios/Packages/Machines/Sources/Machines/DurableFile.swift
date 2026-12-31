import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// File operations shared by the installation ledger and the app's encrypted records.
/// A process restart observes the OS cache. It cannot prove persistence across power loss.
public enum DurableFile {
    #if DEBUG && targetEnvironment(simulator)
    /// Observe the real setAttributes request without replacing file operations.
    @TaskLocal public static var protectionRequest: (@Sendable (UInt64, Bool) -> Void)?
    #endif

    public enum Failure: Error { case unchanged, published }
    public enum Step: CaseIterable, Sendable { case write, syncFile, rename, syncDirectory }

    // A later writer may reap only our abandoned temporaries. Two independent
    // stores can be writing to the installation directory at the same time.
    private static let staging = Mutex<Set<String>>([])

    private static func reserve(_ temporary: URL, in directory: URL) throws {
        try staging.withLock { active in
            let manager = FileManager.default
            for name in try manager.contentsOfDirectory(atPath: directory.path)
            where name.hasSuffix(".staging") && UUID(uuidString: String(name.dropLast(8))) != nil {
                let item = directory.appendingPathComponent(name)
                guard !active.contains(name),
                      try manager.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType == .typeRegular
                else { continue }
                try manager.removeItem(at: item)
            }
            active.insert(temporary.lastPathComponent)
        }
    }

    public static func replace(
        _ bytes: Data, at destination: URL,
        perform: (Step, () throws -> Void) throws -> Void = { _, operation in try operation() }
    ) throws(Failure) {
        let directory = destination.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(UUID().uuidString + ".staging")
        var published = false
        do {
            try reserve(temporary, in: directory)
            defer {
                staging.withLock { active in
                    if !published { try? FileManager.default.removeItem(at: temporary) }
                    active.remove(temporary.lastPathComponent)
                }
            }
            try perform(.write) {
            #if os(iOS)
                try bytes.write(to: temporary, options: [.withoutOverwriting, .completeFileProtection])
            #else
                try bytes.write(to: temporary, options: .withoutOverwriting)
            #endif
            }
            try protect(temporary, directory: false)
            try perform(.syncFile) { try synchronize(temporary, directory: false) }
            try perform(.rename) {
                guard rename(temporary.path, destination.path) == 0 else { throw Failure.unchanged }
                published = true
            }
            try perform(.syncDirectory) { try synchronize(directory, directory: true) }
        } catch { throw published ? .published : .unchanged }
    }

    public static func protect(_ url: URL, directory: Bool) throws {
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: directory ? 0o700 : 0o600], ofItemAtPath: url.path)
        #if os(iOS)
        var file = url
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try file.setResourceValues(flags)
        let requested: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try manager.setAttributes(requested, ofItemAtPath: url.path)
        file.removeAllCachedResourceValues()
        #if targetEnvironment(simulator)
        #if DEBUG
        let attributes = try manager.attributesOfItem(atPath: file.path)
        guard let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { throw Failure.unchanged }
        protectionRequest?(inode, requested[.protectionKey] as? FileProtectionType == .complete)
        #endif
        #else
        let attributes = try manager.attributesOfItem(atPath: file.path)
        guard attributes[.protectionKey] as? FileProtectionType == .complete else { throw Failure.unchanged }
        #endif
        guard try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
        else { throw Failure.unchanged }
        #endif
    }

    /// Keep the sole quarantine pointer until both the ledger entry and
    /// its parent have passed the barrier. A failed cleanup is retryable.
    package static func finishRegistrationMove(
        in root: URL, sync: (URL) throws -> Void = { try synchronize($0, directory: true) }
    ) throws(Failure) {
        let manager = FileManager.default
        do {
            guard try manager.contentsOfDirectory(atPath: root.path).contains("registration-move") else { return }
            try sync(root.appendingPathComponent("registrations"))
            try sync(root)
            try manager.removeItem(at: root.appendingPathComponent("registration-move"))
            try sync(root)
        } catch { throw .published }
    }

    public static func synchronize(_ url: URL, directory: Bool) throws {
        let descriptor = open(url.path, directory ? O_RDONLY | O_DIRECTORY : O_RDWR)
        guard descriptor >= 0 else { throw Failure.unchanged }
        defer { _ = close(descriptor) }
        #if os(iOS)
        if !directory && fcntl(descriptor, F_FULLFSYNC) == 0 { return }
        #endif
        guard fsync(descriptor) == 0 else { throw Failure.unchanged }
    }
}
