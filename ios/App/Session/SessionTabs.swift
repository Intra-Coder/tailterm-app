import Access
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
        let presentation: ConnectionWindow
        let live: LiveSession?
        var command: [UInt8] { machine.autoTmux ? SessionCommand.tmux : [] }
    }

    var recordRecent: @MainActor (Machine) async -> Void
    var currentMachine: @MainActor (ConnectionIdentity) async -> Reopening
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
    var name: String { identity.opened.name }
    var machineKey: String { identity.opened.rowID }
    let presentation = ConnectionWindow()
    fileprivate(set) var identity: ConnectionIdentity
    fileprivate(set) var machine: Machine
    fileprivate(set) var live: LiveSession?
    fileprivate(set) var approval: URL?
    fileprivate(set) var failure: String?
    fileprivate(set) var status = Status.connecting
    fileprivate(set) var used: UInt64 = 0
    fileprivate var connectionRevision = 0
    @ObservationIgnored fileprivate var attempt: UUID?
    @ObservationIgnored fileprivate var addressChoice: Machine?
    @ObservationIgnored fileprivate var login: Task<Void, Never>?

    init(id: UInt64, machine: Machine) {
        self.id = id
        self.machine = machine
        identity = ConnectionIdentity(machine)
    }

    var warnsBeforeClosing: Bool { status == .connected && !machine.autoTmux }

    fileprivate func isFor(_ row: Machine) -> Bool {
        identity.matches(row) && identity.opened.mark == row.mark
    }
}

@MainActor @Observable
final class SessionTabWindow {
    var workspace = Workspace()
    let inputScene = SceneID()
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
    static let product = SessionTabs(source: .services { await MachineServices.process.value })
    private(set) var tabs: [SessionTab] = []
    private var windows: [String: SessionTabWindow] = [:]
    private var nextID: UInt64 = 0
    private var clock: UInt64 = 0
    private let source: SessionTabSource
    @ObservationIgnored private var recent: Task<Reopening, Never>?
    @ObservationIgnored private var trustObservation: TrustObservation?
    @ObservationIgnored private var away = false

    @ObservationIgnored private var lifecycle: [any NSObjectProtocol] = []

    init(source: SessionTabSource) {
        self.source = source
        away = UIApplication.shared.applicationState == .background
        for (name, back) in [(UIApplication.didEnterBackgroundNotification, false),
                             (UIApplication.willEnterForegroundNotification, true)] {
            lifecycle.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if back { self?.willEnterForeground() }
                    else { self?.didEnterBackground() }
                }
            })
        }
        lifecycle.append(NotificationCenter.default.addObserver(forName: UIAccessibility.announcementDidFinishNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { for live in self?.tabs.compactMap(\.live) ?? [] { live.spoke() } }
        })
    }

    isolated deinit { for observer in lifecycle { NotificationCenter.default.removeObserver(observer) } }

    func didEnterBackground() {
        away = true
        for live in tabs.compactMap(\.live) { live.suspend() }
    }

    func willEnterForeground() {
        away = false
        for live in tabs.compactMap(\.live) { live.resume() }
    }

    func window(_ id: String, preferred: SessionTabWindow? = nil) -> SessionTabWindow {
        if let preferred, let key = windows.first(where: { $0.value === preferred })?.key, key != id {
            windows[key] = nil
        }
        if let window = windows[id] { return window }
        let window = preferred ?? SessionTabWindow()
        windows[id] = window
        return window
    }

    func closeWindow(_ id: String) {
        guard let window = windows.removeValue(forKey: id) else { return }
        visible(in: window)?.live?.release(window.inputScene)
    }

    func tab(_ id: UInt64?) -> SessionTab? { tabs.first { $0.id == id } }
    func visible(in window: SessionTabWindow) -> SessionTab? { tab(window.visibleSession) }
    func tabs(for machine: Machine) -> [SessionTab] {
        tabs.filter { $0.isFor(machine) }
    }

    func follow(_ rows: [Machine]) {
        for tab in tabs {
            tab.identity.follow(rows)
            tab.live?.follow(rows)
        }
    }

    var machines: [MachineID] { tabs.filter { $0.status != .ended }.compactMap { $0.machine.id } }

    func observeRemoval(in trust: TrustStore) {
        trustObservation?.cancel()
        trustObservation = trust.observe { [weak self] event in
            guard case .removed(let id) = event else { return }
            Task { @MainActor in
                for tab in self?.tabs ?? [] where tab.machine.id == id {
                    guard let self else { return }
                    if let live = tab.live, !live.hasEnded { live.removed(id) }
                    self.remove(tab, reason: .vanished)
                }
            }
        }
    }

    func outside(_ rows: [Machine]) -> [SessionTab] {
        tabs.filter { !hasRow(for: $0, in: rows) }
    }

    func hasOptions(for tab: SessionTab, in list: MachineListState?) -> Bool {
        guard let list, list.phase != .loading || !list.machines.isEmpty else { return true }
        return hasRow(for: tab, in: list.machines)
    }

    private func hasRow(for tab: SessionTab, in rows: [Machine]) -> Bool {
        rows.contains { $0.mark != nil && tab.isFor($0) }
    }

    func listActions(in window: SessionTabWindow) -> SessionListActions {
        SessionListActions(count: tabs.count, mark: { [weak self, weak window] machine in
            guard let self, let window else { return nil }
            let open = tabs(for: machine)
            guard let recent = open.max(by: { $0.used < $1.used }) else { return nil }
            let count = "Sessões (\(open.count))"
            return owner(of: recent).map { $0 !== window } == true ? count + " · Em outra janela" : count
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
            _ = record { .open(machine) }
            return
        }
        nextID += 1
        let tab = SessionTab(id: nextID, machine: machine)
        tabs.append(tab)
        select(tab, in: window)
        start(tab, after: record { .open(machine) })
    }

    func resume(_ tab: SessionTab, in window: SessionTabWindow) {
        guard self.tab(tab.id) === tab, contains(window) else { return }
        let machine = tab.identity.machine
        _ = record { .open(machine) }
        select(tab, in: window)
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

    /// The Access question belongs to its tab, including while its window
    /// is showing another tab or Files is waiting for the same key.
    func showAsker(_ id: UUID, from caller: UUID, scene: UIWindowScene?,
                   failed: @escaping @MainActor () -> Void) -> Bool {
        guard let asker = tabs.first(where: { $0.presentation.scene == id }) else { return false }
        let source = tabs.first(where: { $0.presentation.scene == caller }).flatMap { owner(of: $0) }
            ?? windows.values.first { scene != nil && $0.scene === scene }
        guard let destination = owner(of: asker) ?? source else { failed(); return true }
        select(asker, in: destination)
        if destination !== source { ConnectionScenes.show(destination.scene, failed: failed) }
        return true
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

    func reconnect(_ tab: SessionTab, confirmed machine: Machine? = nil) {
        guard self.tab(tab.id) === tab, tab.status == .ended else { return }
        let identity = tab.identity
        let resolve = source.currentMachine
        let choice = machine == nil ? nil : tab.presentation.machine
        start(tab, after: record {
            if let machine { return .open(machine) }
            return await resolve(identity)
        }, addressChoice: choice)
    }

    func cancelLogin(_ tab: SessionTab, restoring refusal: ConnectionEnding? = nil) {
        guard self.tab(tab.id) === tab, tab.status == .connecting else { return }
        let approval = tab.approval != nil || tab.presentation.approval != nil
        if let choice = tab.addressChoice {
            cancel(tab)
            tab.presentation.restoreTabChoice(choice, live: tab.live)
            tab.status = .ended
        } else if approval && tab.connectionRevision > 1 {
            cancel(tab)
            let ending = ConnectionEnding(title: "A aprovação foi cancelada.", retry: "Reconectar")
            tab.presentation.tabRefused(ending, live: tab.live)
            tab.status = .ended
            if let window = owner(of: tab) {
                show(.machines, in: window)
                window.focusMachine = tab.machineKey
            }
        } else if let live = tab.live {
            cancel(tab)
            tab.status = .ended
            if let refusal {
                tab.presentation.tabRefused(refusal, live: live)
            } else {
                tab.presentation.tabOpened(live)
            }
        } else {
            remove(tab, reason: .approvalCancelled)
        }
    }

    func cancelApproval(_ tab: SessionTab) { cancelLogin(tab) }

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
                             needsConfirmation: live.contains(where: \.warnsBeforeClosing))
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
        before?.live?.release(window.inputScene)
        guard let after else { return }
        touch(after)
        after.live?.take(window.inputScene)
    }

    /// Serialize only the list writes, in the order the owner asked. A slow
    /// login has no part in choosing which Machine is the most recent.
    private func record(_ resolve: @escaping @MainActor () async -> Reopening) -> Task<Reopening, Never> {
        let previous = recent
        let write = source.recordRecent
        let pending = Task {
            _ = await previous?.value
            let result = await resolve()
            if case .open(let row) = result { await write(row) }
            return result
        }
        recent = pending
        return pending
    }

    private func start(_ tab: SessionTab, after recorded: Task<Reopening, Never>, addressChoice: Machine? = nil) {
        let refusal = tab.presentation.refusal
        cancel(tab)
        tab.connectionRevision += 1
        tab.status = .connecting
        tab.failure = nil
        let attempt = UUID()
        tab.attempt = attempt
        tab.addressChoice = addressChoice
        tab.presentation.prepareTab(tab.machine, live: tab.live, choosingAddress: addressChoice != nil) { [weak self, weak tab] in
            if let tab { self?.cancelLogin(tab, restoring: refusal) }
        }
        tab.login = Task { [weak self, weak tab, source] in
            let reopening = await recorded.value
            guard let tab, tab.attempt == attempt else { return }
            defer {
                if tab.attempt == attempt {
                    tab.login = nil
                    tab.attempt = nil
                    tab.addressChoice = nil
                    tab.approval = nil
                }
            }
            let machine: Machine
            switch reopening {
            case .open(let row) where tab.identity.matches(row):
                machine = row
            case .choose, .open:
                tab.presentation.tabRefused(.choose(tab.machine), live: tab.live)
                tab.status = .ended
                return
            case .removed:
                tab.presentation.tabRefused(.missing(tab.machine), live: tab.live)
                tab.status = .ended
                return
            }
            do {
                let request = SessionTabSource.Request(tab: tab.id, machine: machine, grid: tab.live?.terminalGrid ?? Shell.Grid(),
                                                       presentation: tab.presentation, live: tab.live)
                let terminal = try await source.open(request) { [weak tab] url in
                    guard let tab, tab.attempt == attempt else { return }
                    tab.approval = url
                }
                guard let self, tab.attempt == attempt else {
                    await terminal.close()
                    return
                }
                tab.machine = machine
                tab.identity = ConnectionIdentity(machine)
                let live: LiveSession
                if let previous = tab.live {
                    live = previous
                    previous.reconnect(terminal, machine: machine)
                } else {
                    live = LiveSession(machine, terminal, onEnd: { [weak self, weak tab] reason in
                        guard let self, let tab else { return }
                        self.ended(tab, reason: reason)
                    })
                    tab.live = live
                }
                if self.away { live.suspend() }
                tab.presentation.tabOpened(live)
                tab.status = .connected
                if let window = self.owner(of: tab), window.visibleSession == tab.id {
                    live.take(window.inputScene)
                }
            } catch {
                guard tab.attempt == attempt else { return }
                if let addressChoice {
                    tab.presentation.restoreTabChoice(addressChoice, live: tab.live)
                } else if case .connecting = tab.presentation.phase {
                    let ending = ConnectionEnding(title: "A conexão não abriu",
                                                  text: "Verifique a rede e tente novamente.")
                    tab.presentation.tabRefused(ending, live: tab.live)
                    tab.failure = ending.title + ". " + (ending.text ?? "")
                }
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
        tab.addressChoice = nil
        tab.login?.cancel()
        tab.login = nil
        tab.approval = nil
        tab.presentation.cancelTab(live: tab.live)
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

extension SessionTabSource {
    static func services(_ load: @escaping @MainActor () async -> MachineServices) -> Self {
        Self(recordRecent: { machine in
            await load().list.opened(machine)
        }, currentMachine: { identity in
            await load().reopening(identity.machine)
        }, open: { request, _ in
            let services = await load()
            return try await request.presentation.openTab(request, user: services.user(request.machine),
                                                          access: services.access, trust: services.trust)
        })
    }
}
