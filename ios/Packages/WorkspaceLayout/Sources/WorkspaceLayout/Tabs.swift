/// An open tab, in the order the tabs appear. An ended Session keeps its tab.
public struct OpenTab: Equatable, Sendable {
    public let session: UInt64
    /// Whatever identifies the Machine in the app. Only compared for equality.
    public let machine: String

    public init(session: UInt64, machine: String) {
        self.session = session
        self.machine = machine
    }
}

public enum TabRemoval: Sendable {
    /// The owner closed the tab.
    case closed
    /// The owner cancelled the Approval of the tab's first connection, so there is nothing to show.
    /// Cancelling it on a reconnect keeps the tab and is not a removal.
    case approvalCancelled
    /// The remote shell exited successfully, returning its window to Machines.
    case exited
    /// The tab went away without the owner closing it.
    case vanished
}

extension [OpenTab] {
    /// The Session that takes the place of `id`, which must still be in the list. A closed tab gives
    /// way to the next one, or to the previous one at the end, skipping those shown elsewhere.
    public func replacement(for id: UInt64, after removal: TabRemoval,
                            shownElsewhere: Set<UInt64> = []) -> UInt64? {
        func free(_ tab: OpenTab) -> Bool {
            tab.session != id && !shownElsewhere.contains(tab.session)
        }
        switch removal {
        case .approvalCancelled, .exited: return nil
        case .vanished: return last(where: free)?.session
        case .closed:
            guard let index = firstIndex(where: { $0.session == id }) else { return nil }
            return (self[index...].first(where: free) ?? self[..<index].last(where: free))?.session
        }
    }
}
