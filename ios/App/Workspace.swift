import CoreText
import Machines
import Observation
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

    var showsFiles: Bool {
        if case .files = self { return true }
        return false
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

/// Owns the visit across changes of page and layout in one window.
@MainActor @Observable
final class WorkspaceNavigation {
    var workspace: Workspace
    let connection = ConnectionWindow()
    private(set) var files: FilePresentation?

    init(_ page: Page) {
        workspace = Workspace(route: page.route)
        workspace.selection = page.machine
    }

    var visibleFiles: FilePresentation? { Page(route: workspace.route).showsFiles ? files : nil }

    @discardableResult
    func browse(_ machine: Machine, services: MachineServices) -> FilePresentation? {
        guard machine.mark != nil else { return nil }
        connection.addressChoice = nil
        SessionRow(machine).endedAddress?.addressChoices.removeAll()
        let fromSession = connection.session?.isOf(machine) == true
        if let files, files.canResume(on: machine) {
            select(.files(fromSession ? .max : 1, fromSession: fromSession))
            return files
        }
        guard let next = FilePresentation(machine, services: services) else { return nil }
        closeFiles()
        files = next
        var example = false
        #if TAILTERMTEST && targetEnvironment(simulator)
        example = ProcessInfo.processInfo.arguments.contains("-sample-files-panel")
        #endif
        select(.files(fromSession ? .max : 1, fromSession: fromSession || example))
        next.model.send(.start)
        return next
    }

    func closeFiles() {
        guard let files else { return }
        files.login.window.leave()
        files.model.close()
        self.files = nil
    }

    /// Ver máquinas keeps the request on the list even when the originating visit closes.
    func showChoices(_ page: Page) {
        let choice = (visibleFiles?.login.window ?? connection).addressChoice
        select(page)
        connection.addressChoice = choice
    }

    /// The caller can keep the visit when switching to the same Machine's Session.
    @discardableResult
    func select(_ page: Page, keepingFiles: Bool = false) -> String? {
        let returning = page == .machines ? files?.row : nil
        if !page.showsFiles && !(page == .connection && keepingFiles) { closeFiles() }
        if page != .connection && page.back != .connection { connection.leave() }
        workspace.show(page)
        return returning
    }

    /// Both panes can stay open after the warning. A hidden visit whose warning
    /// is closed has no page to return to.
    func dismissMismatch(_ mismatch: ConnectionWindow.Mismatch, in window: ConnectionWindow,
                         terminalBesideFiles: Bool) -> String? {
        guard window.dismissMismatch(mismatch) else { return nil }
        if window === connection {
            if mismatch.wasOpen || terminalBesideFiles { return nil }
        } else if visibleFiles?.login.window === window {
            if visibleFiles?.model.state.folder != nil { return nil }
        } else {
            if files?.login.window === window { closeFiles() }
            return nil
        }
        return select(Page(route: workspace.route).back)
    }

    func connectionEnded() {
        guard Page(route: workspace.route) == .connection else { return }
        closeFiles()
        workspace.connectionEnded()
    }

    func disconnect(_ live: LiveSession) {
        select(.connection)
        live.disconnect()
    }
}
