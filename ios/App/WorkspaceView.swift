import Machines
import SwiftUI
import WorkspaceLayout

struct WorkspaceView: View {
    @State private var machinesWindow = MachinesWindow()
    @State private var connection = ConnectionWindow()
    @State private var files: FilePresentation?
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
                        get: { page.path }, set: { backFromStack(to: $0.last ?? .machines) }
                    )) {
                        machines.navigationDestination(for: Page.self) { destination in
                            // The stack outlives the content, which changes as soon as the visit closes.
                            ZStack { content(destination, sidebar: .stack, beside: false) }
                                .onDisappear { machinesWindow.arrive() }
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
            .background {
                // Both panes share the presenter. A warning from the visible terminal takes priority.
                let terminalBesideFiles = layout.files == .besideTerminal && page.back == .connection
                let showingTerminalSheet = terminalBesideFiles && connection.sheet != nil
                let showingHiddenFileSheet = page == .connection && connection.sheet == nil &&
                    files?.login.window.sheet != nil
                let presenter = showingTerminalSheet ? connection :
                    showingHiddenFileSheet ? (files?.login.window ?? connection) : openWindow
                Color.clear.modifier(ConnectionSheets(window: presenter,
                                                      compact: compact, typeSize: typeSize,
                                                      files: presenter === visibleFiles?.login.window ? visibleFiles?.model : nil,
                                                      forFiles: presenter === files?.login.window,
                                                      names: machinesWindow.names(open: openRow),
                                                      list: machinesWindow.state,
                                                      removable: { await machinesWindow.services?.canRemove($0) ?? false },
                                                      backToList: {
                                                          if showingHiddenFileSheet {
                                                              files?.model.close()
                                                              files = nil
                                                          } else { select(Page(route: workspace.route).back) }
                                                      }))
            }
        }
        .background { SceneReader { ConnectionScenes.shared.keep($0, for: connection) } }
        .background {
            if let files {
                SceneReader { ConnectionScenes.shared.keep($0, for: files.login.window, files: files.model) }
                    .id(files.model.id)
            }
        }
        .task { await machinesWindow.observe() }
        .onChange(of: machinesWindow.state, initial: true) { _, state in
            guard let state else { return }
            Sessions.shared.follow(state.machines)
            if files?.model.state.folder != nil { files?.login.follow(state.machines) }
        }
        .onChange(of: connection.session) { _, live in
            if let rows = machinesWindow.state?.machines { live?.follow(rows) }
        }
        .onChange(of: files?.model.state.phase) { _, phase in
            if phase == .ready, let rows = machinesWindow.state?.machines { files?.login.follow(rows) }
        }
        .sheet(item: $machinesWindow.sheet, onDismiss: machinesWindow.land) { destination in
            if let services = machinesWindow.services {
                PreferenceSheet(destination: destination, services: services, window: machinesWindow)
                    .environment(\.dynamicTypeSize, typeSize)
            }
        }
    }

    /// The Machine that this window has open, in Files or in the connection page.
    private var visibleFiles: FilePresentation? { Page(route: workspace.route).showsFiles ? files : nil }
    private var openRow: String? { visibleFiles?.row ?? connection.session?.identity.rowID ?? connection.machine?.rowID }
    private var openWindow: ConnectionWindow { visibleFiles?.login.window ?? connection }

    private func retry() {
        guard let services = machinesWindow.services else { return }
        connection.retry(user: services.user, access: services.access, trust: services.trust,
                         reopening: services.reopening)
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
                    .overlay(alignment: .leading) { Divider() }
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

    private func backFromStack(to page: Page) {
        if let model = visibleFiles?.model, !model.state.backLeavesVisit {
            model.send(.back)
        } else {
            select(page)
        }
    }

    private func select(_ page: Page, keepingFiles: Bool = false) {
        if let files, !page.showsFiles, !keepingFiles, (visibleFiles != nil || page != .machines) {
            if page == .machines { machinesWindow.returningFromFiles = files.row }
            files.model.close()
            self.files = nil
        }
        if page != .connection && page.back != .connection { connection.leave() }
        workspace.show(page)
    }

    /// Nothing connects: the owner picks the Machine there.
    private func seeMachines(_ sidebar: Placement.Sidebar) {
        select(Page(route: workspace.list(sidebar)))
        machinesWindow.choose()
        workspace.openSidebar()
        // In the stack the page still has to slide away.
        if sidebar != .stack { machinesWindow.arrive() }
    }

    private var machines: some View {
        MachinesView(window: machinesWindow, selected: workspace.selection,
                     connected: openWindow.machine, shown: visibleFiles == nil ? connection.session : nil,
                     inDoubt: openWindow.isInDoubt, open: { select($0) },
                     connect: { connect($0, again: false) }, files: browse, goBack: {
                         endSearch()
                         if connection.goBack(to: $0) { select(.connection, keepingFiles: files?.isFor($0.identity) == true) }
                     })
    }

    private func browse(_ machine: Machine) {
        guard machine.mark != nil, let services = machinesWindow.services else { return }
        let fromSession = connection.session?.isOf(machine) == true
        if let files, files.isFor(machine),
           ![.closed, .ended(.chooseMachine), .ended(.machineRemoved)].contains(files.model.state.phase) {
            select(.files(fromSession ? .max : 1, fromSession: fromSession))
            return
        }
        guard let next = FilePresentation(machine, services: services) else { return }
        files?.model.close()
        files = next
        var example = false
        #if TAILTERMTEST && targetEnvironment(simulator)
        example = ProcessInfo.processInfo.arguments.contains("-sample-files-panel")
        #endif
        select(.files(fromSession ? .max : 1, fromSession: fromSession || example))
        next.model.send(.start)
    }

    /// A sheet of the app, or the alert about the trust.
    private var isCovered: Bool {
        machinesWindow.sheet != nil || machinesWindow.reset.question.asking ||
            connection.sheet != nil || files?.login.window.sheet != nil || visibleFiles?.model.details != nil
    }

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
        select(.connection, keepingFiles: files?.isFor(machine) == true)
    }

    @ViewBuilder
    private func content(_ destination: Page, sidebar: Placement.Sidebar, beside: Bool) -> some View {
        switch destination {
        case .machines:
            ContentUnavailableView("Escolha uma máquina", systemImage: "desktopcomputer")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color("Surface"))
        case .connection:
            let back = {
                if connection.refusal != nil { seeMachines(sidebar) }
                else { select(.machines) }
            }
            let options = { machinesWindow.sheet = connection.machine.map(PreferencePage.options) }
            if let live = connection.session {
                SessionScreen(live: live, window: connection, keys: machinesWindow.services?.keys,
                              covered: isCovered, retry: retry, back: back, options: hasOptions ? options : nil)
                    .id(live.id)
            } else {
                ConnectionView(window: connection, retry: retry, back: back, options: options,
                               machines: { seeMachines(sidebar) },
                               show: { ConnectionScenes.shared.showAsker(of: connection) })
            }
        #if DEBUG
        case .session(let id):
            TerminalExample(id: id, machineName: files?.model.target.machine.label)
                .toolbar {
                    if !beside {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Arquivos", systemImage: "folder") { select(.files(id, fromSession: true)) }
                                .accessibilityIdentifier("open-files")
                        }
                    }
                }
        #else
        case .session: EmptyView()
        #endif
        case .files(let id, _):
            if let files {
                FilesView(model: files.model, login: files.login.window, stack: sidebar == .stack,
                          close: { select(destination.back) }, machines: { seeMachines(sidebar) })
                    .id(files.model.id)
            } else {
                #if DEBUG
                FileExamples(id: id)
                .toolbar {
                    if sidebar != .stack {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Fechar") { select(destination.back) }
                                .accessibilityIdentifier("close-files")
                        }
                    }
                }
                #endif
            }
        }
    }
}

private extension Page {
    var showsFiles: Bool {
        if case .files = self { return true }
        return false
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
    let files: FilesModel?
    let forFiles: Bool
    let names: MachineNames?
    let list: MachineListState?
    let removable: (Machine) async -> Bool
    let backToList: () -> Void

    private func sheet(fullScreen: Bool) -> Binding<ConnectionWindow.Sheet?> {
        let shown = window.presentedSheet(files: files)
        return Binding {
            guard let sheet = window.presentedSheet(files: files) else { return nil }
            // The approval page covers the iPhone. On the iPad it stays centred over the panel.
            if case .approval = sheet { return compact == fullScreen ? sheet : nil }
            return fullScreen ? nil : sheet
        } set: { value in
            guard value == nil else { return }
            if case .approval(let page) = shown { window.close(page) }
            if case .details(let old) = shown, files?.details?.id == old.id { files?.details = nil }
        }
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: sheet(fullScreen: false)) { page($0).environment(\.dynamicTypeSize, typeSize) }
            .background { Color.clear.fullScreenCover(item: sheet(fullScreen: true)) { page($0).environment(\.dynamicTypeSize, typeSize) } }
    }

    @ViewBuilder private func page(_ sheet: ConnectionWindow.Sheet) -> some View {
        switch sheet {
        case .details(let details): FileDetails(intent: details.intent)
        case .question(let question):
            IdentityQuestionSheet(question: question, names: names, trust: { window.trust(question) }, refuse: { window.refuse(question) })
        case .mismatch(let mismatch):
            // After an open Session, its last output is under this sheet.
            IdentityMismatchSheet(mismatch: mismatch, names: names, list: list,
                                  removable: { await removable(mismatch.machine) },
                                  close: mismatch.wasOpen && !forFiles ? { window.closeIdentity() } : backToList)
        case .approval(let page):
            ApprovalPage(url: page.url) { window.close(page, failed: $0) }
        }
    }
}
