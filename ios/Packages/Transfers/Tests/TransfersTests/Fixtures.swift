import FileBrowser
import FileListing
import Foundation
import Synchronization
import Testing
import Transfers

func path(_ name: String) -> RemotePath { RemotePath(bytes: Array(name.utf8)) }

actor Gate {
    private var held: [CheckedContinuation<Void, Never>] = []
    private var open = false
    var count: Int { held.count }
    var isOpen: Bool { open }
    func wait() async {
        if !open { await withCheckedContinuation { held.append($0) } }
    }
    func release() {
        open = true
        for waiter in held { waiter.resume() }
        held = []
    }
}

func eventually(_ predicate: () async -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(5)
    while !(await predicate()) {
        try #require(ContinuousClock.now < end)
        await Task.yield()
    }
}

actor Listing: RemoteFiles {
    let size: UInt64?
    let ended = Gate()
    let link: String?
    init(size: UInt64?, link: String?) { self.size = size; self.link = link }
    func realpath(_ path: RemotePath) -> RemotePath { RemotePath(bytes: [47]) }
    func stat(_ path: RemotePath, follow: Bool) -> Entry {
        let alias = link != nil && path.bytes == Array("/atual".utf8)
        return Entry(name: Array(path.bytes.dropFirst()), kind: alias ? .link(target: nil, state: .unknown) : .file, size: size)
    }
    func list(_ path: RemotePath) -> [Entry] { [] }
    func readLink(_ path: RemotePath) throws(FileError) -> RemotePath { RemotePath(bytes: Array((link ?? "").utf8)) }
    private var reason = VisitEnd.cancelled
    func drop() async { reason = .dropped; await ended.release() }
    func end() async -> VisitEnd { await ended.wait(); return reason }
    func close() async { await ended.release() }
}

// FileIntent is produced only by the actual browser.
func intent(_ name: String = "foto.png", size: UInt64? = nil, prefix: [UInt8] = [], link: String? = nil) async throws -> FileIntent {
    let browser = FileBrowser(machine: 0) { _, _ in .success(Listing(size: size, link: link)) }
    await browser.send(.start)
    let entry = Entry(name: prefix + Array(name.utf8), kind: .file)
    let result = await browser.send(.open(entry, in: path("/")))
    await browser.send(.close)
    return try #require(result)
}

actor Source: TransferSource {
    var chunks: [Data]
    let error: FileError?
    let last: Gate?
    let closing: Gate?
    private(set) var closed = 0

    init(_ chunks: [Data] = [Data([1, 2])], error: FileError? = nil,
         last: Gate? = nil, closing: Gate? = nil) {
        self.chunks = chunks.reversed()
        self.error = error
        self.last = last
        self.closing = closing
    }
    func read() async throws(FileError) -> TransferBlock {
        if let chunk = chunks.popLast() { return .bytes(chunk) }
        await last?.wait()
        if let error { throw error }
        return .end
    }
    func close() async {
        closed += 1
        await last?.release()
        await closing?.wait()
    }
}

final class Disk {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var folder: URL { base.appendingPathComponent("remote-files") }
    var files: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
    init() throws { try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false) }
    deinit { try? FileManager.default.removeItem(at: base) }
    func cache() async -> TransferCache { await TransferCache(in: base, privacy: Privacy()) }
}

final class Privacy: FilePrivacy {
    let calls = Mutex<[String]>([])
    let fail: String?
    init(fail: String? = nil) { self.fail = fail }
    func protect(_ url: URL) throws {
        calls.withLock { $0.append("protect " + url.pathExtension) }
        if fail == "protect", url.pathExtension == "part" { throw POSIXError(.EACCES) }
    }
    func excludeFromBackup(_ url: URL) throws {
        calls.withLock { $0.append("exclude " + url.pathExtension) }
        if url.pathExtension == "part" {
            if fail == "exclude" { throw POSIXError(.EACCES) }
            if fail == "space" { throw POSIXError(.ENOSPC) }
            if fail == "volume" { throw CocoaError(.fileWriteOutOfSpace) }
        }
    }
}
