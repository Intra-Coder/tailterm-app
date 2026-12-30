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
    let locked = Mutex(false)
    /// Deletions that still work before every other one fails.
    let deletesLeft = Mutex<Int?>(nil)
    let failRead = Mutex(false)
    /// Reading breaks as soon as this many records are left.
    let failReadAtCount = Mutex<Int?>(nil)
    /// One scan fails after this many successful scans.
    let readsBeforeFailure = Mutex<Int?>(nil)

    func failsThisRead() -> Bool {
        readsBeforeFailure.withLock { remaining in
            guard let count = remaining else { return false }
            remaining = count == 0 ? nil : count - 1
            return count == 0
        }
    }

    private func breakReading() {
        let count = records.withLock { $0.count }
        if failReadAtCount.withLock({ $0 == count }) { failRead.withLock { $0 = true } }
    }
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
        breakReading()
        if failAfterWrite.withLock({ $0 }) { throw DraftError.storage }
    }
    func remove(_ id: UUID) throws {
        if refuseDelete.withLock({ $0 }) { throw DraftError.storage }
        let allowed = deletesLeft.withLock { left in
            guard let count = left else { return true }
            left = max(0, count - 1)
            return count > 0
        }
        if !allowed { throw DraftError.storage }
        if fail.withLock({ $0 }) { throw DraftError.storage }
        records.withLock { $0[id] = nil }
        breakReading()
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
        waiter = nil
        await withCheckedContinuation { held = $0 }
    }
    func wait() async {
        if !arrived { await withCheckedContinuation { waiter = $0 } }
    }
    func resume() {
        held?.resume()
        held = nil
    }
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
    var answerGate: Gate?
    var saveGate: Gate?
    var responseGate: Gate?
    var seconds: Int64?
    var tag: UInt8 = 1
    var nextTag: UInt8 = 2
    var useContentHash = false
    /// A publication whose confirmation is lost still changes the file.
    var landsUnconfirmed = false
    /// The text of the last answer, and whether our own upload replaced it since.
    private(set) var served: String?
    private(set) var landed = false
    var text: String { Self.text(content) }
    private static func text(_ bytes: Data) -> String {
        let value = String(decoding: bytes, as: UTF8.self)
        return value.hasSuffix("\n") ? String(value.dropLast()) : value
    }
    func landing(_ value: Bool) { landsUnconfirmed = value }
    /// What the check of a pending publication would find.
    func outcome(of attempt: PendingRef) -> SaveEvidence.Result {
        guard (try? Platform.digest(content)) == attempt.sentHash else { return .rejected }
        return .published(Version(size: UInt64(content.count), seconds: seconds ?? Int64(tag), sha256: attempt.sentHash))
    }
    private var answering = 0
    private var idle: [CheckedContinuation<Void, Never>] = []
    /// A reading nobody waits for any more still runs to its end. Left alone,
    /// it could take the gate that the next step prepares for another reading.
    func finishedReading() async {
        while answering > 0 { await withCheckedContinuation { idle.append($0) } }
    }
    private func answered() {
        answering -= 1
        for waiter in idle { waiter.resume() }
        idle = []
    }
    func dropping(_ value: Bool) { readError = value ? .dropped : nil }
    func hold(_ gate: Gate?) { readGate = gate }
    /// The file was read, but its answer is still on the way.
    func holdAnswer(_ gate: Gate?) { answerGate = gate }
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
        answering += 1
        defer { answered() }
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
        let answer = text, version = Version(size: UInt64(content.count), seconds: seconds ?? Int64(tag), sha256: hash)
        if let gate = answerGate {
            answerGate = nil
            await gate.pause()
        }
        served = answer
        landed = answer != text && landed
        return version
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
            if let error {
                if landsUnconfirmed {
                    content = request.edit.fileBytes
                    tag = nextTag
                    landed = true
                }
                let response = responseGate
                responseGate = nil
                await response?.pause()
                throw error
            }
            // The file changes first. If the drafts cannot be settled then,
            // nobody knows whether the send worked.
            content = request.edit.fileBytes
            tag = nextTag
            landed = true
            do { try await store.finishSave(pending, evidence: SaveEvidence(attempt: pending, result: .published(sent))) }
            catch { throw SaveFailure.unknown }
            let response = responseGate
            responseGate = nil
            await response?.pause()
            served = text
            landed = false
            return sent
        } catch let error as SaveFailure { throw error }
        catch { throw .failed }
    }
}

private let lastNumber = Mutex<UInt64>(0)

/// Unique in this process. A random one opens a file each time, and the
/// sequences need hundreds of thousands.
private func numbered() -> UUID {
    let number = lastNumber.withLock { $0 += 1; return $0 }
    let b = (0..<8).map { UInt8(truncatingIfNeeded: number >> (8 * UInt64($0))) }
    return UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, b[7], b[6], b[5], b[4], b[3], b[2], b[1], b[0]))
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
        let attempt = TrustAttempt(machine: MachineID("lab")!, epoch: MachineEpoch(persistentID: numbered()),
                                   scene: numbered(), generation: numbered(), search: numbered())
        self.init(scope: DraftScope(attempt),
                  disk: Memory(), installation: numbered())
    }

    func restart() -> Lab { Lab(scope: scope, disk: disk, installation: installation) }

    private init(scope: DraftScope, disk: Memory, installation: UUID) {
        self.scope = scope
        self.disk = disk
        self.installation = installation
        let memory = disk
        store = DraftStore(disk: disk, installation: installation, keys: {
            if memory.locked.withLock({ $0 }) { throw DraftError.unavailableNow }
            if memory.failRead.withLock({ $0 }) || memory.failsThisRead() { throw DraftError.storage }
            return memory.keys.withLock { $0 }
        })
        machine = MachineDouble(store)
        visit = EditorVisit(scope: scope, drafts: store, reader: machine, saver: machine, clock: clock)
    }

    func open(_ file: Data = path, target: Data? = nil, size: UInt64? = nil, scene: UUID = numbered()) async throws -> TextEditor {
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

extension Memory {
    func rotateIndex(to number: UInt64, key: UInt8) {
        keys.withLock { ring in
            for old in ring.index.keys { ring.index[old] = .unavailableNow }
            ring.index[number] = .available(Data(repeating: key, count: 32))
            ring.activeIndex = number
        }
    }
    func restoreIndexes() {
        keys.withLock { ring in
            for number in ring.index.keys {
                ring.index[number] = .available(number == 1 ? indexKey : Data(repeating: UInt8(9 - number), count: 32))
            }
        }
    }
}

extension TextEditor {
    // Answer at once, to the question now on screen.
    func answer(_ choice: Choice) async {
        guard let question = state.question(choosing: choice) else { return }
        await choose(question)
    }
    func discardAndClose() async { if let question = state.question { await discardAndClose(question) } }
    func saveAndClose() async { if let question = state.question { await saveAndClose(question) } }
    func confirmDiscardRecovered() async { if let question = state.question { await confirmDiscardRecovered(question) } }
    func reload() async { if let question = state.question { await reload(question) } }
    func resolveConflict() async { if let question = state.question { await resolveConflict(question) } }
    func abandon() async { if let question = state.abandonQuestion { await abandonVerification(question) } }
    func check(abandoning: Bool) async { if abandoning { await abandon() } else { await retryDraft() } }
    func type(_ text: String) async {
        let length = state.text?.utf16.count ?? 0
        replace(0..<length, with: text)
    }
}
