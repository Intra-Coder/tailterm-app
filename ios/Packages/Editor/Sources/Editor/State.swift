import Drafts
import Foundation

protocol PrivateValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}
extension PrivateValue {
    public var description: String { "<private>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public struct SaveRequest: Sendable, PrivateValue {
    public enum Intent: Sendable { case save, resolveConflict }
    public let intent: Intent
    public let path: Data
    public let destination: Data
    public let edit: Edit
    public let generation: DraftGeneration
}

public enum SaveFailure: Error, Equatable {
    case permission, dropped, failed, conflict, identityMismatch, unknown, lockUnavailable, tooLarge, missing
}

/// Success includes settlement in Drafts. Unknown outcomes retain their reservation.
public protocol EditorSaver: Sendable {
    func save(_ request: SaveRequest) async throws(SaveFailure) -> Version
}

public protocol EditorClock: Sendable {
    func schedule(after delay: Duration, _ action: @escaping @Sendable () async -> Void)
}

struct ContinuousTimer: EditorClock {
    func schedule(after delay: Duration, _ action: @escaping @Sendable () async -> Void) {
        Task {
            try await Task.sleep(for: delay)
            await action()
        }
    }
}

public struct EditorState: Sendable, PrivateValue {
    public enum Status: Sendable { case clean, changed, saving, saved, reloading }
    public enum ChoiceState: Sendable {
        case required, deferred, changed, failed, verifyPublication
    }
    public internal(set) var choice: ChoiceState?
    public internal(set) var memory: Edit?
    /// The file is missing. These drafts are for inspecting and copying only.
    public internal(set) var copyOnly: [Draft] = []
    public internal(set) var abandonedVerification = false
    public var canChooseMemory: Bool {
        !closed && !refreshing && memory != nil && choice != .deferred && choice != .verifyPublication
    }
    public internal(set) var refreshing = false
    /// Retry the Machine comparison even after Drafts has consumed the attempt.
    public internal(set) var needsDraftRetry = false
    /// The UI must disable input until choose(.stored) returns.
    public internal(set) var confirmingStoredCopy = false
    public enum Prompt: Sendable { case leave, discardRecovered, conflict }
    public internal(set) var status = Status.clean
    public internal(set) var prompt: Prompt?
    public internal(set) var text: String?
    public internal(set) var previewing = false
    public internal(set) var closed = false
    public internal(set) var recovered = false
    public internal(set) var identityMismatch = false
    public internal(set) var readError: ReadFailure?
    public internal(set) var saveError: SaveFailure?
    public internal(set) var draftError: DraftError?
    /// Reload read the Machine but kept the text, because its copy could not be removed.
    public internal(set) var reloadError: DraftError?
    public internal(set) var copies: [Draft] = []
    public internal(set) var pending: [PendingRef] = []
    public internal(set) var unreadable: [UnreadableRef] = []
    public internal(set) var warnUnknown = false
    public internal(set) var dirty = false
    public internal(set) var durable = false

    public var canDiscardUnreadable: Bool {
        unreadable.contains { $0.reason == .lost || $0.reason == .damaged }
    }

    private var allowed: Bool {
        !closed && !identityMismatch && !needsDraftRetry && !refreshing && status != .reloading && copies.isEmpty &&
        pending.isEmpty && unreadable.isEmpty && draftError == nil && saveError != .unknown
    }

    public var canSave: Bool { allowed && dirty && status != .saving }
    public var canSaveAndClose: Bool { allowed && (dirty || status == .saving) }
}
