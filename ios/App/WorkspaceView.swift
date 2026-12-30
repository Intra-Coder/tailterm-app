import Machines
import SwiftUI
import WorkspaceLayout

struct WorkspaceView: View {
    @State private var machinesWindow = MachinesWindow()
    @Environment(\.scenePhase) private var phase
    @State private var questions: ListAsker.Window?
    @State private var slots = PresentationSlots()
    @State private var navigation: WorkspaceNavigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    private var workspace: Workspace {
        get { navigation.workspace }
        nonmutating set { navigation.workspace = newValue }
    }
    private var connection: ConnectionWindow { navigation.connection }
    private var files: FilePresentation? { navigation.files }
    let compact: Bool
    let theme: ColorScheme?

    init(page: Page, compact: Bool, theme: ColorScheme? = nil) {
        self.init(navigation: WorkspaceNavigation(page), compact: compact, theme: theme)
    }

    init(navigation: WorkspaceNavigation, compact: Bool, theme: ColorScheme? = nil) {
        _navigation = State(initialValue: navigation)
        self.compact = compact
        self.theme = theme
    }

    var body: some View {
        GeometryReader { geometry in
            let metrics = Page.metrics(size: geometry.size, compact: compact)
            let layout = workspace.placement(metrics)
            let page = Page(route: workspace.route)
            let darkTop = navigation.darkTop(sidebar: layout.sidebar)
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
                if case .ended = phase { navigation.connectionEnded() }
            }
            .onChange(of: geometry.size, initial: true) { _, _ in
                // Commit the new window size so Workspace resets an explicit overlay choice.
                _ = workspace.arrange(metrics)
            }
            .background {
                let terminalBesideFiles = layout.files == .besideTerminal && page.back == .connection
                let presenter = slots.presenter(session: connection, files: files?.login.window,
                                                fallback: openWindow, in: questions)
                let slot: PresentationSlots.Source = presenter === connection ? .session : .files
                Color.clear.modifier(ConnectionSheets(window: presenter, allowed: slots.owns(slot, in: questions),
                                                      compact: compact, typeSize: typeSize,
                                                      files: presenter === visibleFiles?.login.window ? visibleFiles?.model : nil,
                                                      names: machinesWindow.names(open: openRow),
                                                      list: machinesWindow.state,
                                                      removable: { await machinesWindow.services?.canRemove($0) ?? false },
                                                      dismissMismatch: { mismatch in
                                                          if let row = navigation.dismissMismatch(mismatch, in: presenter,
                                                                                                  terminalBesideFiles: terminalBesideFiles) {
                                                              machinesWindow.returningFromFiles = row
                                                          }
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
        .onChange(of: machinesWindow.services.map { ObjectIdentifier($0.list) }, initial: true) { _, _ in
            guard let services = machinesWindow.services else { return }
            connection.recentList = services.list
            questions = services.asker?.register()
        }
        .background {
            if let questions, let services = machinesWindow.services {
                SceneReader { ConnectionScenes.shared.keep($0, for: questions, services: services) }
                    .id(questions.scene)
                    .onChange(of: phase == .active && !DeviceEvents.shared.locked, initial: true) { _, value in
                        services.asker?.update(questions, active: value, showsList: true)
                    }
                    .onChange(of: machinesWindow.sheet?.id, initial: true) { _, value in
                        slots.update(.preferences, requested: value != nil, in: questions)
                    }
                    .onChange(of: connection.sheet?.id, initial: true) { _, value in
                        slots.update(.session, requested: value != nil, in: questions)
                    }
                    .onChange(of: files?.login.window.presentedSheet(files: visibleFiles?.model)?.id, initial: true) { _, value in
                        slots.update(.files, requested: value != nil, in: questions)
                    }
                    .sheet(item: searchSheet(questions)) { item in
                        ListPresentation(window: questions, item: item) { _ in EmptyView() }
                    }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let questions {
                switch machinesWindow.state?.waiting {
                case .asking(_, let id), .approval(_, let id):
                    if id != questions.scene {
                        Button("Mostrar pergunta") { ConnectionScenes.shared.showSearch(id) }.buttonStyle(.borderedProminent)
                    } else if case .approval = machinesWindow.state?.waiting, questions.presentation == nil {
                        if let search = machinesWindow.state?.search, let list = machinesWindow.services?.list {
                            HStack {
                                Button("Mostrar aprovação") { questions.reopenApproval() }
                                    .accessibilityIdentifier("search-approval-open")
                                Button("Cancelar consulta") {
                                    Task { await list.cancel(search.id, scene: id) }
                                }
                                .accessibilityIdentifier("search-approval-cancel")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                default: EmptyView()
                }
            }
        }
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
        .sheet(item: preferenceSheet, onDismiss: machinesWindow.land) { destination in
            if let services = machinesWindow.services {
                PreferenceSheet(destination: destination, services: services, window: machinesWindow)
                    .environment(\.dynamicTypeSize, typeSize)
            }
        }
    }

    private var preferenceSheet: Binding<PreferencePage?> {
        Binding(get: { slots.owns(.preferences, in: questions) ? machinesWindow.sheet : nil },
                set: { machinesWindow.sheet = $0 })
    }

    private func searchSheet(_ window: ListAsker.Window) -> Binding<ListAsker.Presentation?> {
        let shown = window.presentation
        return Binding {
            if case .other = window.presentation?.content { return nil }
            return window.presentation
        } set: { value in
            guard value == nil, let shown else { return }
            if case .other = shown.content { return }
            window.dismiss(shown.id)
        }
    }

    /// The Machine that this window has open, in Files or in the connection page.
    private var visibleFiles: FilePresentation? { navigation.visibleFiles }
    private var openRow: String? { visibleFiles?.row ?? connection.session?.identity.rowID ?? connection.machine?.rowID }
    private var openWindow: ConnectionWindow { navigation.listWindow }

    private func notice(_ window: ConnectionWindow) -> AddressNotice? {
        guard let services = machinesWindow.services, let rows = machinesWindow.state?.machines else { return nil }
        return navigation.notice(in: window, rows: rows, services: services)
    }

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
        if let returning = navigation.select(page, keepingFiles: keepingFiles) {
            machinesWindow.returningFromFiles = returning
        }
    }

    /// Nothing connects: the owner picks the Machine there.
    private func seeMachines(_ sidebar: Placement.Sidebar, from window: ConnectionWindow) {
        navigation.seeMachines(from: window, sidebar: sidebar)
        machinesWindow.choose()
        // In the stack the page still has to slide away.
        if sidebar != .stack { machinesWindow.arrive() }
    }

    private var machines: some View {
        MachinesView(window: machinesWindow, selected: workspace.selection,
                     connected: visibleFiles == nil ? connection.selectedMachine : openWindow.machine,
                     shown: visibleFiles == nil ? connection.session : nil,
                     inDoubt: openWindow.isInDoubt, open: { select($0) },
                     connect: { connect($0, again: false) }, files: browse, goBack: {
                         endSearch()
                         if connection.goBack(to: $0) { select(.connection, keepingFiles: files?.isFor($0.identity) == true) }
                     })
    }

    private func browse(_ machine: Machine) {
        guard let services = machinesWindow.services else { return }
        navigation.browse(machine, services: services)
    }

    /// A sheet of the app, or the alert about the trust.
    private var isCovered: Bool {
        questions?.presentation != nil || machinesWindow.sheet != nil || machinesWindow.reset.question.asking ||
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
            let machines = { seeMachines(sidebar, from: connection) }
            let options = { machinesWindow.sheet = connection.machine.map(PreferencePage.options) }
            if let live = connection.displayedSession {
                SessionScreen(live: live, window: connection, keys: machinesWindow.services?.keys,
                              covered: isCovered, retry: retry, closeTab: { navigation.closeTab(live) },
                              machines: machines, options: hasOptions ? options : nil,
                              disconnect: { navigation.disconnect(live) }, address: notice(connection))
                    .id(live.id)
            } else {
                ConnectionView(window: connection, retry: retry, back: { select(.machines) }, options: options,
                               machines: machines,
                               show: { ConnectionScenes.shared.showAsker(of: connection) }, address: notice(connection))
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
                          close: {
                              if navigation.files?.model === files.model { select(destination.back) }
                          }, machines: { seeMachines(sidebar, from: files.login.window) }, address: notice(files.login.window))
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

private extension Workspace {
    func placement(_ metrics: WindowMetrics) -> Placement {
        var snapshot = self
        return snapshot.arrange(metrics)
    }
}

private struct ConnectionSheets: ViewModifier {
    let window: ConnectionWindow
    let allowed: Bool
    let compact: Bool
    let typeSize: DynamicTypeSize
    let files: FilesModel?
    let names: MachineNames?
    let list: MachineListState?
    let removable: (Machine) async -> Bool
    let dismissMismatch: (ConnectionWindow.Mismatch) -> Void

    private func sheet(fullScreen: Bool) -> Binding<ConnectionWindow.Sheet?> {
        let shown = window.presentedSheet(files: files)
        return Binding {
            guard allowed, let sheet = window.presentedSheet(files: files) else { return nil }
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
                                  close: { dismissMismatch(mismatch) })
        case .approval(let page):
            ApprovalPage(url: page.url) { window.close(page, failed: $0) }
        }
    }
}

@Observable @MainActor
final class PresentationSlots {
    enum Source { case preferences, session, files }
    private var tickets: [Source: UUID] = [:]

    func update(_ source: Source, requested: Bool, in window: ListAsker.Window) {
        if requested {
            if tickets[source] == nil { tickets[source] = window.enqueuePresentation() }
        } else if let id = tickets.removeValue(forKey: source) {
            window.dismiss(id)
        }
    }

    /// The window owns the sheet even when a rotation hides its terminal behind Files.
    func presenter(session: ConnectionWindow, files: ConnectionWindow?, fallback: ConnectionWindow,
                   in window: ListAsker.Window?) -> ConnectionWindow {
        if let files, files.sheet != nil, owns(.files, in: window) { return files }
        if session.sheet != nil, owns(.session, in: window) { return session }
        return fallback
    }

    func owns(_ source: Source, in window: ListAsker.Window?) -> Bool {
        guard let window else { return true }
        guard let ticket = tickets[source] else { return false }
        return window.presentation?.id == ticket
    }
}
