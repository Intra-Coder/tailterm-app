/// Width before terminal padding. Height is the window height, including space
/// occupied by the keyboard, toolbar and extra keys. All measurements are in points.
public struct WindowMetrics: Sendable {
    public var width, height, cellAdvance, sidebarWidth, panelWidth: Double?
    public var compact: Bool

    public init(width: Double?, height: Double?, cellAdvance: Double?,
                sidebarWidth: Double?, panelWidth: Double?, compact: Bool) {
        self.width = width
        self.height = height
        self.cellAdvance = cellAdvance
        self.sidebarWidth = sidebarWidth
        self.panelWidth = panelWidth
        self.compact = compact
    }
}

public enum Route: Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        case machines, session(UInt64)
    }
    case machines, session(UInt64), files(visit: UInt64, origin: Origin)
    case remoteScreen(visit: UInt64)
}

public struct Placement: Equatable, Sendable {
    public enum Sidebar: Equatable, Sendable {
        case stack, overlay(open: Bool), fixed
    }
    public enum Files: Equatable, Sendable {
        case hidden, besideTerminal, replacingTerminal
    }
    public let sidebar: Sidebar
    public let files: Files
    public let terminalColumns: Int?
}

public struct Workspace: Sendable {
    public var route: Route {
        didSet {
            guard route != oldValue else { return }
            if overlayChoice == false { overlayChoice = nil }
            if case .remoteScreen = route {
                // A new attempt at the Remote screen still covers the same center.
                if case .remoteScreen = oldValue { return }
                remoteOrigin = oldValue
            } else {
                remoteOrigin = .machines
            }
        }
    }

    private(set) var remoteOrigin: Route = .machines
    public enum Focus: Sendable { case machines, terminal, files }
    public var focus: Focus?
    public var selection: UInt64?

    private var size: (width: Double, height: Double)?
    // nil follows the route default. Only an explicit opening survives navigation.
    private var overlayChoice: Bool?

    public mutating func closeSidebar() {
        overlayChoice = false
    }

    /// The Remote screen has no sidebar, so there an opening is ignored instead of kept for later.
    public mutating func openSidebar() {
        if case .remoteScreen = route { return }
        overlayChoice = true
    }

    public init(route: Route = .machines) {
        self.route = route
    }

    /// The route behind the Remote screen, or the route itself.
    private var center: Route {
        if case .remoteScreen = route { remoteOrigin } else { route }
    }

    /// The Session this window shows, or goes back to from Files or the Remote screen.
    public var session: UInt64? {
        switch center {
        case .session(let id), .files(_, .session(let id)): id
        default: nil
        }
    }

    /// Call once when a tab goes away, never merely when its Session ends.
    /// `tabs` is the order on screen with the removed tab still in it, `windows` every open window.
    /// No window receives a Session that another one holds.
    public static func tabRemoved(_ id: UInt64, _ removal: TabRemoval, tabs: [OpenTab],
                                  windows: inout [Workspace]) {
        let machine = tabs.first { $0.session == id }?.machine
        let sameMachine = tabs.filter { $0.machine == machine }
        for index in windows.indices where windows[index].session != id {
            windows[index].sessionClosed(id, next: nil, nextOnSameMachine: nil)
        }
        let holders = windows.indices.filter { windows[$0].session == id }
        // The window whose center was the tab chooses before Files opened from it.
        let centers = holders.filter { windows[$0].center == .session(id) }
        for index in centers + holders.filter({ !centers.contains($0) }) {
            // Read again each time: the previous window may have just taken a Session.
            let elsewhere = Set(windows.indices.filter { $0 != index }.compactMap { windows[$0].session })
            windows[index].sessionClosed(
                id, next: tabs.replacement(for: id, after: removal, shownElsewhere: elsewhere),
                nextOnSameMachine: sameMachine.replacement(for: id, after: removal, shownElsewhere: elsewhere)
            )
        }
    }

    /// Applies to one window replacements already chosen for it. They differ between windows,
    /// so `tabRemoved` is the way to choose them. A window that does not hold this Session
    /// only forgets a selection of it.
    public mutating func sessionClosed(_ id: UInt64, next: UInt64?, nextOnSameMachine: UInt64?) {
        guard session == id else {
            if selection == id { selection = nil }
            return
        }
        let replacement: UInt64?
        let changed: Route
        if case .files(let visit, _) = center {
            replacement = nextOnSameMachine
            changed = .files(visit: visit, origin: replacement.map(Route.Origin.session) ?? .machines)
        } else {
            replacement = next
            changed = replacement.map(Route.session) ?? .machines
        }

        if case .remoteScreen = route { remoteOrigin = changed } else { route = changed }
        if selection == id { selection = replacement }
        if changed == .machines {
            selection = nil
            focus = nil
        } else if replacement == nil, focus == .terminal {
            // Files keeps the center and its own focus. Only the terminal is gone.
            focus = nil
        }
    }

    public mutating func arrange(_ metrics: WindowMetrics) -> Placement {
        let (showsFiles, hasSession) = switch route {
        case .session: (false, true)
        case .files(_, .session): (true, true)
        case .files(_, .machines): (true, false)
        case .machines, .remoteScreen: (false, false)
        }

        let fallback = Placement(sidebar: .stack, files: showsFiles ? .replacingTerminal : .hidden,
                                 terminalColumns: nil)
        guard let width = metrics.width, width.isFinite, width > 0,
              let height = metrics.height, height.isFinite, height > 0,
              let advance = metrics.cellAdvance, advance.isFinite, advance > 0,
              let sidebar = metrics.sidebarWidth, sidebar.isFinite, sidebar > 0,
              let panel = metrics.panelWidth, panel.isFinite, panel > 0
        else { return fallback }

        // Eight points of padding at each edge of the terminal (design §2.1).
        let available = width - 16
        func columns(_ space: Double) -> Int? {
            Int(exactly: (space / advance).rounded(.down))
        }
        guard let full = columns(available), full > 0 else { return fallback }

        if let size, size.width != width || size.height != height { overlayChoice = nil }
        size = (width, height)
        if metrics.compact {
            return Placement(sidebar: .stack, files: fallback.files,
                             terminalColumns: hasSession && !showsFiles ? full : nil)
        }

        if case .remoteScreen = route {
            return Placement(sidebar: .overlay(open: false), files: .hidden, terminalColumns: nil)
        }

        // Keep Files beside the Session when possible, releasing the sidebar first.
        let beside = showsFiles && hasSession && (columns(available - panel) ?? 0) >= 60
        let remaining = beside ? available - panel : available
        let fixed = (columns(remaining - sidebar) ?? 0) >= 80
        let visible = hasSession && (!showsFiles || beside)
        return Placement(
            sidebar: fixed ? .fixed : .overlay(open: overlayChoice ?? (route == .machines)),
            files: beside ? .besideTerminal : fallback.files,
            terminalColumns: visible ? columns(fixed ? remaining - sidebar : remaining) : nil
        )
    }
}
