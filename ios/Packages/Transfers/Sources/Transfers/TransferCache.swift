import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// App adapter. Throw unless the requested attribute is in effect.
public protocol FilePrivacy: Sendable {
    func protect(_ url: URL) throws
    func excludeFromBackup(_ url: URL) throws
}

private let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

private func systemError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}

extension TransferFailure {
    init(local error: any Error) {
        let code = (error as? POSIXError)?.code
        self = code == .ENOSPC || code == .EDQUOT ? .noSpace : .download
    }
}

/// Construct once off the UI thread, before distributing the cache to any visits.
/// The trusted app cache directory must exist. Own only its fixed child.
public final class TransferCache: Sendable {
    enum Stage: String { case created, written, synced, renamed }
    let directory: URL
    private struct Cleanup {
        var pending: Set<[CChar]> = []
        var fd: Int32 = -1
        var live: Set<[CChar]> = []
        var incomplete = false
        var warning: Bool { incomplete || !pending.isEmpty }
    }
    private let cleanup = Mutex(Cleanup())
    private let notices: AsyncStream<Bool>.Continuation
    public let cleanupChanges: AsyncStream<Bool>
    public var cleanupWarning: Bool { cleanup.withLock { $0.warning } }
    private let parent: URL
    fileprivate let privacy: any FilePrivacy
    fileprivate let checkpoint: @Sendable (Stage) -> Void

    public convenience init(in parent: URL, privacy: any FilePrivacy) {
        self.init(in: parent, privacy: privacy, checkpoint: { _ in })
    }

    init(in parent: URL, privacy: any FilePrivacy, checkpoint: @escaping @Sendable (Stage) -> Void) {
        self.privacy = privacy
        self.checkpoint = checkpoint
        self.parent = parent
        directory = parent.appendingPathComponent("remote-files", isDirectory: true)
        (cleanupChanges, notices) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        cleanup.withLock { state in
            try? prepare(&state)
            notices.yield(state.warning)
        }
    }

    deinit {
        notices.finish()
        cleanup.withLock { state in
            if state.fd >= 0 { close(state.fd) }
        }
    }

    // Only the first successful setup can scan without excluding live files.
    // Retry an unavailable directory or failed protection on the next attempt.
    private func prepare(_ state: inout Cleanup) throws {
        guard state.fd < 0 else { return }
        state.incomplete = true
        guard parent.isFileURL else { throw POSIXError(.EINVAL) }
        let root = open(parent.path, directoryFlags)
        guard root >= 0 else { throw systemError() }
        defer { close(root) }
        let child = "remote-files"
        guard mkdirat(root, child, 0o700) == 0 || errno == EEXIST else { throw systemError() }
        let handle = openat(root, child, directoryFlags)
        guard handle >= 0 else { throw systemError() }
        do {
            guard fchmod(handle, 0o700) == 0 else { throw systemError() }
            Self.cleanOld(handle, &state)
            try privacy.protect(directory)
            try privacy.excludeFromBackup(directory)
            state.fd = handle
        } catch {
            close(handle)
            throw error
        }
    }

    private static func cleanOld(_ handle: Int32, _ state: inout Cleanup) {
        let scanned = scan(handle) { name in
            guard !state.live.contains(name) else { return }
            if !Self.erase(handle, name, depth: 0) { state.pending.insert(name) }
        }
        state.incomplete = !scanned
    }

    public func retryCleanup() {
        cleanup.withLock { state in
            let previous = state.warning
            defer { if previous != state.warning { notices.yield(state.warning) } }
            do { try prepare(&state) } catch { return }
            let handle = state.fd
            state.pending = state.pending.filter { !Self.erase(handle, $0, depth: 0) }
            if state.incomplete { Self.cleanOld(handle, &state) }
        }
    }

    fileprivate func create(_ name: String) throws -> Int32 {
        try cleanup.withLock { state in
            let previous = state.warning
            defer { if previous != state.warning { notices.yield(state.warning) } }
            try prepare(&state)
            let file = openat(state.fd, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard file >= 0 else { throw systemError() }
            state.live.insert(Array(name.utf8CString))
            return file
        }
    }

    fileprivate func publish(_ partial: String, as final: String) throws {
        try cleanup.withLock { state in
            guard renameat(state.fd, partial, state.fd, final) == 0 else { throw systemError() }
            state.live.remove(Array(partial.utf8CString))
            state.live.insert(Array(final.utf8CString))
        }
    }

    fileprivate func removeName(_ name: String) {
        cleanup.withLock { state in
            state.live.remove(Array(name.utf8CString))
            if unlinkat(state.fd, name, 0) == 0 || errno == ENOENT { return }
            let previous = state.warning
            state.pending.insert(Array(name.utf8CString))
            if !previous { notices.yield(true) }
        }
    }

    func remove(_ file: URL) { removeName(file.lastPathComponent) }

    // Keep directory entries as bytes, including names that cannot be
    // represented in UTF-8. Never follow a symlink, even on a retry.
    private static func scan(_ parent: Int32, _ visit: ([CChar]) -> Void) -> Bool {
        let copy = openat(parent, ".", directoryFlags)
        guard copy >= 0 else { return false }
        guard let stream = fdopendir(copy) else { close(copy); return false }
        defer { closedir(stream) }
        while true {
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 }
            withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                let name = UnsafeRawPointer(tuple).assumingMemoryBound(to: CChar.self)
                guard strcmp(name, ".") != 0, strcmp(name, "..") != 0 else { return }
                visit(Array(UnsafeBufferPointer(start: name, count: strlen(name) + 1)))
            }
        }
    }

    private static func erase(_ parent: Int32, _ name: [CChar], depth: Int) -> Bool {
        if unlinkat(parent, name, 0) == 0 || errno == ENOENT { return true }
        guard depth < 64 else { return false }
        let child = openat(parent, name, directoryFlags)
        guard child >= 0 else { return false }
        defer { close(child) }
        var clean = true
        let scanned = scan(child) { entry in
            if !erase(child, entry, depth: depth + 1) { clean = false }
        }
        return scanned && clean && unlinkat(parent, name, AT_REMOVEDIR) == 0
    }
}

/// Confined to a single producer. No external name is ever passed to openat.
final class Partial {
    private let cache: TransferCache
    private let id = UUID().uuidString
    private var file: Int32 = -1
    private var partial: String { id + ".part" }

    init(_ cache: TransferCache) { self.cache = cache }

    func create() throws {
        file = try cache.create(partial)
        cache.checkpoint(.created)
        let url = cache.directory.appendingPathComponent(partial)
        try cache.privacy.protect(url)
        try cache.privacy.excludeFromBackup(url)
    }

    func append(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = write(file, bytes.baseAddress! + offset, bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw systemError() }
                offset += n
            }
        }
        cache.checkpoint(.written)
    }

    func publish(_ suffix: String) throws -> URL {
        guard fsync(file) == 0 else { throw systemError() }
        cache.checkpoint(.synced)
        try Task.checkCancellation()
        let final = id + "." + suffix
        try cache.publish(partial, as: final)
        cache.checkpoint(.renamed)
        close(file)
        file = -1
        return cache.directory.appendingPathComponent(final)
    }

    func discard() {
        guard file >= 0 else { return }
        close(file)
        file = -1
        cache.removeName(partial)
    }
}

extension TransferCache {
    func openPDF(_ url: URL) throws -> FileHandle {
        let handle = cleanup.withLock { openat($0.fd, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) }
        guard handle >= 0 else { throw systemError() }
        return FileHandle(fileDescriptor: handle, closeOnDealloc: true)
    }
}
