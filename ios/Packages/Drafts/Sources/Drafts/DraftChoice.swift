/// What reached the disk when a person chose among copies. An error thrown by
/// choose is proof that nothing was written or removed.
public enum DraftChoice: Sendable, PrivateValue {
    case done(DraftOpen)
    /// Stored, but some of the other copies are still there. All copies, read again.
    case leftovers(ChosenCopy, [Draft], DraftError)
    /// Stored and alone. Only the final reading failed.
    case unread(ChosenCopy, DraftError)
    /// The disk could not be read after a failure. Any step may have happened.
    case unknown(ChosenCopy, DraftError)
}

/// The record a choice writes. In an unknown result it may not exist.
public struct ChosenCopy: Sendable, PrivateValue {
    public let origin: DraftOrigin
    public let edit: Edit
    public let pending: PendingRef?

    public init(origin: DraftOrigin, edit: Edit, pending: PendingRef?) {
        self.origin = origin
        self.edit = edit
        self.pending = pending
    }
}

extension DraftChoice {
    func complete() throws(DraftError) -> DraftOpen {
        switch self {
        case .done(let opening): return opening
        case .leftovers(_, _, let error), .unread(_, let error), .unknown(_, let error): throw error
        }
    }
}
