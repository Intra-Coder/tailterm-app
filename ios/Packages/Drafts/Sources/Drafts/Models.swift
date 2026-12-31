import Foundation
import Machines

/// Keep descriptions, debug prints and mirrors safe even inside collections and errors.
protocol PrivateValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}
extension PrivateValue {
    public var description: String { "<private>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public enum DraftError: Error, Equatable {
    case storage, unavailableNow, lost, damaged, newerFormat, stale, pending, reconciliationRequired, declined, invalid
}

/// The composition adapter must get both values from the same registration in Machines.
/// Never derive an epoch from hashValue or a display name.
public struct DraftScope: Hashable, Sendable, PrivateValue {
    public let machine: MachineID
    public let epoch: MachineEpoch
    let opening: TrustAttempt?
    var persistentID: UUID { epoch.persistentID }

    init(machine: MachineID, epoch: MachineEpoch, opening: TrustAttempt? = nil) {
        self.machine = machine
        self.epoch = epoch
        self.opening = opening
    }

    // A window owns an opening, but windows share the same on-device draft.
    public static func == (left: Self, right: Self) -> Bool {
        left.machine == right.machine && left.epoch == right.epoch
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(machine)
        hasher.combine(epoch)
    }
}

extension DraftScope {
    public init(_ attempt: TrustAttempt) {
        self.init(machine: attempt.machine, epoch: attempt.epoch, opening: attempt)
    }
}

public struct Version: Sendable, Equatable, Codable, PrivateValue {
    public let size: UInt64
    public let seconds: Int64?
    public let sha256: Data

    public init(size: UInt64, seconds: Int64?, sha256: Data) {
        self.size = size
        self.seconds = seconds
        self.sha256 = sha256
    }
}

public struct Edit: Sendable, Equatable, Codable, PrivateValue {
    public let text: String
    public let crlf: Bool
    public let finalNewline: Bool
    public internal(set) var base: Version
    public let revision: UInt64

    public init(text: String, crlf: Bool, finalNewline: Bool, base: Version, revision: UInt64) {
        self.text = text
        self.crlf = crlf
        self.finalNewline = finalNewline
        self.base = base
        self.revision = revision
    }

    /// The submitted bytes have no known Machine timestamp until a successful read.
    public var contentVersion: Version? {
        let bytes = fileBytes
        guard let digest = try? Platform.digest(bytes) else { return nil }
        return Version(size: UInt64(bytes.count), seconds: nil, sha256: digest)
    }

    public var fileBytes: Data {
        var bytes = Data()
        for byte in text.utf8 {
            if byte == 10 && crlf { bytes.append(13) }
            bytes.append(byte)
        }
        if finalNewline {
            if crlf { bytes.append(13) }
            bytes.append(10)
        }
        return bytes
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.revision == rhs.revision && lhs.base == rhs.base && lhs.crlf == rhs.crlf
            && lhs.finalNewline == rhs.finalNewline && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }
}

struct Attempt: Sendable, Equatable, Codable, PrivateValue {
    var id = UUID()
    var destination: Data
    let host: Data
    let base: Version
    let sentHash: Data
    var revision: UInt64
    var publishing = false
    // A choice renews authority even when the attempt stays in the same record.
    // Older records decode with the initial binding.
    var choice: UInt64?
    // True when the current text was chosen from an independent lineage.
    var detached: Bool?
    var shadows: [ShadowReceipt]?
    // The node it was sent to, when it was known.
    var node: NodeWitness?
    // Where the person already chose what stays, without knowing whether this was saved.
    var choices: [Choice]?

    struct Choice: Sendable, Hashable, Codable, PrivateValue {
        let machine: String
        let epoch: UUID
        let destination: Data
    }
    var binding: UInt64 { choice ?? 0 }
    var temporary: Data {
        destination.prefix(through: destination.lastIndex(of: 47)!) + Data((".tailterm-save-" + id.uuidString).utf8)
    }
}

public struct PendingRef: Sendable, Equatable, PrivateValue {
    public internal(set) var scope: DraftScope
    public internal(set) var original: Data
    var record: UUID
    var attempt: Attempt

    public var id: UUID { attempt.id }
    public var destination: Data { attempt.destination }
    public var revision: UInt64 { attempt.revision }
    public var publishing: Bool { attempt.publishing }
    public var continuesPublication: Bool { attempt.detached != true }
    public var base: Version { attempt.base }
    public var sentHash: Data { attempt.sentHash }
    public var host: HostKeyBlob { HostKeyBlob(Array(attempt.host))! } // validated on input and decode
    public var temporary: Data { attempt.temporary }
}

/// Stable across writes to the same record. Never authorizes a choice.
public struct DraftOrigin: Equatable, Sendable, PrivateValue {
    let record: UUID
}

/// Opaque identity of exactly the bytes shown, including the publication phase.
public struct DraftCopyRef: Sendable, Hashable, PrivateValue {
    public var origin: DraftOrigin { DraftOrigin(record: record) }
    let record: UUID
    let fingerprint: Data
}

public struct Draft: Sendable, PrivateValue {
    public let reference: DraftCopyRef
    public let edit: Edit
    public let pending: PendingRef?
}

public struct DraftGeneration: Sendable, Equatable, PrivateValue {
    let scope: DraftScope
    let path: Data
    let id = UUID()
}

public struct DraftOpen: Sendable, PrivateValue {
    public let draft: Draft?
    /// The record this opening reads or, without a draft, the one its first
    /// write will create. Known in advance, so a lost confirmation is traceable.
    public let origin: DraftOrigin
    public let generation: DraftGeneration
}

public struct UnreadableRef: Sendable, Equatable, PrivateValue {
    public let id: UUID
    public let reason: DraftError
    public let revision: UInt64?
    let fingerprint: Data
}

public struct PendingInventory: Sendable, PrivateValue {
    public internal(set) var pending: [PendingRef] = []
    public internal(set) var unreadable: [UnreadableRef] = []
    /// The part of unreadable that belongs to the requested path itself, not to an alias.
    public internal(set) var own: [UnreadableRef] = []
    public internal(set) var unattributed: [UnreadableRef] = []
}

public struct DiscardConsent: Sendable, PrivateValue {
    let id: UUID
}

/// Only the integration with the authenticated publishing service may construct evidence.
/// `visitor` is the Machine that a later verification read. Without it, this is the answer that the
/// sending itself received.
/// An interrupted preparation has a separate local transition, never a caller assertion.
struct SaveEvidence: Sendable, PrivateValue {
    enum Result: Sendable { case published(Version), rejected }
    let attempt: PendingRef
    let result: Result
    var visitor: MachineStanding?
}
