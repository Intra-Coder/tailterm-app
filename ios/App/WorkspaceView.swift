import Machines
import SwiftUI
import WorkspaceLayout

extension Page {
    func showsList(in sidebar: Placement.Sidebar) -> Bool {
        switch sidebar {
        case .stack: self == .machines
        case .fixed: true
        case .overlay(let open): open
        }
    }
}

struct WorkspaceView: View {
    @State private var machinesWindow = MachinesWindow()
    @Environment(\.scenePhase) private var phase
    private var questions: ListAsker.Window? { machinesWindow.questions }
    @Environment(\.colorScheme) private var scheme
    @State private var displayedSearch: (id: UUID, cover: Bool)?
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
        self.init(navigation: WorkspaceNavigation(page, tabs: .product), compact: compact, theme: theme)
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
            .background {
                if let questions, let asker = machinesWindow.services?.asker {
                    let active = phase == .active && !DeviceEvents.shared.locked
                    let visible = page.showsList(in: layout.sidebar)
                    Color.clear
                        .id(questions.scene)
                        .onChange(of: [active, visible], initial: true) { _, _ in
                            asker.update(questions, active: active, showsList: visible)
                        }
                }
            }
            .onChange(of: connection.phase) { _, phase in
                if navigation.tabs == nil, case .ended = phase { navigation.connectionEnded() }
            }
            .onChange(of: geometry.size, initial: true) { _, _ in
                // Commit the new window size so Workspace resets an explicit overlay choice.
                navigation.arrange(metrics)
            }
            .background {
                let terminalBesideFiles = layout.files == .besideTerminal
                let presenter = slots.presenter(session: connection, files: files?.login.window,
                                                fallback: openWindow, in: questions)
                let slot: PresentationSlots.Source = presenter === connection ? .session : .files
                Color.clear.modifier(ConnectionSheets(window: presenter, allowed: slots.owns(slot, in: questions),
                                                      appeared: { slots.appeared(slot, in: questions) },
                                                      dismissed: { slots.dismissedConnection(in: questions) },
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
        .background {
            SceneReader { scene in
                Task { @MainActor in navigation.attach(scene) }
            }
        }
        .onChange(of: navigation.tabWindow?.focusMachine) { _, row in
            if let row {
                machinesWindow.returningFromFiles = row
                navigation.tabWindow?.consumeFocus()
            }
        }
        .onChange(of: workspace.route) { _, route in
            navigation.nameScene()
            if route == .machines {
                navigation.closeFiles()
            } else if case .session(let id) = route, let tab = navigation.tabs?.tab(id),
                      let files, !files.isFor(tab.machine) {
                navigation.closeFiles()
            }
        }
        .onContinueUserActivity(ConnectionScenes.sessionActivity) { activity in
            if let tabs = navigation.tabs, let window = navigation.tabWindow {
                ConnectionScenes.shared.receive(activity, tabs: tabs, in: window)
            }
        }
        .background {
            if let files {
                SceneReader { ConnectionScenes.shared.keep($0, for: files.login.window, files: files.model) }
                    .id(files.model.id)
            }
        }
        .task { await machinesWindow.observe() }
        .onChange(of: machinesWindow.services.map { ObjectIdentifier($0.list) }, initial: true) { _, _ in
            guard let services = machinesWindow.services else { return }
            machinesWindow.questions = services.asker?.register()
        }
        .background {
            if let questions, let services = machinesWindow.services {
                SceneReader { ConnectionScenes.shared.keep($0, for: questions, services: services) }
                    .id(questions.scene)
                    .onChange(of: machinesWindow.sheet?.id, initial: true) { _, value in
                        // A visible sheet keeps its place through the dismissal animation.
                        if value != nil || !slots.owns(.preferences, in: questions) {
                            slots.update(.preferences, requested: value != nil, in: questions)
                        }
                    }
                    .onChange(of: connection.sheet?.id, initial: true) { _, value in
                        slots.update(.session, requested: value != nil, in: questions)
                    }
                    .onChange(of: files?.login.window.presentedSheet(files: visibleFiles?.model)?.id, initial: true) { _, value in
                        slots.update(.files, requested: value != nil, in: questions)
                    }
                    .sheet(item: searchSheet(questions, cover: false), onDismiss: { displayedSearch = nil }) { item in
                        ListPresentation(window: questions, item: item) { _ in EmptyView() }
                            .environment(\.dynamicTypeSize, typeSize)
                            .onAppear { displayedSearch = (item.id, false) }
                    }
                    .fullScreenCover(item: searchSheet(questions, cover: true), onDismiss: { displayedSearch = nil }) { item in
                        ListPresentation(window: questions, item: item) { _ in EmptyView() }
                            .environment(\.dynamicTypeSize, typeSize)
                            .onAppear { displayedSearch = (item.id, true) }
                    }
            }
        }
        .onChange(of: machinesWindow.state, initial: true) { _, state in
            guard let state else { return }
            if let tabs = navigation.tabs { tabs.follow(state.machines) }
            else { Sessions.shared.follow(state.machines) }
            if files?.model.state.folder != nil { files?.login.follow(state.machines) }
        }
        .onChange(of: connection.session) { _, live in
            if let rows = machinesWindow.state?.machines { live?.follow(rows) }
        }
        .onChange(of: files?.model.state.phase) { _, phase in
            if phase == .ready, let rows = machinesWindow.state?.machines { files?.login.follow(rows) }
        }
        .sheet(item: preferenceSheet, onDismiss: {
            machinesWindow.land()
            if let questions {
                slots.update(.preferences, requested: false, in: questions)
                if machinesWindow.sheet != nil { slots.update(.preferences, requested: true, in: questions) }
            }
        }) { destination in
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

    private func searchItem(_ window: ListAsker.Window, cover: Bool) -> ListAsker.Presentation? {
        guard let item = window.presentation else { return nil }
        // Keep the current page through a resize. Its successor waits for onDismiss.
        if let displayedSearch {
            return displayedSearch.id == item.id && displayedSearch.cover == cover ? item : nil
        }
        switch item.content {
        case .question: return cover ? nil : item
        case .approval: return compact == cover ? item : nil
        case .other: return nil
        }
    }

    private func searchSheet(_ window: ListAsker.Window, cover: Bool) -> Binding<ListAsker.Presentation?> {
        let shown = searchItem(window, cover: cover)
        return Binding { searchItem(window, cover: cover) } set: { value in
            if value == nil, let shown { window.dismiss(shown.id) }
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
            if page.showsFiles {
                if beside { pane(page.back, sidebar: layout.sidebar, beside: true) }
                pane(page, sidebar: layout.sidebar, beside: beside)
                    .frame(width: beside ? Page.panel : nil)
                    .overlay(alignment: .leading) { if beside { Divider() } }
            } else {
                pane(page, sidebar: layout.sidebar, beside: false)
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

    private func pane(_ page: Page, sidebar: Placement.Sidebar, beside: Bool) -> some View {
        NavigationStack {
            content(page, sidebar: sidebar, beside: beside)
                .toolbar {
                    if case .overlay = sidebar, !page.showsFiles || !beside {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Máquinas", systemImage: "sidebar.left") { workspace.openSidebar() }
                                .accessibilityIdentifier("show-machines")
                        }
                    }
                }
        }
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
                     connect: { openOrResume($0) }, files: browse, goBack: {
                         endSearch()
                         if connection.goBack(to: $0) { select(.connection, keepingFiles: files?.isFor($0.identity) == true) }
                     }, sessionTabs: navigation.tabs, tabWindow: navigation.tabWindow, showTab: {
                         endSearch()
                         navigation.show($0)
                     }, newTab: { machine in
                         endSearch()
                         navigation.newSession(machine)
                     })
            .safeAreaInset(edge: .bottom, spacing: 0) { searchActions }
    }

    private func approvalTitle(_ name: String) -> some View {
        Text(verbatim: ApprovalPage.title(name))
            .font(.headline).multilineTextAlignment(.center)
            .accessibilityIdentifier("search-approval-title")
    }

    @ViewBuilder private var searchActions: some View {
        if let questions, let state = machinesWindow.state, let search = state.search {
            let palette: WorkspacePalette = scheme == .dark ? .dark : .light
            switch state.waiting {
            case .asking(_, let id), .approval(_, let id):
                if id != questions.scene {
                    VStack {
                        if case .approval(let name, _) = state.waiting { approvalTitle(name) }
                        if machinesWindow.showFailed {
                            Text(ConnectionView.showFailed).foregroundStyle(palette.color(.onSurface))
                                .accessibilityIdentifier("search-show-failed")
                        }
                        WideButton(title: "Responder na outra janela") {
                            machinesWindow.showFailed = false
                            ConnectionScenes.shared.showSearch(id) { machinesWindow.failedToShow(state) }
                        }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(palette.color(.onPrimary))
                        .accessibilityIdentifier("search-show-window")
                    }
                    .padding().background(palette.color(.surface))
                } else if case .approval(let name, _) = state.waiting, questions.presentation == nil,
                          let list = machinesWindow.services?.list {
                    VStack {
                        approvalTitle(name)
                        if let address = questions.failedApproval {
                            Text(ApprovalPage.failure).font(.headline)
                            Text(ApprovalPage.instructions)
                            Text(verbatim: address).font(.body.monospaced()).textSelection(.enabled)
                                .accessibilityIdentifier("search-approval-address")
                        }
                        WideButton(title: questions.failedApproval == nil ? "Abrir página de aprovação" : ApprovalPage.retry) {
                            questions.reopenApproval()
                        }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(palette.color(.onPrimary))
                            .accessibilityIdentifier("search-approval-open")
                        WideButton(title: "Cancelar consulta") {
                            Task { await list.cancel(search.id, scene: id) }
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("search-approval-cancel")
                    }
                    .padding().background(palette.color(.surface))
                }
            default: EmptyView()
            }
        }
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
    private var hasStandaloneOptions: Bool {
        guard let live = connection.session, let state = machinesWindow.state else { return true }
        return !Sessions.shared.outside(state).contains(live)
    }

    /// The search did its work. If somebody goes back to it meanwhile, the terminal leaves the keyboard there.
    private func endSearch() {
        guard machinesWindow.browser.query != nil else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// The app-icon shortcut calls the same route as a Machine card or recent.
    func openOrResume(_ machine: Machine) {
        guard machinesWindow.services != nil else { return }
        endSearch()
        if navigation.tabs != nil {
            navigation.openOrResume(machine)
            return
        }
        #if TAILTERMTEST
        if let services = machinesWindow.services {
            connection.connect(machine, user: services.user(machine), access: services.access, trust: services.trust)
            select(.connection, keepingFiles: files?.isFor(machine) == true)
        }
        #endif
    }

    private func tabScreen(_ tabs: SessionTabs, window: SessionTabWindow, tab: SessionTab,
                           sidebar: Placement.Sidebar) -> some View {
        SessionTabsScreen(tabs: tabs, window: window, keys: machinesWindow.services?.keys,
                          covered: isCovered, product: true, address: notice(tab.presentation),
                          actions: .init(machines: { seeMachines(sidebar, from: tab.presentation) },
                                         files: browse, extraKeys: { machinesWindow.sheet = .keys },
                                         move: UIApplication.shared.supportsMultipleScenes
                                            ? { ConnectionScenes.shared.move($0) } : nil,
                                         options: tabs.hasOptions(for: tab, in: machinesWindow.state)
                                            ? { machinesWindow.sheet = .options(tab.machine) } : nil))
    }

    @ViewBuilder
    private func content(_ destination: Page, sidebar: Placement.Sidebar, beside: Bool) -> some View {
        switch destination {
        case .machines:
            ContentUnavailableView("Escolha uma máquina", systemImage: "desktopcomputer")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color("Surface"))
        case .connection:
            #if TAILTERMTEST
            let machines = { seeMachines(sidebar, from: connection) }
            let options = { machinesWindow.sheet = connection.machine.map(PreferencePage.options) }
            if let live = connection.displayedSession {
                SessionScreen(live: live, window: connection, keys: machinesWindow.services?.keys,
                              covered: isCovered, retry: retry, closeTab: { navigation.closeTab(live) },
                              machines: machines, options: hasStandaloneOptions ? options : nil,
                              disconnect: { navigation.disconnect(live) }, address: notice(connection))
                    .id(live.id)
            } else {
                ConnectionView(window: connection, retry: retry, back: { select(.machines) }, options: options,
                               machines: machines,
                               show: { ConnectionScenes.shared.showAsker(of: connection) }, address: notice(connection))
            }
            #else
            EmptyView()
            #endif
        case .session(let id):
            if let tabs = navigation.tabs, let window = navigation.tabWindow, let tab = tabs.tab(id) {
                tabScreen(tabs, window: window, tab: tab, sidebar: sidebar)
            } else {
                #if DEBUG
                TerminalExample(id: id, machineName: files?.model.target.machine.label)
                    .toolbar {
                        if !beside {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Arquivos", systemImage: "folder") { select(.files(id, fromSession: true)) }
                                    .accessibilityIdentifier("open-files")
                            }
                        }
                    }
                #endif
            }
        case .files(let id, _, _):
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
    let appeared: () -> Void
    let dismissed: () -> Void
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
            .sheet(item: sheet(fullScreen: false), onDismiss: dismissed) {
                page($0).environment(\.dynamicTypeSize, typeSize).onAppear(perform: appeared)
            }
            .background {
                Color.clear.fullScreenCover(item: sheet(fullScreen: true), onDismiss: dismissed) {
                    page($0).environment(\.dynamicTypeSize, typeSize).onAppear(perform: appeared)
                }
            }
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
            ApprovalPage(url: page.url, machine: window.machine?.name ?? "") { window.close(page, failed: $0) }
        }
    }
}

@Observable @MainActor
final class PresentationSlots {
    enum Source { case preferences, session, files }
    private var tickets: [Source: UUID] = [:]
    private var shownConnection: Source?
    private var retiring: Source?

    func appeared(_ source: Source, in window: ListAsker.Window?) {
        if window != nil && owns(source, in: window) { shownConnection = source }
    }

    func dismissedConnection(in window: ListAsker.Window?) {
        shownConnection = nil
        if let source = retiring, let window {
            retiring = nil
            update(source, requested: false, in: window)
        }
    }

    func update(_ source: Source, requested: Bool, in window: ListAsker.Window) {
        if requested {
            if retiring == source { retiring = nil }
            if tickets[source] == nil { tickets[source] = window.enqueuePresentation() }
        } else if shownConnection == source {
            retiring = source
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
