import CoreText
import UIKit
import WorkspaceLayout

@MainActor
enum TerminalStyle {
    static let font = UIFont(name: "JetBrainsMono-Regular", size: 12)
        ?? UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    static var cellAdvance: Double? {
        var character: UniChar = 48
        var glyph: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(font as CTFont, &character, &glyph, 1) else { return nil }
        return CTFontGetAdvancesForGlyphs(font as CTFont, .horizontal, &glyph, nil, 1)
    }
}

// One selection per scene. NavigationStack needs Hashable values, while
// WorkspaceLayout owns the origin and the decision about where Back leads.
enum Page: Hashable {
    case machines, session(UInt64), files(UInt64, fromSession: Bool)

    /// The window's one connection, in the place of a Session until Session brings its own.
    static let connection = Page.session(.max)

    static let sidebar: CGFloat = 280
    static let panel: CGFloat = 360

    init(route: Route) {
        switch route {
        case .machines, .remoteScreen: self = .machines
        case .session(let id): self = .session(id)
        case .files(let id, .machines): self = .files(id, fromSession: false)
        case .files(let id, .session): self = .files(id, fromSession: true)
        }
    }

    var machine: UInt64? {
        switch self {
        case .machines: nil
        case .session(let id), .files(let id, _): id
        }
    }

    var route: Route {
        switch self {
        case .machines: .machines
        case .session(let id): .session(id)
        case .files(let id, let fromSession):
            .files(visit: id, origin: fromSession ? .session(id) : .machines)
        }
    }

    var back: Page {
        if case .route(.session(let id)) = Workspace(route: route).back() { return .session(id) }
        return .machines
    }

    var path: [Page] {
        switch self {
        case .machines: []
        default: back == .machines ? [self] : [back, self]
        }
    }

    @MainActor
    func layout(size: CGSize, compact: Bool) -> Placement {
        var workspace = Workspace(route: route)
        return workspace.arrange(Self.metrics(size: size, compact: compact))
    }

    @MainActor
    static func metrics(size: CGSize, compact: Bool) -> WindowMetrics {
        WindowMetrics(
            width: size.width, height: size.height, cellAdvance: TerminalStyle.cellAdvance,
            sidebarWidth: Self.sidebar, panelWidth: Self.panel, compact: compact
        )
    }
}

extension Workspace {
    /// The only way a window changes page. Machines keeps nothing of the page before it.
    mutating func show(_ page: Page) {
        route = page.route
        selection = page.machine
        if page == .machines { focus = nil } else { closeSidebar() }
    }

    /// The page stays to say how it ended, but no Session is there any more to be selected or to
    /// have the keyboard. Which tab comes next is for the Tabs slice.
    mutating func connectionEnded() {
        selection = nil
        focus = nil
    }
}
