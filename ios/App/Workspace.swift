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
    case machines, session(UInt64), files(UInt64, fromSession: Bool, origin: UInt64? = nil)

    /// The route used by the hosted tests of the Access presentation.
    static let connection = Page.session(.max)

    static let sidebar: CGFloat = 280
    static let panel: CGFloat = 360

    init(route: Route) {
        switch route {
        case .machines, .remoteScreen: self = .machines
        case .session(let id): self = .session(id)
        case .files(let id, .machines): self = .files(id, fromSession: false)
        case .files(let id, .session(let tab)): self = .files(id, fromSession: true, origin: tab == id ? nil : tab)
        }
    }

    var machine: UInt64? {
        switch self {
        case .machines: nil
        case .session(let id), .files(let id, _, _): id
        }
    }

    var route: Route {
        switch self {
        case .machines: .machines
        case .session(let id): .session(id)
        case .files(let id, let fromSession, let tab):
            .files(visit: id, origin: fromSession ? .session(tab ?? id) : .machines)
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

    /// Clear the selection of a standalone Access presentation when it ends.
    mutating func connectionEnded() {
        selection = nil
        focus = nil
    }
}

/// Owns the visit across changes of page and layout in one window.
@MainActor @Observable
final class WorkspaceNavigation {
    private var initialWorkspace: Workspace
    private let inactiveConnection = ConnectionWindow()
    let tabs: SessionTabs?
    private(set) var tabWindow: SessionTabWindow?
    private(set) var files: FilePresentation?
    private var visit = UInt64.max

    #if TAILTERMTEST
    convenience init(_ page: Page) { self.init(page, tabs: nil) }
    #endif

    init(_ page: Page, tabs: SessionTabs?) {
        var initial = Workspace(route: page.route)
        initial.selection = page.machine
        initialWorkspace = initial
        self.tabs = tabs
        if let tabs {
            let window = tabs.window(UUID().uuidString)
            window.workspace = initial
            tabWindow = window
        }
    }

    var workspace: Workspace {
        get { tabWindow?.workspace ?? initialWorkspace }
        set {
            if let tabWindow { tabWindow.workspace = newValue }
            else { initialWorkspace = newValue }
        }
    }

    var tab: SessionTab? { tabs?.tab(tabWindow?.session) }
    var connection: ConnectionWindow { tab?.presentation ?? inactiveConnection }

    func attach(_ scene: UIWindowScene) {
        if let tabs {
            let window = ConnectionScenes.shared.keep(scene, tabs: tabs, preferred: tabWindow)
            tabWindow = window
            nameScene()
            if let activity = scene.session.stateRestorationActivity {
                ConnectionScenes.shared.receive(activity, tabs: tabs, in: window)
            }
        } else {
            ConnectionScenes.shared.keep(scene, for: connection)
        }
    }

    func nameScene() {
        guard let scene = tabWindow?.scene else { return }
        scene.title = switch workspace.route {
        case .machines: "Máquinas"
        case .session: tab.map { "\($0.name) · Sessão" } ?? "Sessão"
        case .files:
            files?.login.window.machine.map { "\($0.name) · Arquivos" } ?? "Arquivos"
        case .remoteScreen: "Tela remota"
        }
    }

    func arrange(_ metrics: WindowMetrics) {
        if let tabs, let tabWindow { tabs.arrange(metrics, in: tabWindow) }
        else { _ = workspace.arrange(metrics) }
    }

    /// The entry for a card, a recent, or an app-icon shortcut.
    func openOrResume(_ machine: Machine) { open(machine, new: false) }

    func newSession(_ machine: Machine) { open(machine, new: true) }

    private func open(_ machine: Machine, new: Bool) {
        guard let tabs, let tabWindow else { return }
        let previous = tabWindow.session
        tabs.open(machine, in: tabWindow, new: new)
        if previous != tabWindow.session, files?.isFor(machine) != true { closeFiles() }
    }

    func show(_ tab: SessionTab) {
        guard let tabs, let tabWindow else { return }
        let previous = tabWindow.session
        tabs.resume(tab, in: tabWindow)
        if previous != tabWindow.session, files?.isFor(tab.machine) != true { closeFiles() }
    }

    var visibleFiles: FilePresentation? { Page(route: workspace.route).showsFiles ? files : nil }

    /// Files owns the list selection whenever its visit is visible, including beside the terminal.
    var listWindow: ConnectionWindow { visibleFiles?.login.window ?? connection }

    func darkTop(sidebar: Placement.Sidebar) -> Bool {
        if let tab, tab.live == nil { return false }
        if Page(route: workspace.route) == .connection && connection.displayedSession == nil { return false }
        return WorkspacePalette.light.lightSystemIcons(on: workspace.route, sidebar: sidebar, fullScreenImage: false)
    }

    @discardableResult
    func browse(_ machine: Machine, services: MachineServices) -> FilePresentation? {
        guard machine.mark != nil else { return nil }
        if tabs != nil {
            let origin = tab.flatMap { $0.identity.matches(machine) ? $0.id : nil }
            if let files, files.canResume(on: machine) {
                select(.files(visit, fromSession: origin != nil, origin: origin))
                return files
            }
            guard let next = FilePresentation(machine, services: services) else { return nil }
            closeFiles()
            files = next
            visit -= 1
            var terminal = origin
            #if TAILTERMTEST && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-sample-files-panel") { terminal = visit }
            #endif
            select(.files(visit, fromSession: terminal != nil, origin: terminal))
            next.model.send(.start)
            return next
        }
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

    /// Closing the tab removes the terminal from the return path of the visible visit.
    func closeTab(_ live: LiveSession) {
        guard live.hasEnded, connection.displayedSession === live else { return }
        Sessions.shared.remove(live)
        if visibleFiles == nil { closeFiles() }
        connection.leave()
        workspace.sessionClosed(.max, next: nil, nextOnSameMachine: nil)
    }

    /// Opening the sidebar from the terminal leaves the adjacent visit where it is.
    func seeMachines(from window: ConnectionWindow, sidebar: Placement.Sidebar) {
        if sidebar == .stack || window !== connection || visibleFiles == nil {
            select(Page(route: workspace.list(sidebar)))
        }
        workspace.openSidebar()
    }

    func notice(in window: ConnectionWindow, rows: [Machine], services: MachineServices) -> AddressNotice? {
        guard services.access != nil, window.isInDoubt, let machine = window.machine, let attempt = window.attemptID else { return nil }
        return AddressNotice(machine, rows: rows) { [weak self, weak window] in
            Task { @MainActor in
                let current = await services.list.state.machines
                guard let self, let window, window.isCurrent(attempt), window.isInDoubt else { return }
                guard let row = current.first(where: { $0.id == machine.id && $0.mark != nil }) else {
                    if let notice = AddressNotice(machine, rows: current, connect: {}) { window.updateNotice(notice.ending) }
                    return
                }
                if let tab = self.tab, let tabs = self.tabs, window === tab.presentation {
                    tabs.reconnect(tab, confirmed: row)
                } else if self.tabs == nil, window === self.connection {
                    window.connect(row, user: services.user(row), access: services.access, trust: services.trust,
                                   again: true, replacing: window.session, fromNotice: true)
                } else if let files = self.visibleFiles, window === files.login.window {
                    files.reopen(row)
                }
            }
        }
    }

    /// The caller can keep the visit when switching to the same Machine's Session.
    @discardableResult
    func select(_ page: Page, keepingFiles: Bool = false) -> String? {
        let returning = page == .machines ? files?.row : nil
        if let tabs, let tabWindow {
            if !page.showsFiles && !keepingFiles { closeFiles() }
            tabs.show(page.route, in: tabWindow)
            return returning
        }
        if !page.showsFiles && !(page == .connection && keepingFiles) { closeFiles() }
        if page != .connection && page.back != .connection { connection.leave() }
        workspace.show(page)
        return returning
    }

    /// Both panes can stay open after the warning. A hidden visit keeps its open folder
    /// behind the Session; without one it has no page to return to.
    func dismissMismatch(_ mismatch: ConnectionWindow.Mismatch, in window: ConnectionWindow,
                         terminalBesideFiles: Bool) -> String? {
        guard window.dismissMismatch(mismatch) else { return nil }
        if window === connection {
            if window.isInDoubt || mismatch.wasOpen || terminalBesideFiles || files != nil { return nil }
        } else if visibleFiles?.login.window === window {
            if window.isInDoubt || visibleFiles?.model.state.folder != nil { return nil }
        } else {
            if let files, files.login.window === window, files.model.state.folder == nil { closeFiles() }
            return nil
        }
        return select(Page(route: workspace.route).back)
    }

    /// A hidden visit has its own link, so a Session that did not connect leaves it. Desconectar ends both.
    func connectionEnded() {
        guard Page(route: workspace.route) == .connection else { return }
        // Only Desconectar ends without selecting the Machine.
        if case .ended(let ending) = connection.phase, !ending.selectsMachine { closeFiles() }
        workspace.connectionEnded()
    }

    func disconnect(_ live: LiveSession) {
        select(.connection)
        live.disconnect()
    }
}
