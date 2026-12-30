import Directory
import Foundation

/// The one key of a Machine: its trust, epoch, options, recents, cache and drafts. A full DNS name
/// is the same key whether it came from a status, a manual entry or a Seed. A short name and an
/// address, which only a person types, never equal it.
public struct MachineID: Sendable, Hashable {
    private let canonical: CanonicalName

    /// What to resolve and connect to.
    public var name: String { canonical.text }
    /// Only to show: other Machines may have the same one.
    public var label: String { canonical.label }
    public var isFullName: Bool { canonical.kind == .full }
    public var isShortName: Bool { canonical.kind == .short }

    public init?(_ name: String) {
        guard let canonical = try? CanonicalName(name) else { return nil }
        self.init(canonical)
    }

    init?(_ canonical: CanonicalName) {
        // Digits alone, without the rest of the name, are read as an address by the system.
        guard canonical.kind != .short || !canonical.text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        self.canonical = canonical
    }
}

/// Only Machines may issue an epoch. Drafts uses persistentID as the opaque
/// registration component of its authenticated binding, never as display text.
public struct MachineEpoch: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let persistentID: UUID
    public var description: String { "<private>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Capture before starting an opening. A reset invalidates the opening, not its epoch.
public struct TrustAttempt: Sendable, Hashable {
    public let machine: MachineID
    public let epoch: MachineEpoch
    public let scene: UUID
    let generation: UUID
    let search: UUID
    let id = UUID()
}

public struct TrustOrigin: Sendable, Equatable {
    public internal(set) var touched = false
    public internal(set) var confirmedSeed = false
    public internal(set) var publishedBy: MachineID?
    public internal(set) var automaticSource: MachineID?
    public var established: Bool { confirmedSeed || publishedBy != nil }
    public var allowsRemoteScreen: Bool { touched || established }
}

public enum TrustError: Error, Equatable {
    case unavailableNow, corrupt, stale, mismatch(HostKey), writeFailed, published, orphanKey
    case blocked, declined, cancelled, retryRequired, waitingForDecision, refreshRequired, invalidAnswer
}

public enum TrustState: Sendable, Equatable {
    case absent, unavailableNow, corrupt, present(TrustSnapshot)
}

public enum TrustAlert: Sendable, Equatable {
    case conflict(MachineID), replacement(MachineID), corrected(MachineID), unreadable(MachineID)
}

public struct TrustSnapshot: Sendable, Equatable {
    package init() {}
    public internal(set) var machines: [Machine] = []
    public internal(set) var source: MachineSource?
    public internal(set) var pins: [MachineID: [HostKeyBlob: TrustOrigin]] = [:]
    public internal(set) var alerts: [MachineID: TrustAlert] = [:]
    public internal(set) var needsRefresh: Set<MachineID> = []
    /// A Seed typed by its short name and the full name it proved to be, with the same key.
    public internal(set) var links: [MachineID: MachineID] = [:]
    var successions: [MachineID: Succession] = [:]
    /// Every name in some answer, with a key or not, by whoever gave it.
    var cited: Set<MachineID> = []
    var confirmed: ConfirmedAnswer?
    // An empty dictionary in pins is a pinned name with no decodable keys.
    public internal(set) var malformed: Set<MachineID> = []

    func blocked(_ id: MachineID) -> Bool {
        if needsRefresh.contains(id) { return true }
        switch alerts[id] {
        case .conflict, .replacement, .unreadable: return true
        default: return false
        }
    }

    var hasEstablishedSeed: Bool {
        pins.values.contains { $0.values.contains(where: \.established) }
    }
}

/// The last whole answer of a Seed that the person confirmed. Only this shows that a Machine was
/// left out, or named without a key: a failed or partial search says nothing.
struct ConfirmedAnswer: Sendable, Equatable {
    let source: MachineSource
    let reported: Set<MachineID>
    /// The ones that came with a key, here or in any answer since, whoever gave it.
    var informed: Set<MachineID>
}

public struct SeedPrompt: Sendable {
    public let machine: MachineID
    public let key: HostKey
    public let scene: UUID
}

/// Everything the question states. What changes before the answer is written cancels it.
public struct ReplacementPrompt: Sendable, Equatable {
    public let machine: MachineID
    public let seed: MachineID
    public let scene: UUID
    public let saved: Set<HostKey>
    public let proposed: Set<HostKey>
    /// The tailnet reports the same node, so this is a new key of the same Machine. Otherwise it is
    /// another one: its drafts go to the saved ones and its Options start over.
    public let keepsEpoch: Bool
    public let hasOptions: Bool
    public let hasDrafts: Bool
}

// Only the issuing actor holds the binding and the right to spend each ID.
public struct SeedTicket: Sendable { let id: UUID }
public struct SeedConsent: Sendable { let id: UUID }
public struct IdentityConsent: Sendable { let id: UUID }
public struct ReplacementConsent: Sendable { let id: UUID }
public struct ResetConsent: Sendable { let id: UUID }

#if DEBUG
extension SeedPrompt {
    /// For the local example of the app. Release has no way to make one: outside this, only TrustStore
    /// does, for a key that waits for the owner's answer.
    public static func example(machine: MachineID, key: HostKey) -> SeedPrompt {
        SeedPrompt(machine: machine, key: key, scene: UUID())
    }
}
#endif
