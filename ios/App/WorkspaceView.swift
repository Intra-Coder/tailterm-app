import Machines
import SwiftUI
import WorkspaceLayout

struct WorkspaceView: View {
    @State private var machinesWindow = MachinesWindow()
    @State private var connection = ConnectionWindow()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var workspace: Workspace
    let compact: Bool
    let theme: ColorScheme?

    init(page: Page, compact: Bool, theme: ColorScheme? = nil) {
        var initial = Workspace(route: page.route)
        initial.selection = page.machine
        _workspace = State(initialValue: initial)
        self.compact = compact
        self.theme = theme
    }

    var body: some View {
        GeometryReader { geometry in
            let metrics = Page.metrics(size: geometry.size, compact: compact)
            let layout = workspace.placement(metrics)
            let page = Page(route: workspace.route)
            // Only a terminal on its own overrides the window's normal appearance.
            let darkTop = (page != .connection || connection.session != nil) && WorkspacePalette.light.lightSystemIcons(
                on: workspace.route, sidebar: layout.sidebar, fullScreenImage: false
            )
            Group {
                if layout.sidebar == .stack {
                    NavigationStack(path: Binding(
                        get: { page.path }, set: { select($0.last ?? .machines) }
                    )) {
                        machines.navigationDestination(for: Page.self) { destination in
                            content(destination, sidebar: .stack, beside: false)
                        }
                    }
                } else {
                    panels(page, layout: layout)
                }
            }
            .preferredColorScheme(darkTop ? .dark : theme)
            .onChange(of: connection.phase) { _, phase in
                if page == .connection, case .ended = phase { workspace.connectionEnded() }
            }
            .onChange(of: geometry.size, initial: true) { _, _ in
                // Commit the new window size so Workspace resets an explicit overlay choice.
                _ = workspace.arrange(metrics)
            }
        }
        .background {
            // Above both arrangements, so that turning the device keeps the sheet and the connection.
            Color.clear.modifier(ConnectionSheets(window: connection, compact: compact, typeSize: typeSize,
                                                  names: machinesWindow.names(open: connection.machine?.rowID),
                                                  list: machinesWindow.state, removable: { await machinesWindow.services?.canRemove($0) ?? false },
                                                  backToList: { select(.machines) }))
        }
        .background { SceneReader { ConnectionScenes.shared.keep($0, for: connection) } }
        .task { await machinesWindow.observe() }
        .sheet(item: $machinesWindow.sheet, onDismiss: machinesWindow.land) { destination in
            if let services = machinesWindow.services {
                PreferenceSheet(destination: destination, services: services, window: machinesWindow)
                    .environment(\.dynamicTypeSize, typeSize)
            }
        }
    }

    private func retry() {
        guard let services = machinesWindow.services else { return }
        connection.retry(user: services.user, access: services.access, trust: services.trust, reopening: services.reopening)
    }

    private func panels(_ page: Page, layout: Placement) -> some View {
        let beside = layout.files == .besideTerminal
        let showing = layout.sidebar == .overlay(open: true)
        return HStack(spacing: 0) {
            if layout.sidebar == .fixed {
                NavigationStack { machines }
                    .frame(width: Page.sidebar)
                    .overlay(alignment: .trailing) { Divider() }
            }
            NavigationStack {
                content(beside ? page.back : page, sidebar: layout.sidebar, beside: beside)
                    .toolbar {
                        if case .overlay = layout.sidebar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Máquinas", systemImage: "sidebar.left") { workspace.openSidebar() }
                                    .accessibilityIdentifier("show-machines")
                            }
                        }
                    }
            }
            if beside {
                NavigationStack { content(page, sidebar: layout.sidebar, beside: true) }
                    .frame(width: Page.panel)
            }
        }
        .accessibilityHidden(showing)
        .overlay(alignment: .leading) {
            if showing {
                HStack(spacing: 0) {
                    NavigationStack {
                        machines.toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Fechar lateral", systemImage: "sidebar.left") { workspace.closeSidebar() }
                                    .keyboardShortcut(.cancelAction)
                                    .accessibilityIdentifier("close-sidebar")
                            }
                        }
                    }
                    .frame(width: Page.sidebar)
                    .accessibilityAction(.escape) { workspace.closeSidebar() }
                    Button { workspace.closeSidebar() } label: {
                        Color.black.opacity(0.32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fechar lateral")
                    .accessibilityIdentifier("dismiss-sidebar")
                }
                .transition(.move(edge: .leading))
            }
        }
        .animation(reduceMotion ? nil : .default, value: showing)
    }

    private func select(_ page: Page) {
        if page != .connection { connection.leave() }
        workspace.show(page)
    }

    private var machines: some View {
        MachinesView(window: machinesWindow, selected: workspace.selection,
                     connected: connection.machine, shown: connection.session, open: select,
                     connect: { connect($0, again: false) }, goBack: {
                         endSearch()
                         if connection.goBack(to: $0) { select(.connection) }
                     })
    }

    /// A sheet of the app, or the alert about the trust.
    private var isCovered: Bool { machinesWindow.sheet != nil || machinesWindow.reset.question.asking }

    /// The Machine of a Session outside the list has no options to show.
    private var hasOptions: Bool {
        guard let live = connection.session, let state = machinesWindow.state else { return true }
        return !Sessions.shared.outside(state).contains(live)
    }

    /// The search did its work. If somebody goes back to it meanwhile, the terminal leaves the keyboard there.
    private func endSearch() {
        guard machinesWindow.browser.query != nil else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func connect(_ machine: Machine, again: Bool) {
        guard let services = machinesWindow.services else { return }
        endSearch()
        connection.connect(machine, user: services.user(machine), access: services.access, trust: services.trust, again: again)
        select(.connection)
    }

    @ViewBuilder
    private func content(_ destination: Page, sidebar: Placement.Sidebar, beside: Bool) -> some View {
        switch destination {
        case .machines:
            ContentUnavailableView("Escolha uma máquina", systemImage: "desktopcomputer")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color("Surface"))
        case .connection:
            let back = { select(.machines) }
            let options = { machinesWindow.sheet = connection.machine.map(PreferencePage.options) }
            if let live = connection.session {
                SessionScreen(live: live, window: connection, keys: machinesWindow.services?.keys,
                              covered: isCovered, retry: retry, back: back, options: hasOptions ? options : nil)
                    .id(live.id)
            } else {
                ConnectionView(window: connection, retry: retry, back: back, options: options,
                               show: { ConnectionScenes.shared.showAsker(of: connection) })
            }
        #if DEBUG
        case .session(let id):
            TerminalExample(id: id)
                .toolbar {
                    if !beside {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Arquivos", systemImage: "folder") { select(.files(id, fromSession: true)) }
                                .accessibilityIdentifier("open-files")
                        }
                    }
                }
        case .files(let id, _):
            FileExamples(id: id)
                .toolbar {
                    if sidebar != .stack {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Fechar") { select(destination.back) }
                                .accessibilityIdentifier("close-files")
                        }
                    }
                }
        #else
        case .session, .files:
            EmptyView()
        #endif
        }
    }
}

private extension Workspace {
    func placement(_ metrics: WindowMetrics) -> Placement {
        var snapshot = self
        return snapshot.arrange(metrics)
    }
}

private struct ConnectionSheets: ViewModifier {
    let window: ConnectionWindow
    let compact: Bool
    let typeSize: DynamicTypeSize
    let names: MachineNames?
    let list: MachineListState?
    let removable: (Machine) async -> Bool
    let backToList: () -> Void

    private func sheet(fullScreen: Bool) -> Binding<ConnectionWindow.Sheet?> {
        let shown = window.sheet
        return Binding {
            guard let sheet = window.sheet else { return nil }
            // The approval page covers the iPhone. On the iPad it stays centred over the panel.
            if case .approval = sheet { return compact == fullScreen ? sheet : nil }
            return fullScreen ? nil : sheet
        } set: { value in
            if value == nil, case .approval(let page) = shown { window.close(page) }
        }
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: sheet(fullScreen: false)) { page($0).environment(\.dynamicTypeSize, typeSize) }
            .background { Color.clear.fullScreenCover(item: sheet(fullScreen: true)) { page($0).environment(\.dynamicTypeSize, typeSize) } }
    }

    @ViewBuilder private func page(_ sheet: ConnectionWindow.Sheet) -> some View {
        switch sheet {
        case .question(let question):
            IdentityQuestionSheet(question: question, names: names, trust: { window.trust(question) }, refuse: { window.refuse(question) })
        case .mismatch(let mismatch):
            // After an open Session, its last output is under this sheet.
            IdentityMismatchSheet(mismatch: mismatch, names: names, list: list,
                                  removable: { await removable(mismatch.machine) },
                                  close: mismatch.wasOpen ? { window.closeIdentity() } : backToList)
        case .approval(let page):
            ApprovalPage(url: page.url) { window.close(page, failed: $0) }
        }
    }
}
