import Foundation
@testable import Machines
import Synchronization
import Testing
@testable import Drafts

let text = "SECRET_TEXT_891 á \"quoted\"\n\r\t🙂"
let name = "machine-secret-822"
let path = Data("/secret-file-612".utf8) + [0xff]
let alias = Data("/alias-250".utf8)
let target = Data("/target-432".utf8)
let other = Data("/other".utf8)
let base = Version(size: 12, seconds: 1_766_000_000, sha256: Data(repeating: 3, count: 32))
let sent = Version(size: 23, seconds: nil, sha256: Data(repeating: 4, count: 32))
let host = HostKeyBlob([0,0,0,11] + Array("ssh-ed25519".utf8) + [0,0,0,32] + Array(repeating: 1, count: 32))!

func edit(_ revision: UInt64 = 1, _ value: String = text, over version: Version = base) -> Edit {
    Edit(text: value, crlf: true, finalNewline: false, base: version, revision: revision)
}

struct Leak: Error { let message = name + text + String(decoding: path, as: UTF8.self) }

final class Memory: DraftDisk, Sendable {
    let records = Mutex<[UUID: Data]>([:])
    let broken = Mutex(false)
    let refuseDelete = Mutex(false)
    let refuseWrite = Mutex(false)
    let blockedRecord = Mutex<UUID?>(nil)
    func snapshot() throws -> [UUID: Data] {
        if broken.withLock({ $0 }) { throw Leak() }
        return records.withLock { $0 }
    }
    func write(_ data: Data, id: UUID, new: Bool) throws {
        if blockedRecord.withLock({ $0 == id }) { throw Leak() }
        if refuseWrite.withLock({ $0 }) { throw Leak() }
        try records.withLock {
            guard new == ($0[id] == nil) else { throw Leak() }
            $0[id] = data
        }
    }
    func remove(_ id: UUID) throws {
        if refuseDelete.withLock({ $0 }) { throw Leak() }
        records.withLock { $0[id] = nil }
    }
    func flip(_ id: UUID) { records.withLock { let end = $0[id]!.count - 1; $0[id]![end] ^= 1 } }
}

final class Lab: Sendable {
    let installation = UUID()
    let disk = Memory()
    let keys = Mutex(KeyRing(index: [1: .available(Data(repeating: 8, count: 32))],
                             content: [1: .available(Data(repeating: 9, count: 32))],
                             activeIndex: 1, activeContent: 1))
    let x: DraftScope
    let y: DraftScope

    init() async throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let trust = RegistrationOwner.store(in: root)
        x = DraftScope(try await trust.begin(for: MachineID(name)!, scene: UUID()))
        y = DraftScope(try await trust.begin(for: MachineID("another")!, scene: UUID()))
    }

    private static func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    static func scope(_ name: String) async throws -> DraftScope {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let trust = RegistrationOwner.store(in: root)
        return DraftScope(try await trust.begin(for: MachineID(name)!, scene: UUID()))
    }

    // Child tests reopen a registration created by their parent process.
    static func scope(_ name: String, epoch: UUID) -> DraftScope {
        let registration = MachineEpoch(persistentID: epoch)
        let attempt = TrustAttempt(machine: MachineID(name)!, epoch: registration, scene: UUID(), generation: UUID())
        return DraftScope(attempt)
    }
    func restart(_ disk: (any DraftDisk)? = nil, installation: UUID? = nil) -> DraftStore {
        DraftStore(disk: disk ?? self.disk, installation: installation ?? self.installation,
                   keys: { self.keys.withLock { $0 } })
    }
    func rotate() {
        keys.withLock {
            $0.activeIndex = 2
            $0.index[2] = .available(Data(repeating: 10, count: 32))
        }
    }
}

extension DraftStore {
    func put(_ scope: DraftScope, _ file: Data = path, _ value: Edit = edit()) throws -> DraftGeneration {
        let generation = try load(scope, path: file).generation
        try store(value, generation: generation)
        return generation
    }
    func reserve(_ generation: DraftGeneration, destination: Data = target) throws -> PendingRef {
        try beginSave(edit(), destination: destination, host: host, sentHash: sent.sha256, generation: generation)
    }
}

// Only the registration actor is exercised here. No login, cache or trust write.
private final class RegistrationOwner: TrustStorage {
    private struct Names: MachineStore {
        func load() throws -> [String]? { nil }
        func save(_ value: [String]) throws { throw StorageFailure.save }
    }
    static func store(in root: URL) -> TrustStore {
        TrustStore(adapter: RegistrationOwner(), directory: root, manual: Names(), hasDrafts: { false })
    }

    func read() throws -> TrustContainer {
        TrustContainer(marker: false, record: .missing, integrityKey: false,
                       matchesInstallation: true, contentIdentity: Data())
    }
    func replace(_ value: Data) throws { throw StorageFailure.save }
    func discardOrphan() throws {}
}
