import Machines
import Observation
import Shell
import UIKit
import WorkspaceLayout

/// The host supplies the current list and opens the authorized PTY. The tab
/// screen has no Access or Files dependency for starting either operation.
@MainActor
struct SessionTabSource {
    struct Request {
        let tab: UInt64
        let machine: Machine
        let grid: Shell.Grid
        var command: [UInt8] { machine.autoTmux ? SessionCommand.tmux : [] }
    }

    var recordRecent: @MainActor (Machine) async -> Void
    var currentMachine: @MainActor (ConnectionIdentity) async -> Machine?
    var open: @MainActor (Request, @escaping @MainActor (URL) -> Void) async throws -> any LoginTerminal
}

@MainActor @Observable
final class SessionTab: Identifiable {
    enum Status: Equatable {
        case connecting, connected, ended

        var title: String {
            switch self {
            case .connecting: "Conectando"
            case .connected: "Conectada"
            case .ended: "Encerrada"
            }
        }

        var symbol: String {
            switch self {
            case .connecting: "clock"
            case .connected: "circle.fill"
            case .ended: "stop.circle"
            }
        }
    }

    let id: UInt64
    let name: String
    let machineKey: String
    fileprivate(set) var identity: ConnectionIdentity
    fileprivate(set) var machine: Machine
    fileprivate(set) var live: LiveSession?
    fileprivate(set) var approval: URL?
    fileprivate(set) var failure: String?
    fileprivate(set) var status = Status.connecting
    fileprivate(set) var used: UInt64 = 0
    fileprivate var connectionRevision = 0
    @ObservationIgnored fileprivate var attempt: UUID?
    @ObservationIgnored fileprivate var login: Task<Void, Never>?

    init(id: UInt64, machine: Machine) {
        self.id = id
        self.machine = machine
        identity = ConnectionIdentity(machine)
        name = machine.name
        machineKey = machine.rowID
    }

    var warnsBeforeClosing: Bool { status == .connected && !machine.autoTmux }
}

@MainActor @Observable
final class SessionTabWindow {
    fileprivate var workspace = Workspace()
    let terminal = ConnectionWindow()
    @ObservationIgnored weak var scene: UIWindowScene?
    fileprivate(set) var focusMachine: String?
    fileprivate(set) var focusFiles = false
    fileprivate var terminalBesideFiles = false
    @ObservationIgnored fileprivate var metrics: WindowMetrics?

    var route: Route { workspace.route }
    var session: UInt64? { workspace.session }
    var visibleSession: UInt64? {
        switch route {
        case .session(let id): id
        case .files(_, .session(let id)) where terminalBesideFiles: id
        default: nil
        }
    }

    func placement(_ metrics: WindowMetrics) -> Placement {
        var copy = workspace
        return copy.arrange(metrics)
    }
    func openSidebar() { workspace.openSidebar() }
    func closeSidebar() { workspace.closeSidebar() }
    func setFocus(_ focus: Workspace.Focus) { workspace.focus = focus }
    func consumeFocus() { (focusMachine, focusFiles) = (nil, false) }
}

/// One registry per app process. A window reserves its route's Session, even
/// when Files or Remote screen covers it. Only a visible terminal gets a lease.
@MainActor @Observable
final class SessionTabs {
    private(set) var tabs: [SessionTab] = []
    private var windows: [String: SessionTabWindow] = [:]
    private var nextID: UInt64 = 0
    private var clock: UInt64 = 0
    private let source: SessionTabSource

    @ObservationIgnored private var lifecycle: [any NSObjectProtocol] = []

    init(source: SessionTabSource) {
        self.source = source
        for (name, back) in [(UIApplication.didEnterBackgroundNotification, false),
                             (UIApplication.willEnterForegroundNotification, true)] {
            lifecycle.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    for live in self?.tabs.compactMap(\.live) ?? [] { back ? live.resume() : live.suspend() }
                }
            })
        }
        lifecycle.append(NotificationCenter.default.addObserver(forName: UIAccessibility.announcementDidFinishNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { for live in self?.tabs.compactMap(\.live) ?? [] { live.spoke() } }
        })
    }

    isolated deinit { for observer in lifecycle { NotificationCenter.default.removeObserver(observer) } }

    func window(_ id: String) -> SessionTabWindow {
        if let window = windows[id] { return window }
        let window = SessionTabWindow()
        windows[id] = window
        return window
    }

    func closeWindow(_ id: String) {
        guard let window = windows.removeValue(forKey: id) else { return }
        visible(in: window)?.live?.release(window.terminal.id)
    }

    func tab(_ id: UInt64?) -> SessionTab? { tabs.first { $0.id == id } }
    func visible(in window: SessionTabWindow) -> SessionTab? { tab(window.visibleSession) }
    func tabs(for machine: Machine) -> [SessionTab] { tabs.filter { $0.identity.matches(machine) } }

    func listActions(in window: SessionTabWindow) -> SessionListActions {
        SessionListActions(count: tabs.count, mark: { [weak self, weak window] machine in
            guard let self, let window else { return nil }
            let open = tabs(for: machine)
            guard let recent = open.max(by: { $0.used < $1.used }) else { return nil }
            let count = "Sessões (\(open.count))"
            return owner(of: recent).map { $0 !== window } == true ? count + " · Em outra janela" : count
        }, new: { [weak self, weak window] machine in
            if let window { self?.open(machine, in: window, new: true) }
        }, resume: { [weak self, weak window] in
            if let self, let window, let mostRecent { select(mostRecent, in: window) }
        })
    }
    var mostRecent: SessionTab? { tabs.max { $0.used < $1.used } }

    func number(_ tab: SessionTab) -> Int? {
        let matching = tabs.filter { $0.name == tab.name }
        guard matching.count > 1, let index = matching.firstIndex(where: { $0 === tab }) else { return nil }
        return index + 1
    }

    func title(_ tab: SessionTab) -> String {
        number(tab).map { "\(tab.name) · \($0)" } ?? tab.name
    }

    func owner(of tab: SessionTab) -> SessionTabWindow? {
        windows.values.first { $0.session == tab.id }
    }

    func open(_ machine: Machine, in window: SessionTabWindow, new: Bool = false) {
        guard machine.id != nil, contains(window) else { return }
        if !new, let recent = tabs(for: machine).max(by: { $0.used < $1.used }) {
            select(recent, in: window)
            let record = source.recordRecent
            Task { await record(machine) }
            return
        }
        nextID += 1
        let tab = SessionTab(id: nextID, machine: machine)
        tabs.append(tab)
        select(tab, in: window)
        start(tab, reconnecting: false)
    }

    func select(_ tab: SessionTab, in window: SessionTabWindow) {
        guard self.tab(tab.id) === tab, contains(window) else { return }
        if let other = owner(of: tab), other !== window {
            touch(tab)
            ConnectionScenes.show(other.scene) {}
            return
        }
        tab.live?.keepsKeyboardClosed = false
        if window.visibleSession == tab.id { touch(tab) }
        show(.session(tab.id), in: window)
        window.closeSidebar()
    }

    func show(_ route: Route, in window: SessionTabWindow) {
        guard contains(window) else { return }
        if case .session(let id) = route, let tab = tab(id),
           let other = owner(of: tab), other !== window { return }
        if case .files(_, .session(let id)) = route, let tab = tab(id),
           let other = owner(of: tab), other !== window { return }
        let before = visible(in: window)
        let previous = window.route
        window.workspace.route = route
        if let metrics = window.metrics {
            window.terminalBesideFiles = window.workspace.arrange(metrics).files == .besideTerminal
        }
        window.workspace.selection = window.session
        if previous != route {
            switch route {
            case .machines: window.workspace.focus = .machines
            case .session: window.workspace.focus = .terminal
            case .files where window.visibleSession == nil: window.workspace.focus = .files
            case .files, .remoteScreen: break
            }
        }
        refresh(window, leaving: before)
    }

    func arrange(_ metrics: WindowMetrics, in window: SessionTabWindow) {
        let before = visible(in: window)
        window.metrics = metrics
        let layout = window.workspace.arrange(metrics)
        window.terminalBesideFiles = layout.files == .besideTerminal
        refresh(window, leaving: before)
    }

    func back(in window: SessionTabWindow) {
        if case .route(let route) = window.workspace.back() {
            show(route, in: window)
        }
    }

    /// The host calls this once the destination scene exists. No login is opened.
    func move(_ tab: SessionTab, to destination: SessionTabWindow) {
        guard self.tab(tab.id) === tab, contains(destination) else { return }
        if let previous = owner(of: tab), previous !== destination {
            let before = visible(in: previous)
            previous.workspace.sessionClosed(tab.id, next: nil, nextOnSameMachine: nil)
            refresh(previous, leaving: before)
        }
        select(tab, in: destination)
    }

    func reconnect(_ tab: SessionTab) {
        guard self.tab(tab.id) === tab, tab.status == .ended else { return }
        start(tab, reconnecting: true)
    }

    func cancelApproval(_ tab: SessionTab) {
        guard self.tab(tab.id) === tab, tab.approval != nil else { return }
        if tab.live == nil {
            remove(tab, reason: .approvalCancelled)
        } else {
            cancel(tab)
            tab.status = .ended
            tab.failure = "A aprovação foi cancelada."
            if let window = owner(of: tab), window.visibleSession == tab.id {
                show(.machines, in: window)
                window.focusMachine = tab.machineKey
            }
        }
    }

    func close(_ tab: SessionTab) { remove(tab, reason: .closed) }

    func disconnect(_ tab: SessionTab) {
        guard tab.status != .ended else { return }
        remove(tab, reason: .vanished)
    }

    struct Disconnection {
        fileprivate let targets: [(tab: SessionTab, revision: Int)]
        let needsConfirmation: Bool
        var count: Int { targets.count }
    }

    func disconnection() -> Disconnection? {
        let live = tabs.filter { $0.status != .ended }
        guard live.count >= 2 else { return nil }
        return Disconnection(targets: live.map { ($0, $0.connectionRevision) },
                             needsConfirmation: live.contains { !$0.machine.autoTmux })
    }

    func disconnect(_ request: Disconnection) {
        for (tab, revision) in request.targets where tab.connectionRevision == revision { disconnect(tab) }
    }

    private func contains(_ window: SessionTabWindow) -> Bool { windows.values.contains { $0 === window } }

    private func touch(_ tab: SessionTab) {
        clock += 1
        tab.used = clock
    }

    private func refresh(_ window: SessionTabWindow, leaving before: SessionTab?) {
        let after = visible(in: window)
        guard before !== after else { return }
        before?.live?.release(window.terminal.id)
        guard let after else { return }
        touch(after)
        after.live?.take(window.terminal.id)
    }

    private func start(_ tab: SessionTab, reconnecting: Bool) {
        cancel(tab)
        tab.connectionRevision += 1
        tab.status = .connecting
        tab.failure = nil
        let attempt = UUID()
        tab.attempt = attempt
        tab.login = Task { [weak self, weak tab, source] in
            guard let tab else { return }
            let machine = reconnecting ? await source.currentMachine(tab.identity) : tab.machine
            guard tab.attempt == attempt else { return }
            guard let machine, tab.identity.matches(machine) else {
                tab.attempt = nil
                tab.login = nil
                tab.status = .ended
                tab.failure = "A máquina não está disponível na lista."
                return
            }
            tab.machine = machine
            await source.recordRecent(machine)
            guard tab.attempt == attempt else { return }
            do {
                let terminal = try await source.open(.init(tab: tab.id, machine: machine, grid: tab.live?.terminalGrid ?? Shell.Grid())) { [weak tab] url in
                    guard let tab, tab.attempt == attempt else { return }
                    tab.approval = url
                }
                guard let self, tab.attempt == attempt else {
                    await terminal.close()
                    return
                }
                tab.attempt = nil
                tab.approval = nil
                tab.login = nil
                tab.machine = machine
                tab.status = .connected
                if let live = tab.live {
                    live.reconnect(terminal, machine: machine)
                } else {
                    tab.live = LiveSession(machine, terminal, onEnd: { [weak self, weak tab] reason in
                        guard let self, let tab else { return }
                        self.ended(tab, reason: reason)
                    })
                }
                if let window = self.owner(of: tab), window.visibleSession == tab.id {
                    tab.live?.take(window.terminal.id)
                }
            } catch {
                guard tab.attempt == attempt else { return }
                tab.login = nil
                tab.attempt = nil
                tab.approval = nil
                tab.failure = "A conexão não abriu. Verifique a rede e tente novamente."
                tab.status = .ended
            }
        }
    }

    private func ended(_ tab: SessionTab, reason: EndReason) {
        guard self.tab(tab.id) === tab else { return }
        if tab.live?.isClosed == true {
            remove(tab, reason: reason == .remoteExit(0) ? .exited : .vanished)
        } else {
            tab.status = .ended
        }
    }

    private func cancel(_ tab: SessionTab) {
        tab.attempt = nil
        tab.login?.cancel()
        tab.login = nil
        tab.approval = nil
    }

    private func remove(_ tab: SessionTab, reason: TabRemoval) {
        guard self.tab(tab.id) === tab else { return }
        let scenes = windows.keys.sorted().compactMap { windows[$0] }
        var layouts = scenes.map(\.workspace)
        Workspace.tabRemoved(tab.id, reason, tabs: tabs.map { OpenTab(session: $0.id, machine: $0.machineKey) }, windows: &layouts)
        let before = scenes.map { visible(in: $0) }
        cancel(tab)
        tabs.removeAll { $0 === tab }
        for (index, window) in scenes.enumerated() {
            let lostSession = window.session == tab.id
            let focus = window.workspace.focus
            window.workspace = layouts[index]
            if lostSession, window.session == nil {
                if window.route == .machines { window.focusMachine = tab.machineKey }
                if case .files = window.route, focus == .terminal { window.focusFiles = true }
            }
            if lostSession, before[index]?.id != window.visibleSession {
                visible(in: window)?.live?.keepsKeyboardClosed = true
            }
            refresh(window, leaving: before[index])
        }
        if let live = tab.live, !live.hasEnded { live.disconnect() }
    }
}
