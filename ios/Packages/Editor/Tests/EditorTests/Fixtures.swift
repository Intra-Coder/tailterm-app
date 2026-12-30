import Editor
import Foundation
@testable import Machines
import Synchronization
import Testing
@testable import Drafts

let path = Data("/path-SENTINEL/name-SENTINEL.txt".utf8)
let alias = Data("/link.txt".utf8)
let other = Data("/other.txt".utf8)
let secret = "text-SENTINEL"
let contentKey = Data(repeating: 9, count: 32)
let indexKey = Data(repeating: 8, count: 32)
let key = HostKeyBlob([0,0,0,11] + Array("ssh-ed25519".utf8) + [0,0,0,32] + Array(repeating: 1, count: 32))!

// These tests hold the disk in the middle of a call. The draft store has a
// thread of its own, so any number of them can run together.
struct DelayedDiskTests {}

final class Memory: DraftDisk, Sendable {
    let keys = Mutex(KeyRing(index: [1: .available(indexKey)], content: [1: .available(contentKey)],
                             activeIndex: 1, activeContent: 1))
    let records = Mutex<[UUID: Data]>([:])
    let writes = Mutex(0)
    let fail = Mutex(false)
    let refuseDelete = Mutex(false)
    let failAfterWrite = Mutex(false)
    let failAfterDelete = Mutex(false)
    let onWrite = Mutex<(@Sendable () -> Void)?>(nil)
    let onRead = Mutex<(@Sendable () -> Void)?>(nil)

    func snapshot() -> [UUID: Data] {
        let hook = onRead.withLock { action in
            defer { action = nil }
            return action
        }
        hook?()
        return records.withLock { $0 }
    }
    func write(_ data: Data, id: UUID, new: Bool) throws {
        onWrite.withLock { $0 }?()
        if fail.withLock({ $0 }) { throw DraftError.storage }
        writes.withLock { $0 += 1 }
        records.withLock { $0[id] = data }
        if failAfterWrite.withLock({ $0 }) { throw DraftError.storage }
    }
    func remove(_ id: UUID) throws {
        if refuseDelete.withLock({ $0 }) { throw DraftError.storage }
        if fail.withLock({ $0 }) { throw DraftError.storage }
        records.withLock { $0[id] = nil }
        if failAfterDelete.withLock({ $0 }) { throw DraftError.storage }
    }
}

/// One failure, consumed by whoever asks first.
final class Flag: Sendable {
    private let raised = Mutex(false)
    func set() { raised.withLock { $0 = true } }
    func take() -> Bool {
        raised.withLock { value in
            defer { value = false }
            return value
        }
    }
}

final class ClockDouble: EditorClock {
    private struct Scheduled: Sendable {
        let due: Duration
        let fire: @Sendable () async -> Void
    }
    private let time = Mutex<(Duration, [Scheduled])>((.zero, []))
    func schedule(after delay: Duration, _ action: @escaping @Sendable () async -> Void) {
        time.withLock { $0.1.append(Scheduled(due: $0.0 + delay, fire: action)) }
    }
    func advance(_ milliseconds: Int) async {
        let due = time.withLock { state in
            state.0 += .milliseconds(milliseconds)
            let now = state.0
            defer { state.1.removeAll { $0.due <= now } }
            return state.1.filter { $0.due <= now }
        }
        for item in due { await item.fire() }
    }
}

actor Gate {
    private var arrived = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var held: CheckedContinuation<Void, Never>?
    func pause() async {
        arrived = true
        waiter?.resume()
        await withCheckedContinuation { held = $0 }
    }
    func wait() async {
        if !arrived { await withCheckedContinuation { waiter = $0 } }
    }
    func resume() { held?.resume() }
    // A refused operation returns without touching the gated reader.
    func returned() {
        arrived = true
        waiter?.resume()
        waiter = nil
    }
}

actor MachineDouble: TextReader, EditorSaver {
    let store: DraftStore
    var reads: [Data] = []
    var saves: [SaveRequest] = []
    var blocks = 0
    var content = Data("original\n".utf8)
    var size: UInt64?
    var readError: ReadFailure?
    var saveError: SaveFailure?
    var readGate: Gate?
    var saveGate: Gate?
    var responseGate: Gate?
    var seconds: Int64?
    var tag: UInt8 = 1
    var nextTag: UInt8 = 2
    var useContentHash = false
    func compareActualBytes() { useContentHash = true }

    init(_ store: DraftStore) { self.store = store }
    func reading(_ value: Data, size: UInt64? = nil, tag: UInt8 = 1, seconds: Int64? = nil, error: ReadFailure? = nil, gate: Gate? = nil) {
        content = value
        self.size = size
        self.seconds = seconds
        self.tag = tag
        readError = error
        readGate = gate
        blocks = 0
    }
    func saving(_ error: SaveFailure? = nil, gate: Gate? = nil, response: Gate? = nil, publishAs: UInt8 = 2) {
        nextTag = publishAs
        saveError = error
        saveGate = gate
        responseGate = response
    }

    func read(_ path: Data, into buffer: inout TextBuffer) async throws(ReadFailure) -> Version {
        reads.append(path)
        let gate = readGate
        readGate = nil
        await gate?.pause()
        if let readError { throw readError }
        try buffer.begin(size: size)
        for start in stride(from: 0, to: content.count, by: 32_768) {
            blocks += 1
            try buffer.append(content[start..<min(content.endIndex, start + 32_768)])
        }
        let hash = useContentHash ? try? Platform.digest(content) : Data(repeating: tag, count: 32)
        guard let hash else { throw ReadFailure.failed }
        return Version(size: UInt64(content.count), seconds: seconds ?? Int64(tag), sha256: hash)
    }

    func save(_ request: SaveRequest) async throws(SaveFailure) -> Version {
        saves.append(request)
        let gate = saveGate
        saveGate = nil
        let error = saveError
        let hash = useContentHash ? try? Platform.digest(request.edit.fileBytes) : Data(repeating: nextTag, count: 32)
        guard let hash else { throw SaveFailure.failed }
        let sent = Version(size: UInt64(request.edit.fileBytes.count), seconds: Int64(nextTag), sha256: hash)
        do {
            let ref = try await store.beginSave(request.edit, destination: request.destination, host: key,
                                                sentHash: sent.sha256, generation: request.generation)
            await gate?.pause()
            if let error, error != .unknown {
                try await store.finishNotSent(ref)
                throw error
            }
            try await store.markPublishing(ref, generation: request.generation)
            let pending = try await store.pending(ref.scope).pending.first { $0.id == ref.id }!
            if let error { await responseGate?.pause(); throw error }
            try await store.finishSave(pending, evidence: SaveEvidence(attempt: pending, result: .published(sent)))
            content = request.edit.fileBytes
            tag = nextTag
            let response = responseGate
            responseGate = nil
            await response?.pause()
            return sent
        } catch let error as SaveFailure { throw error }
        catch { throw .failed }
    }
}

final class Lab: Sendable {
    let scope: DraftScope
    let disk: Memory
    private let installation: UUID
    let clock = ClockDouble()
    let store: DraftStore
    let machine: MachineDouble
    let visit: EditorVisit

    convenience init() async throws {
        let attempt = TrustAttempt(machine: MachineID("lab")!, epoch: MachineEpoch(persistentID: UUID()),
                                   scene: UUID(), generation: UUID(), search: UUID())
        self.init(scope: DraftScope(attempt),
                  disk: Memory(), installation: UUID())
    }

    func restart() -> Lab { Lab(scope: scope, disk: disk, installation: installation) }

    private init(scope: DraftScope, disk: Memory, installation: UUID) {
        self.scope = scope
        self.disk = disk
        self.installation = installation
        let memory = disk
        store = DraftStore(disk: disk, installation: installation, keys: { memory.keys.withLock { $0 } })
        machine = MachineDouble(store)
        visit = EditorVisit(scope: scope, drafts: store, reader: machine, saver: machine, clock: clock)
    }

    func open(_ file: Data = path, target: Data? = nil, size: UInt64? = nil, scene: UUID = UUID()) async throws -> TextEditor {
        let result = await visit.open(path: file, destination: target ?? file, listedSize: size, scene: scene)
        guard case .opened(let editor) = result else { throw DraftError.stale }
        return editor
    }

    func draft(_ file: Data = path) async throws -> Draft? {
        try await store.copies(scope, path: file).first
    }

    func seed(_ value: String = secret) async throws {
        let editor = try await open()
        await editor.type(value)
        await editor.endVisit()
    }
}

extension TextEditor {
    func type(_ text: String) async {
        let length = state.text?.utf16.count ?? 0
        replace(0..<length, with: text)
    }
}
