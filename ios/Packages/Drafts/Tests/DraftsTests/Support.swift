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
        let attempt = TrustAttempt(machine: MachineID(name)!, epoch: registration, scene: UUID(), generation: UUID(), search: UUID())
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

extension MachineStanding {
    /// The registered Machine as a visit finds it. Each name is another node, with the same key.
    init(_ scope: DraftScope, node: String? = "", keys: Set<HostKeyBlob> = [host]) {
        self.init(machine: scope.machine, epoch: scope.epoch,
                  node: node.flatMap { NodeWitness($0.isEmpty ? scope.machine.name : $0) }, keys: keys)
    }
}

extension MachineRoster {
    /// Everything registered is listed.
    init(_ epochs: [MachineID: MachineEpoch]) {
        self.init(standings: Dictionary(uniqueKeysWithValues: epochs.map { ($0, MachineStanding(DraftScope(machine: $0, epoch: $1))) }),
                  listed: Set(epochs.keys))
    }
}

// The usual visit, when what recognizes the Machine is not the subject.
extension DraftStore {
    func beginSave(_ edit: Edit, destination: Data, host key: HostKeyBlob, sentHash: Data,
                   generation: DraftGeneration) throws(DraftError) -> PendingRef {
        try beginSave(edit, destination: destination, host: key, sentHash: sentHash,
                      to: MachineStanding(generation.scope, keys: [key]), generation: generation)
    }
    func markPublishing(_ ref: PendingRef, generation: DraftGeneration) throws(DraftError) {
        try markPublishing(ref, to: MachineStanding(generation.scope, keys: [ref.host]), generation: generation)
    }
    func savedDrafts(current: [MachineID: MachineEpoch]?) throws(DraftError) -> [SavedDraft] {
        try savedDrafts(current.map(MachineRoster.init))
    }
    func discardSaved(_ shown: SavedDraft, current: @Sendable () -> [MachineID: MachineEpoch]?,
                      confirm: @Sendable (SavedDraft) async -> Bool) async throws(DraftError) {
        try await discardSaved(shown, roster: { current().map(MachineRoster.init) }, confirm: confirm)
    }
    @discardableResult
    func removeAll(_ scope: DraftScope) throws(DraftError) -> RemovalRemainder {
        try removeAll(inventory(Removal(testing: scope), roster: MachineRoster([scope.machine: scope.epoch]))) { _ in scope.epoch }
    }
    func isBlocked(_ scope: DraftScope, path: Data, destination: Data) throws(DraftError) -> Bool {
        try !blocking(MachineStanding(scope), path: path, destination: destination).isEmpty
    }
}

extension Removal {
    init(testing scope: DraftScope) { self.init(testing: scope.machine, scope.epoch) }

    /// Without an epoch, as when an interrupted removal is finished.
    init(testing machine: MachineID, _ epoch: MachineEpoch?) {
        self.init(machine: machine, presence: .omitted, answer: nil, seed: nil, isManual: true,
                  addition: 0, mark: IdentityMark(epoch: epoch, all: 0, own: 0), options: nil, keys: [:], sighting: nil, isInformed: false)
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
