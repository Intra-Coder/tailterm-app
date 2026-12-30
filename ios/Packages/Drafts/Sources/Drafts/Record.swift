import Foundation
import Machines

enum KeyState: Sendable, PrivateValue {
    case available(Data), unavailableNow, lost

    func read() throws -> Data {
        switch self {
        case .unavailableNow: throw DraftError.unavailableNow
        case .lost: throw DraftError.lost
        case .available(let bytes):
            guard bytes.count == 32 else { throw DraftError.storage }
            return bytes
        }
    }
}

/// A snapshot of all generations. Missing entries are never presumed permanently lost.
struct KeyRing: Sendable, PrivateValue {
    var index: [UInt64: KeyState]
    var content: [UInt64: KeyState]
    var activeIndex: UInt64
    var activeContent: UInt64

    func validate() throws {
        func material(_ keys: [UInt64: KeyState]) -> Set<Data> {
            Set(keys.values.compactMap { if case .available(let data) = $0 { data } else { nil } })
        }
        guard material(index).isDisjoint(with: material(content)) else { throw DraftError.storage }
    }
}

private func encoded(_ value: UUID) -> Data { Data(value.uuidString.utf8) }

private func frame(_ fields: Data...) -> Data {
    var result = Data()
    for field in fields {
        withUnsafeBytes(of: UInt64(field.count).bigEndian) { result.append(contentsOf: $0) }
        result.append(field)
    }
    return result
}

private func take(_ input: inout Data) throws -> Data {
    guard input.count >= 8 else { throw DraftError.damaged }
    let size = input.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    input.removeFirst(8)
    guard size <= input.count else { throw DraftError.damaged }
    defer { input.removeFirst(Int(size)) }
    return Data(input.prefix(Int(size)))
}

/// Parse only the index first. A truncated encrypted body still has a verifiable owner.
struct Envelope: PrivateValue {
    var header: Data
    var signature: Data
    var body: Data
    var bytes: Data { frame(header) + signature + body }

    init(_ bytes: Data) throws {
        var input = bytes
        header = try take(&input)
        guard input.count >= 32 else { throw DraftError.damaged }
        signature = Data(input.prefix(32))
        body = Data(input.dropFirst(32))
    }
}

struct Identity: Codable, Hashable, Sendable, PrivateValue {
    let machine: String
    let epoch: UUID
    private(set) var path: Data

    func at(_ path: Data) -> Self {
        var result = self
        result.path = path
        return result
    }

    init(_ scope: DraftScope, _ path: Data) {
        machine = scope.machine.name
        epoch = scope.persistentID
        self.path = path
    }

    /// The same Machine and file, outside every identity that was or will be registered.
    var apart: Self { Self(machine: machine, epoch: UUID(), path: path) }

    private init(machine: String, epoch: UUID, path: Data) {
        self.machine = machine
        self.epoch = epoch
        self.path = path
    }

    static func absolute(_ path: Data) -> Bool {
        path.first == 47 && path.last != 47 && !path.contains(0)
    }

    func binding(_ installation: UUID, path: Data? = nil) -> Data {
        let owner = frame(encoded(installation), Data(machine.utf8), encoded(epoch))
        if let path { return frame(Data("file".utf8), owner, path) }
        return frame(Data("machine".utf8), owner)
    }
}

struct Payload: Codable, Sendable, PrivateValue {
    var edit: Edit?
    var pending: Attempt?
    // No string (including the empty string) stands for confirmed erasure.
    var erasedRevision: UInt64?
    var revision: UInt64 { edit?.revision ?? erasedRevision ?? 0 }

    func draft(for scope: DraftScope, path: Data, reference: DraftCopyRef) -> Draft? {
        guard let edit else { return nil }
        return Draft(reference: reference, edit: edit, pending: pending.map {
            PendingRef(scope: scope, original: path, record: reference.record, attempt: $0)
        })
    }

    var valid: Bool {
        if let edit {
            guard erasedRevision == nil, edit.base.sha256.count == 32 else { return false }
        } else {
            guard erasedRevision != nil, pending?.publishing == true else { return false }
        }
        guard let pending else { return true }
        return (pending.detached == true || pending.revision <= revision) && pending.sentHash.count == 32
            && pending.base.sha256.count == 32 && HostKeyBlob(Array(pending.host)) != nil
            && Identity.absolute(pending.destination)
    }
}

struct Header: Codable, Equatable, Sendable, PrivateValue {
    let version: Int
    let id: UUID
    let index: UInt64
    let content: UInt64
    let revision: UInt64
    let owner: Data
    let file: Data
    let destination: Data?
}

struct Entry: PrivateValue {
    let reference: DraftCopyRef
    var id: UUID { reference.record }
    let header: Header?
    let payload: Payload?
    let identity: Identity?
    var path: Data? { identity?.path }
    let failure: UnreadableRef?
}

/// All reads and writes in a transaction use the same installation and key snapshot.
struct Records: PrivateValue {
    let installation: UUID
    let keys: KeyRing

    private func identifier(_ identity: Identity, _ path: Data?, using index: UInt64) throws -> Data {
        let key = try (keys.index[index] ?? .unavailableNow).read()
        return try Platform.mac(identity.binding(installation, path: path), key: key)
    }

    func matches(_ header: Header, _ identity: Identity, aliases: Bool = false) throws -> Bool {
        let file = try identifier(identity, identity.path, using: header.index)
        return header.file == file || (aliases && header.destination == file)
    }

    func belongs(_ header: Header, to scope: DraftScope) throws -> Bool {
        try identifier(Identity(scope, Data()), nil, using: header.index) == header.owner
    }

    private func header(_ id: UUID, identity: Identity, payload: Payload,
                        index: UInt64, content: UInt64) throws -> Header {
        try Header(version: 1, id: id, index: index, content: content, revision: payload.revision,
                   owner: identifier(identity, nil, using: index),
                   file: identifier(identity, identity.path, using: index),
                   destination: payload.pending.map { try identifier(identity, $0.destination, using: index) })
    }

    private func signed(_ header: Data) -> Data {
        frame(Data("draft-v1".utf8), encoded(installation), header)
    }

    func seal(_ payload: Payload, identity: Identity, id: UUID) throws -> Data {
        guard payload.valid else { throw DraftError.invalid }
        let index = try (keys.index[keys.activeIndex] ?? .unavailableNow).read()
        let content = try (keys.content[keys.activeContent] ?? .unavailableNow).read()
        let info = try header(id, identity: identity, payload: payload,
                              index: keys.activeIndex, content: keys.activeContent)
        let raw = try JSONEncoder().encode(info)
        let signature = try Platform.mac(signed(raw), key: index)
        let prefix = frame(raw) + signature
        // Encrypt the identity separately so a closed-file inventory can reconstruct
        // the explicit AAD without disclosing any path in the searchable index.
        let location = try Platform.seal(JSONEncoder().encode(identity), key: content, aad: prefix)
        let aad = frame(prefix, identity.binding(installation, path: identity.path))
        let body = try Platform.seal(JSONEncoder().encode(payload), key: content, aad: aad)
        return prefix + frame(location) + body
    }

    func inspect(_ id: UUID, _ data: Data) throws -> Entry {
        let reference = try DraftCopyRef(record: id, fingerprint: Platform.digest(data))
        var authenticated: Header?
        func unreadable(_ reason: DraftError) throws -> Entry {
            let ref = UnreadableRef(id: id, reason: reason, revision: authenticated?.revision,
                                    fingerprint: reference.fingerprint)
            return Entry(reference: reference, header: authenticated, payload: nil, identity: nil, failure: ref)
        }
        do {
            let envelope = try Envelope(data)
            let decoder = JSONDecoder()
            struct Format: Decodable { let version: UInt64 }
            let format = try decoder.decode(Format.self, from: envelope.header)
            if format.version > 1 {
                // A later format may no longer decode as Header. Never offer it
                // for destruction, and trust its routing only after verification.
                if let info = try? decoder.decode(Header.self, from: envelope.header), info.id == id,
                   let index = try? keys.index[info.index]?.read(),
                   try Platform.verified(envelope.signature, data: signed(envelope.header), key: index) {
                    authenticated = info
                }
                return try unreadable(.newerFormat)
            }
            let info = try decoder.decode(Header.self, from: envelope.header)
            let index = try (keys.index[info.index] ?? .unavailableNow).read()
            guard info.id == id, info.version == 1,
                  try Platform.verified(envelope.signature, data: signed(envelope.header), key: index)
            else { return try unreadable(.damaged) }
            authenticated = info
            let content = try (keys.content[info.content] ?? .unavailableNow).read()
            let prefix = frame(envelope.header) + envelope.signature
            var body = envelope.body
            let location = try Platform.open(take(&body), key: content, aad: prefix)
            let identity = try decoder.decode(Identity.self, from: location)
            let aad = frame(prefix, identity.binding(installation, path: identity.path))
            let payload = try decoder.decode(Payload.self, from: Platform.open(body, key: content, aad: aad))
            guard Identity.absolute(identity.path), payload.valid,
                  try header(id, identity: identity, payload: payload,
                             index: info.index, content: info.content) == info
            else { return try unreadable(.damaged) }
            return Entry(reference: reference, header: info, payload: payload, identity: identity, failure: nil)
        } catch let error as DraftError {
            if error == .storage { throw error }
            return try unreadable(error)
        } catch is DecodingError { return try unreadable(.damaged) }
    }
}
