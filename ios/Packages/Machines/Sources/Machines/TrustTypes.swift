import Foundation

public struct MachineID: Sendable, Hashable {
    public let name: String
    public init?(_ name: String) {
        guard let address = try? ManualAddress(name) else { return nil }
        self.name = address.name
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

public struct SeedPrompt: Sendable {
    public let machine: MachineID
    public let key: HostKey
    public let scene: UUID
}

public struct ReplacementPrompt: Sendable {
    public let machine: MachineID
    public let seed: MachineID
    public let scene: UUID
    public let saved: Set<HostKey>
    public let proposed: Set<HostKey>
}

// Only the issuing actor holds the binding and the right to spend each ID.
public struct SeedTicket: Sendable { let id: UUID }
public struct SeedConsent: Sendable { let id: UUID }
public struct IdentityConsent: Sendable { let id: UUID }
public struct ReplacementConsent: Sendable { let id: UUID }
public struct ResetConsent: Sendable { let id: UUID }
