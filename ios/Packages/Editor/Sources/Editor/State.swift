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
    /// How far the last choice went, when it did not finish.
    public enum ChoiceOutcome: Sendable, Equatable {
        /// Proved: no copy was written or removed.
        case nothingStored
        /// The choice is stored and this many other copies remain. choose(.memory) finishes it.
        case stored(remaining: Int)
        /// The choice is stored and alone. The device could not be read again.
        case storedUnchecked
        /// Some copies may be gone.
        case unknown
    }
    public internal(set) var choice: ChoiceState?
    public internal(set) var choiceOutcome: ChoiceOutcome?
    /// An earlier try of this choice may have erased a copy. "Nothing was erased"
    /// is then true only of the last one.
    public internal(set) var erasedEarlier = false
    /// The copy already chosen, while the text in the editor is still the chosen one.
    public internal(set) var chosen: DraftCopyRef?
    /// The displayed copy that the text in the editor continues. Choosing the
    /// memory writes over it, so it is not among the erased ones.
    public internal(set) var continued: DraftCopyRef?
    public internal(set) var memory: Edit?
    /// The file is missing. These drafts are for inspecting and copying only.
    public internal(set) var copyOnly: [Draft] = []
    public internal(set) var abandonedVerification = false
    /// Waiting for the Machine never holds a decision about the copies.
    private var settled: Bool { !closed && !copies.isEmpty && (!refreshing || reading) }
    /// Any displayed copy, or the text in the editor.
    public var canChoose: Bool { settled && choice != .deferred && choice != .verifyPublication }
    public var canDefer: Bool { settled && choice != .deferred }
    public var canResume: Bool { !closed && choice == .deferred }
    public internal(set) var refreshing = false
    /// Retry the Machine comparison even after Drafts has consumed the attempt.
    public internal(set) var needsDraftRetry = false
    /// The UI must disable input until choose(.stored) returns.
    public internal(set) var confirmingStoredCopy = false
    public enum Prompt: Sendable { case leave, discardRecovered, conflict }
    public internal(set) var status = Status.clean
    public internal(set) var prompt: Prompt?
    /// A Save and close was accepted and has not ended. It can take more than one send.
    public internal(set) var closingAfterSave = false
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
    public internal(set) var canEdit = false
    public internal(set) var canPreview = false
    /// A copy of this very file cannot be read, so it cannot be removed either.
    var ownUnreadable = false
    var path = Data()
    // What a question shows and its answer must find again.
    var editor = UUID()
    var turn: UInt64 = 0
    var changes = 0
    var machine: Version?
    /// The text in the editor is neither on the Machine nor in a copy.
    var unsaved = false
    var needsCopy = false
    var leavingKeepsRecords = false

    public var canDiscardUnreadable: Bool {
        unreadable.contains { $0.reason == .lost || $0.reason == .damaged }
    }

    /// The one rule behind Save, Save and close and Overwrite.
    private var sendObstacle: Obstacle? {
        if closed || refreshing || status == .reloading { return .checking }
        if let unconfirmed { return unconfirmed }
        if needsDraftRetry || saveError == .unknown { return .unconfirmedSave }
        if !copies.isEmpty || choiceOutcome != nil { return .copies }
        if !unreadable.isEmpty { return .unreadableCopies }
        return draftError.map(Obstacle.draft)
    }

    /// The one rule behind Reload, which first removes the copy of this file.
    private var reloadObstacle: Obstacle? {
        if !idle { return .checking }
        if let unconfirmed { return unconfirmed }
        if !copies.isEmpty || choiceOutcome != nil { return .copies }
        return ownUnreadable ? .unreadableCopies : nil
    }

    private var unconfirmed: Obstacle? {
        guard let first = pending.first else { return nil }
        return pending.contains { $0.original == path } ? .unconfirmedSave : .unconfirmedSaveElsewhere(first.original)
    }

    /// Leaving without saving erases no copy, and at least one stays on the device.
    public internal(set) var leavingKeepsCopies = false
    /// The device could not be read, so nobody knows which copies it holds.
    public internal(set) var copiesUnchecked = false
    /// After discardAndClose, and after saveAndClose when a later text stayed:
    /// whether a copy of this file is on the device.
    public enum Remainder: Sendable, Equatable { case none, stored, unknown }
    public internal(set) var remainder: Remainder?

    /// What the confirmation of a choice erases for good.
    public struct Loss: Sendable, Equatable {
        public let copies: Int
        public let editorText: Bool
    }

    public func loss(choosing choice: TextEditor.Choice) -> Loss {
        switch choice {
        case .memory:
            return Loss(copies: copies.filter { $0.reference != (chosen ?? continued) }.count, editorText: false)
        case .stored(let selected):
            return Loss(copies: copies.filter { $0.reference != selected }.count, editorText: unsaved && !shows(selected))
        }
    }

    /// Choosing a copy with the very words in the editor leaves them on screen.
    private func shows(_ selected: DraftCopyRef) -> Bool {
        guard let memory, let copy = copies.first(where: { $0.reference == selected }) else { return false }
        return copy.edit.text.utf8.elementsEqual(memory.text.utf8)
    }

    /// Why an action of the conflict question does not work now.
    public enum Obstacle: Sendable, Equatable, PrivateValue {
        case checking
        case unconfirmedSave
        /// The same file has an unconfirmed save through this other path.
        case unconfirmedSaveElsewhere(Data)
        case copies
        case unreadableCopies
        /// The text could not be kept on the device first.
        case draft(DraftError)
    }
    /// nil means the action works now.
    public struct ConflictActions: Sendable, Equatable {
        public let reload: Obstacle?
        public let overwrite: Obstacle?
    }
    /// Present exactly while prompt is conflict.
    public internal(set) var conflictActions: ConflictActions?
    /// The Machine is being read. Closing interrupts it.
    public internal(set) var reading = false

    private var idle: Bool { !closed && !refreshing && status != .saving && status != .reloading }
    public var canVerify: Bool { idle && text != nil && !identityMismatch }
    public var canReadAgain: Bool {
        idle && text == nil && !identityMismatch && [.missing, .dropped, .failed].contains(readError)
    }
    public var canDiscardRecovered: Bool { reloadObstacle == nil && recovered && dirty }
    /// Reload and Verify. Before the first text there is only leaving.
    public var canCancelReading: Bool { reading && text != nil }

    var actions: ConflictActions? {
        guard prompt == .conflict else { return nil }
        return ConflictActions(reload: reloadObstacle, overwrite: status == .saving ? .checking : sendObstacle)
    }

    private var allowed: Bool { sendObstacle == nil && !identityMismatch }
    /// While prompt is conflict the text is dirty, so this is Overwrite's rule too.
    public var canSave: Bool { allowed && dirty && status != .saving }
    public var canSaveAndClose: Bool { allowed && (dirty || status == .saving) }
}
