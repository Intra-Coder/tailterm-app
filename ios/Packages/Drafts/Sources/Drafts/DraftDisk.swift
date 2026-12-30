import Foundation
import Synchronization

/// Dedicated private directory, one writer (DraftStore) per installation.
/// A failed directory enumeration or file read fails the entire snapshot.
protocol DraftDisk: Sendable {
    func snapshot() throws -> [UUID: Data]
    func write(_ data: Data, id: UUID, new: Bool) throws
    func remove(_ id: UUID) throws
}

/// Prepares the folder at its first use, which is a turn of DraftStore. Whoever
/// opens the store does not wait for the disk, and a failure is tried again.
final class LateFolder: DraftDisk {
    private let root: URL
    private let folder = Mutex<DraftFolder?>(nil)

    init(_ root: URL) { self.root = root }

    private func open() throws -> DraftFolder {
        try folder.withLock { folder in
            if let folder { return folder }
            let ready = try DraftFolder(root)
            folder = ready
            return ready
        }
    }

    func snapshot() throws -> [UUID: Data] { try open().snapshot() }
    func write(_ data: Data, id: UUID, new: Bool) throws { try open().write(data, id: id, new: new) }
    func remove(_ id: UUID) throws { try open().remove(id) }
}

enum WriteStep: CaseIterable {
    case created, partial, written, synchronized, committed, durable
    var published: Bool { self == .committed || self == .durable }
}

enum SyncTarget { case file, directory }

struct DraftFolder: DraftDisk, PrivateValue {
    private let root: URL
    private let checkpoint: @Sendable (WriteStep) throws -> Void
    private let sync: @Sendable (Int32, SyncTarget) throws -> Void

    init(_ root: URL, checkpoint: @escaping @Sendable (WriteStep) throws -> Void = { _ in }) throws {
        try self.init(root, sync: DraftFolder.synchronize, checkpoint: checkpoint)
    }

    init(_ root: URL, sync: @escaping @Sendable (Int32, SyncTarget) throws -> Void,
         checkpoint: @escaping @Sendable (WriteStep) throws -> Void) throws {
        self.root = root
        self.sync = sync
        self.checkpoint = checkpoint
        do {
            let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: permissions)
            let current = try FileManager.default.attributesOfItem(atPath: root.path)
            guard current[.type] as? FileAttributeType == .typeDirectory else { throw DraftError.storage }
            try FileManager.default.setAttributes(permissions, ofItemAtPath: root.path)
            // Only unpublished staging names belong to this writer. A kill may
            // also leave a second hard link after an exclusive first commit.
            for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                where url.pathExtension == "staging" && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
                try FileManager.default.removeItem(at: url)
            }
        } catch { throw DraftError.storage }
    }

    private func file(_ id: UUID) -> URL { Self.file(id, in: root) }

    private static func file(_ id: UUID, in root: URL) -> URL {
        root.appendingPathComponent(id.uuidString).appendingPathExtension("draft")
    }

    func snapshot() throws -> [UUID: Data] { try Self.snapshot(of: root) }

    /// Only reads. Whoever writes to the folder may be in the middle of something.
    static func snapshot(of root: URL) throws -> [UUID: Data] {
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var records = [UUID: Data]()
        for url in files {
            if url.pathExtension == "staging" { continue }
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  file(id, in: root).lastPathComponent == url.lastPathComponent,
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { throw DraftError.storage }
            records[id] = try Data(contentsOf: url)
        }
        return records
    }

    func write(_ data: Data, id: UUID, new: Bool) throws {
        let staging = root.appendingPathComponent(UUID().uuidString).appendingPathExtension("staging")
        let manager = FileManager.default
        try Data().write(to: staging, options: .withoutOverwriting)
        defer { try? manager.removeItem(at: staging) }
        try checkpoint(.created)
        let handle = try FileHandle(forWritingTo: staging)
        defer { try? handle.close() }
        let split = data.count / 2
        try handle.write(contentsOf: data.prefix(split))
        try checkpoint(.partial)
        try handle.write(contentsOf: data.dropFirst(split))
        try checkpoint(.written)
        try sync(handle.fileDescriptor, .file)
        try handle.close()
        try checkpoint(.synchronized)
        if new {
            try manager.linkItem(at: staging, to: file(id))
            try manager.removeItem(at: staging)
        } else {
            guard rename(staging.path, file(id).path) == 0 else { throw DraftError.storage }
        }
        try checkpoint(.committed)
        try syncDirectory()
        try checkpoint(.durable)
    }

    func remove(_ id: UUID) throws {
        try FileManager.default.removeItem(at: file(id))
        try syncDirectory()
    }

    private func syncDirectory() throws {
        let fd = open(root.path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw DraftError.storage }
        defer { _ = close(fd) }
        try sync(fd, .directory)
    }

    static func synchronize(_ fd: Int32, _ target: SyncTarget) throws {
        #if os(iOS)
        if target == .file {
            guard fcntl(fd, F_FULLFSYNC) == 0 else { throw DraftError.storage }
            return
        }
        #endif
        guard fsync(fd) == 0 else { throw DraftError.storage }
    }
}
