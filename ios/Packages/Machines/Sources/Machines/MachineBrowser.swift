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
    public let recent: [Machine]
    /// Also visible during search, independently of discovery warnings.
    public let manualReadFailed: Bool
    public var searchable: Bool { machines.count > 8 }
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
        public let manualReadFailed: Bool
        public var noneOnline: Bool {
            phase == .ready && !manualReadFailed && online.isEmpty && offlineCount > 0
        }
        public var total: Int { online.count + offlineCount }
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

    public mutating func content(for state: MachineListState) -> Content {
        if !state.searchable { closeSearch() }
        if let text = query?.trimmed, !text.isEmpty {
            let wanted = folded(text)
            return .matches(text, state.machines.filter { wanted.isEmpty || folded($0.name).contains(wanted) })
        }
        let online = state.machines.filter { $0.status != .offline }
        return .groups(Groups(
            phase: state.phase, changedSeeds: state.changedSeeds, recent: state.recent, online: online,
            offlineCount: state.machines.count - online.count,
            offline: offlineExpanded ? state.machines.filter { $0.status == .offline } : [],
            manualReadFailed: state.manualReadFailed
        ))
    }

    // Same as ListSource.kt: NFD, remove nonspacing marks, then lowercase.
    private func folded(_ text: String) -> String {
        let scalars = text.decomposedStringWithCanonicalMapping.unicodeScalars
        return String(scalars.filter { $0.properties.generalCategory != .nonspacingMark }).lowercased()
    }
}
