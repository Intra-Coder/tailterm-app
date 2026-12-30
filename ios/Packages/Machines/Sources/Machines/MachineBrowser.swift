import Foundation

public struct MachineListState: Sendable, Equatable {
    public struct SeedIssue: Sendable, Equatable {
        public let name: String
        public let cause: TrustError
    }

    public enum Failure: Sendable, Equatable {
        case noSeeds, noAnswer([String]), vpnOff([String]), trust(TrustError), seedsUnreadable
    }

    public enum Phase: Sendable, Equatable {
        case loading, empty, ready, failed(Failure, hasCache: Bool)
    }

    public internal(set) var search: SearchContext?
    public internal(set) var waiting: SearchWait?
    public internal(set) var stopped: SearchStop?
    public let phase: Phase
    public let seedIssues: [SeedIssue]
    public var changedSeeds: [String] {
        seedIssues.compactMap { issue in
            if case .mismatch = issue.cause { issue.name } else { nil }
        }
    }
    public let source: MachineSource?
    public let age: MachineSource.Age?
    public let machines: [Machine]
    /// What the owner added, by name only, even when a query reported it too.
    /// These stay in sight while nobody can verify the rest.
    public let added: [Machine]
    public let recent: [Machine]
    /// Reported Machines that have no row, because their name has nothing to show.
    public let nameless: Int
    /// Also visible during search, independently of discovery warnings.
    public let manualCondition: RecordCondition
    /// Added names that the disk did not confirm yet. Whoever closes a sheet with one of them loses nothing.
    public let unfinished: Set<String>
    /// The listed Machines among all the recents that are kept, newest first. `recent` is the part
    /// that the list shows; the app icon offers these.
    public internal(set) var lastOpened: [Machine] = []
    public var manualReadFailed: Bool { manualCondition != .intact }
    public var searchable: Bool { machines.count > 8 }

    /// By the whole canonical name, also when the answer repeated it. A short name never stands for another Machine.
    public func isListed(_ name: String) -> Bool {
        machines.contains { $0.id?.name == name || $0.problem == .repeated && $0.magicDNSName == name }
    }
}

/// Window-local state. Render every snapshot, including a refresh that closes search.
public struct MachineBrowser: Sendable {
    public struct Groups: Sendable, Equatable {
        public let phase: MachineListState.Phase
        public let changedSeeds: [String]
        public let recent: [Machine]
        public let online: [Machine]
        public let offlineCount: Int
        public let offline: [Machine]
        /// Reported, and with nothing to connect to. They end the list, whatever the group before them hides.
        public let unavailable: [Machine]
        public let nameless: Int
        public let manualReadFailed: Bool
        public var noneOnline: Bool {
            phase == .ready && !manualReadFailed && online.isEmpty && offlineCount > 0
        }
        public var total: Int { online.count + offlineCount + unavailable.count }
    }

    public enum Content: Sendable, Equatable {
        case groups(Groups)
        case matches(String, [Machine])
    }

    public var offlineExpanded = false
    public private(set) var query: String?

    public init() {}

    public mutating func openSearch(in state: MachineListState) {
        if state.searchable && query == nil { query = "" }
    }

    public mutating func search(_ text: String) {
        if query != nil { query = text }
    }

    public mutating func closeSearch() { query = nil }

    /// Brings a row into sight, whatever the search or a closed group hides.
    public mutating func reveal(_ id: MachineID, in state: MachineListState) {
        closeSearch()
        if state.machines.contains(where: { $0.id == id && $0.status == .offline }) { offlineExpanded = true }
    }

    public mutating func content(for state: MachineListState) -> Content {
        if !state.searchable { closeSearch() }
        if let text = query?.trimmed, !text.isEmpty {
            return .matches(text, state.machines.filter { finds($0) })
        }
        let usable = state.machines.filter { $0.problem == nil }
        let online = usable.filter { $0.status != .offline }
        return .groups(Groups(
            phase: state.phase, changedSeeds: state.changedSeeds, recent: state.recent, online: online,
            offlineCount: usable.count - online.count,
            offline: offlineExpanded ? usable.filter { $0.status == .offline } : [],
            unavailable: state.machines.filter { $0.problem != nil },
            nameless: state.nameless, manualReadFailed: state.manualReadFailed
        ))
    }

    /// Whether the search under way, if any, keeps this Machine. Also for what the list shows beside its rows.
    public func finds(_ machine: Machine) -> Bool {
        guard let text = query?.trimmed else { return true }
        let wanted = folded(text)
        return wanted.isEmpty || folded(machine.name).contains(wanted) || folded(machine.magicDNSName ?? "").contains(wanted)
    }

    /// The row below this one, as the list shows them now. nil when there is none, or when this one is not in sight.
    public func row(after id: MachineID, in state: MachineListState) -> String? {
        var copy = self
        let rows = switch copy.content(for: state) {
        case .groups(let groups): groups.online + groups.offline + groups.unavailable
        case .matches(_, let found): found
        }
        guard let index = rows.firstIndex(where: { $0.id == id }), index + 1 < rows.count else { return nil }
        return rows[index + 1].rowID
    }

    // Same as ListSource.kt: NFD, remove nonspacing marks, then lowercase.
    private func folded(_ text: String) -> String {
        let scalars = text.decomposedStringWithCanonicalMapping.unicodeScalars
        return String(scalars.filter { $0.properties.generalCategory != .nonspacingMark }).lowercased()
    }
}
