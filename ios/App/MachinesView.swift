import Machines
import SwiftUI
import WorkspaceLayout

/// What was asked of a Machine that has no Login user. It goes on once one is saved in Options.
struct LoginRequest: Equatable {
    enum Destination { case session, files }
    let machine: Machine
    let destination: Destination
    var saved = false
}

enum PreferencePage: Identifiable {
    /// `configure` goes straight to the Seeds, from the notice of the list.
    case add, options(Machine), settings, seeds, configure
    var id: String {
        switch self {
        case .add: "add"
        case .options: "options"
        case .settings: "settings"
        case .seeds: "seeds"
        case .configure: "configure"
        }
    }
}

private extension Machine {
    /// Another one than the row below, which is the one to scroll to.
    var recentID: String { "recent " + rowID }
}

@Observable @MainActor
final class MachinesWindow {
    var services: MachineServices?
    var state: MachineListState? {
        didSet {
            if state?.search?.id != oldValue?.search?.id || state?.waiting != oldValue?.waiting {
                showFailed = false
            }
        }
    }
    var showFailed = false

    func failedToShow(_ request: MachineListState) {
        guard let state, state.search?.id == request.search?.id,
              state.waiting == request.waiting, state.waiting != nil else { return }
        showFailed = true
        AccessibilityNotification.Announcement(ConnectionView.showFailed).post()
    }
    var browser = MachineBrowser()
    var sheet: PreferencePage?
    var questions: ListAsker.Window?

    var canRefresh: Bool { services?.asker != nil || services?.sample == true }

    var noAnswer: (title: String, offerAdd: Bool) {
        canRefresh ? ("Nenhuma máquina de consulta respondeu.", false) :
            ("A busca de máquinas ainda não está disponível nesta versão", true)
    }

    func refresh() async {
        guard let services else { return }
        if let asker = services.asker {
            guard let questions else { return }
            await asker.touch(in: questions, list: services.list)
        } else {
            await services.list.refreshIfIdle()
        }
    }
    let reset = TrustReset()
    var seedDamage = false
    var position: String?
    /// The Machine whose Files closed. Its row takes the focus, without moving the list.
    var returningFromFiles: String?
    /// The row that takes the focus when the open sheet has gone.
    private var landing: String?
    /// A Machine that may leave the list while its Options are open, and the row below it.
    private var leaving: (id: MachineID, next: String?)?
    /// Said after the sheet has gone, when nothing talks over it.
    private var farewell: String?
    /// With a space, like the others here that are not rows: no name of a Machine has one.
    static let title = "list title", source = "list source", configure = "configure seeds"
    fileprivate(set) var focus: String?
    private var choosing = false

    /// The owner comes to pick a Machine. The one that was open may be any of the rows, so none takes
    /// the focus, and no search hides one of them.
    func choose() {
        returningFromFiles = nil
        browser.closeSearch()
        choosing = true
    }

    /// The page that led here is gone. Before that, VoiceOver would follow the end of its transition.
    func arrive() {
        if choosing { focus = Self.title }
        choosing = false
    }

    /// Leaves the sheet for a row of the list.
    func show(_ id: MachineID) {
        if let state { browser.reveal(id, in: state) }
        landing = id.name
        sheet = nil
    }

    /// Before the change: afterwards the row has no place in the list.
    func mayLeave(_ id: MachineID) {
        guard let state, state.machines.contains(where: { $0.id == id }) else { return }
        leaving = (id, browser.row(after: id, in: state))
    }

    func leave(saying text: String?) {
        farewell = text
        sheet = nil
    }

    /// Set when Options asked for a Login user, until that sheet is gone.
    private(set) var loginRequest: LoginRequest?
    /// The request to carry out, now that there is a user for it.
    var proceed: LoginRequest?

    /// Leaving without saving gives the focus back to Configurar.
    func configureSeeds() {
        landing = Self.configure
        sheet = .configure
    }

    /// The button may be gone after that. The title of the list is there with rows or without.
    func seedsSaved() { if landing == Self.configure { landing = Self.title } }

    func askLogin(_ machine: Machine, for destination: LoginRequest.Destination) {
        loginRequest = LoginRequest(machine: machine, destination: destination)
        sheet = .options(machine)
    }

    /// Whether Options is open to get the user of this Machine.
    func asksLogin(of machine: Machine) -> Bool { loginRequest?.machine.id == machine.id }

    func loginSaved(of machine: Machine) { if asksLogin(of: machine) { loginRequest?.saved = true } }

    /// The row to go on with: still the same Machine, and now with a user.
    func row(for request: LoginRequest, in rows: [Machine]) -> Machine? {
        rows.first {
            $0.id == request.machine.id && $0.mark != nil && $0.mark == request.machine.mark && !$0.loginUser.isEmpty
        }
    }

    /// The sheet is gone. Before that, VoiceOver would take the focus back.
    func land() {
        if let loginRequest, loginRequest.saved { proceed = loginRequest }
        loginRequest = nil
        if landing == nil, let leaving, state?.machines.contains(where: { $0.id == leaving.id }) != true {
            landing = leaving.next ?? Self.title
        }
        if let landing {
            focus = landing
        }
        if let farewell {
            var text = AttributedString(farewell)
            text.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(text).post()
        }
        (landing, leaving, farewell) = (nil, nil, nil)
    }

    func observe() async {
        #if DEBUG
        // Hosted tests supply the process actor's own temporary stores.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil &&
            !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-sample-") }) { return }
        #endif
        let services = await MachineServices.process.value
        self.services = services
        for await update in await services.list.states() {
            if Task.isCancelled { break }
            // A locked device is not a failure: keep what was here. The list asks again on unlocking.
            if DeviceEvents.shared.holds(update) { continue }
            if !update.searchable { browser.closeSearch() }
            if case .failed(.seedsUnreadable, _) = update.phase {
                seedDamage = (try? await services.files.device.apart { try services.files.damaged(.seeds) }) != nil
            } else { seedDamage = false }
            state = update
        }
    }

    /// In the whole list, whatever the search shows, with the Machine that this window has open and those of
    /// the Sessions.
    func names(open: String?) -> MachineNames? {
        state?.names(sessions: (open.flatMap(MachineID.init).map { [$0] } ?? []) + Sessions.shared.machines)
    }

    var isSearching: Bool { if case .matches = content { true } else { false } }

    var content: MachineBrowser.Content? {
        var copy = browser
        return state.map { copy.content(for: $0) }
    }
}

struct MachinesView: View {
    @Bindable var window: MachinesWindow
    let selected: UInt64?
    let connected: Machine?
    /// The Session on the page of this window.
    let shown: LiveSession?
    /// Which row is the open Machine is what the owner still has to say, so none is the current one.
    let inDoubt: Bool
    let open: (Page) -> Void
    let connect: (Machine) -> Void
    let files: (Machine) -> Void
    let goBack: (LiveSession) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    /// The Session whose row VoiceOver is on. When its Machine is back in the list, it goes to that row.
    @AccessibilityFocusState private var heard: String?
    @AccessibilityFocusState private var focused: String?
    private var palette: WorkspacePalette { scheme == .dark ? .dark : .light }
    private var list: MachineList? { window.services?.list }
    /// Only a drawing brings its own.
    var events = DeviceEvents.shared
    private var notice: ProtectionNotice? { ProtectionNotice(events.preparation, events.problem, added: window.state?.manualCondition) }
    private var resetting: TrustReset.Phase { window.reset.shown(below: notice) }
    private var added: AddedNotice? {
        window.state.flatMap { AddedNotice($0.manualCondition, below: notice) }
    }

    private var canAdd: Bool { AddedNotice.canAdd(window.state?.manualCondition, below: notice) }

    var body: some View {
        Group {
            if let state = window.state, state.searchable, notice == nil {
                refreshableDirectory.searchable(text: Binding(
                    get: { window.browser.query ?? "" },
                    set: { window.browser.openSearch(in: state); window.browser.search($0) }
                ), isPresented: Binding(
                    get: { window.browser.query != nil },
                    set: { active in
                        if active { window.browser.openSearch(in: state) }
                        else { window.browser.closeSearch() }
                    }
                ), placement: .navigationBarDrawer(displayMode: .always),
                    prompt: size.isAccessibilitySize ? "Buscar" : "Buscar pelo nome")
            } else { refreshableDirectory }
        }
        .navigationTitle("Máquinas")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Adicionar máquina", systemImage: "plus") { window.sheet = .add }
                    .accessibilityIdentifier("add-machine")
                    .disabled(!canAdd)
                Button("Ajustes", systemImage: "gearshape") { window.sheet = .settings }
                    .accessibilityIdentifier("settings")
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        .disabled(window.services == nil)
        .onChange(of: announcement) { _, value in
            if let value { AccessibilityNotification.Announcement(value).post() }
        }
        .onChange(of: outside.map(\.id.uuidString)) { before, now in
            guard let heard, before.contains(heard), !now.contains(heard),
                  Sessions.shared.outside([]).contains(where: { $0.id.uuidString == heard }) else { return }
            Task { self.heard = heard }
        }
        .onChange(of: notice) { if notice?.resets != true { window.reset.close() } }
        .onChange(of: events.retries) {
            if let title = notice?.title { AccessibilityNotification.Announcement(title).post() }
        }
        .alert("Redefinir a confiança?", isPresented: Bindable(window.reset.question).asking,
               presenting: window.reset.question.subject) { _ in
            Button("Cancelar", role: .cancel) { window.reset.question.reply(false) }
            Button("Redefinir confiança", role: .destructive) { window.reset.question.reply(true) }
        } message: { Text($0.message) }
        .onAppear { window.reset.question.enter() }
        .onDisappear { window.reset.question.leave() }
        .onChange(of: window.proceed) { carryOut() }
    }

    /// A Session or Files of a Machine without a Login user asks for it first.
    private func enter(_ machine: Machine, _ destination: LoginRequest.Destination) {
        // An open Session already has its account.
        let open = destination == .session && SessionRow(machine).live != nil
        if !open && machine.mark != nil && machine.loginUser.isEmpty { return window.askLogin(machine, for: destination) }
        switch destination {
        case .session: connect(machine)
        case .files: files(machine)
        }
    }

    private func carryOut() {
        guard let request = window.proceed, let list else { return }
        window.proceed = nil
        Task {
            guard let row = await window.row(for: request, in: list.state.machines) else { return }
            enter(row, request.destination)
        }
    }

    private var announcement: String? {
        guard let state = window.state else { return nil }
        if resetting == .running { return "Redefinindo…" }
        if resetting == .failed { return "Não foi possível redefinir. Novas conexões continuam bloqueadas." }
        if let notice { return notice.title }
        var result = added.map { $0.title + ". " } ?? ""
        switch state.phase {
        case .loading: result += "Buscando a lista de máquinas…"
        case .empty: result += "Nenhuma máquina ainda"
        case .ready: result += "Todas as máquinas · \(state.machines.count)"
        case .failed(let reason, _): result += failure(reason)
        }
        return result
    }

    @ViewBuilder private var refreshableDirectory: some View {
        if window.canRefresh {
            directory.refreshable { await window.refresh() }
                .background { Button("Atualizar") { refresh() }.keyboardShortcut("r").hidden() }
        } else { directory }
    }

    private var directory: some View {
        ScrollViewReader { reader in
            List {
                if window.services?.sample == true && window.services?.access == nil {
                    Text("Exemplo sem conexão")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(palette.color(.onSurface))
                        .listRowBackground(palette.color(.surface))
                }
                protection
                if let added {
                    band {
                        titleAnchor(Text(added.title).font(.headline).accessibilityAddTraits(.isHeader),
                                    window.state?.phase == .ready && window.state?.machines.isEmpty == true
                                    && window.state?.nameless == 0)
                        Text(added.text)
                        switch added.action {
                        case .retry: retryStorage
                        case .add: action("Adicionar máquina") { window.sheet = .add }.accessibilityIdentifier("replace-manual")
                        case nil: EmptyView()
                        }
                    }
                }
                if notice != nil {
                    // The current list is not verified. What the owner added stays in sight, and so does each Session.
                    outsideSection
                    rows(window.state?.added ?? [])
                } else { found }
            }
            .listStyle(.plain)
            // The bottom fade also dims visible labels outside the search field.
            .scrollEdgeEffectHidden(true, for: .all)
            .toolbarBackground(Color("Surface"), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .scrollContentBackground(.hidden)
            .background(Color("Surface"))
            .foregroundStyle(palette.color(.onSurface))
            .scrollDismissesKeyboard(.interactively)
            .scrollPosition(id: $window.position)
            // Also what was asked before this list was on the screen, as when the sidebar opens for it.
            .onChange(of: window.focus, initial: true) { _, row in
                guard let row else { return }
                window.focus = nil
                // The position above does not move a List. The title scrolls away like any row.
                reader.scrollTo(row, anchor: .center)
                Task {
                    // The row may only exist after the scroll.
                    try? await Task.sleep(for: .milliseconds(100))
                    focused = row
                }
            }
        }
    }

    @ViewBuilder private var protection: some View {
        switch resetting {
        case .running:
            HStack { ProgressView(); Text("Redefinindo…") }.listRowBackground(Color("Surface"))
        case .failed:
            band {
                Text("Não foi possível redefinir").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Novas conexões continuam bloqueadas.")
                action("Tentar de novo") { reset() }.accessibilityIdentifier("reset-again")
                action("Fechar") { window.reset.close() }
            }
        case .idle:
            if let notice {
                band {
                    // It takes the place of the list, and of its title.
                    Text(notice.title).font(.headline).accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($focused, equals: MachinesWindow.title)
                        .id(MachinesWindow.title)
                    Text(notice.text)
                    retryStorage
                    if notice.resets {
                        Button(role: .destructive) { reset() } label: {
                            // At the largest sizes the dots would take a line of their own.
                            Text(size.isAccessibilitySize ? "Redefinir confiança" : "Redefinir confiança…")
                                .font(.body.weight(.medium)).multilineTextAlignment(.leading).frame(minHeight: 44)
                                // The color of the list covers the one of the role.
                                .foregroundStyle(palette.color(.error))
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("reset-trust")
                    }
                }
            }
        }
    }

    @ViewBuilder private var retryStorage: some View {
        if events.retrying { ProgressView().frame(minHeight: 44).accessibilityLabel("Tentando de novo") }
        else {
            action("Tentar de novo") {
                events.retry()
                refresh()
            }
            .accessibilityIdentifier("retry-storage")
        }
    }

    private func reset() {
        guard let trust = window.services?.trust else { return }
        let window = window
        Task { await window.reset.start(trust) { await DeviceEvents.shared.changed()?.value } }
    }

    @ViewBuilder private var found: some View {
        if let source = window.state?.source, let age = window.state?.age {
            Text("Lista obtida de \(source.seed) · \(age.text)")
                .font(.subheadline).foregroundStyle(palette.color(.onSurfaceVariant))
                .listRowBackground(palette.color(.surface))
                .fixedSize(horizontal: false, vertical: true)
                // The results of a search have no title of their own.
                .accessibilityFocused($focused, equals: window.isSearching ? MachinesWindow.title : MachinesWindow.source)
                .id(window.isSearching ? MachinesWindow.title : MachinesWindow.source)
        }
        switch window.content {
        case .none: loading
        case .groups(let groups): sections(groups)
        case let .matches(text, matches):
            outsideSection
            if matches.isEmpty && outside.isEmpty {
                band {
                    Text("Nenhuma máquina com “\(text)” no nome.")
                    action("Limpar a busca") { window.browser.search("") }
                }
            } else { rows(matches) }
        }
    }

    @ViewBuilder
    private func sections(_ groups: MachineBrowser.Groups) -> some View {
        switch groups.phase {
        case .loading: titleAnchor(loading, groups.total == 0)
        case .empty:
            outsideSection
            ContentUnavailableView("Nenhuma máquina ainda", systemImage: "desktopcomputer",
                                   description: Text("Toque em Adicionar para incluir a primeira."))
                .accessibilityFocused($focused, equals: MachinesWindow.title)
                .id(MachinesWindow.title)
                .listRowBackground(Color("Surface"))
        case .ready:
            if groups.noneOnline {
                band {
                    Text("Nenhuma máquina online.")
                    action("Atualizar") { refresh() }
                }
            }
        case .failed(.noSeeds, _):
            noSeeds(alone: groups.total == 0)
        case .failed(let reason, let cache):
            band {
                titleAnchor(Text(failure(reason)).font(.headline), groups.total == 0)
                if reason == .seedsUnreadable {
                    Text(groups.total > 0 ? "Nada foi apagado. A lista anterior continua aqui." : "Nada foi apagado.")
                } else if cache && groups.total > 0 { Text("A lista anterior continua aqui.") }
                if window.canRefresh || reason == .seedsUnreadable { retry }
                if reason == .seedsUnreadable && window.seedDamage {
                    action("Máquinas de consulta…") { window.sheet = .seeds }
                }
                if case .noAnswer = reason, window.noAnswer.offerAdd, canAdd {
                    Text("Você pode adicionar uma máquina pelo nome.")
                    action("Adicionar máquina") { window.sheet = .add }
                }
            }
        }
        if groups.phase != .empty { outsideSection }
        if !groups.recent.isEmpty {
            title("Recentes")
            rows(groups.recent, takesFocus: false)
        }
        if groups.total > 0 {
            title("Todas as máquinas · \(groups.total)")
                .accessibilityFocused($focused, equals: MachinesWindow.title)
                .id(MachinesWindow.title)
            rows(groups.online)
            if groups.offlineCount > 0 {
                Button {
                    window.browser.offlineExpanded.toggle()
                } label: {
                    Label("Offline (\(groups.offlineCount))", systemImage: window.browser.offlineExpanded
                          ? "chevron.down" : "chevron.right").frame(minHeight: 44)
                }
                .accessibilityValue(window.browser.offlineExpanded ? "Expandida" : "Recolhida")
                .listRowBackground(Color("Surface"))
                rows(groups.offline)
            }
            rows(groups.unavailable)
        }
        if let note = MachineText.nameless(groups.nameless) {
            titleAnchor(Text(note).font(.subheadline).foregroundStyle(palette.color(.onSurfaceVariant))
                .fixedSize(horizontal: false, vertical: true)
                .listRowBackground(Color("Surface"))
                .accessibilityIdentifier("nameless"), groups.total == 0 && groups.phase == .ready)
        }
    }

    /// Without rows there is no title of the list, and what is said in its place takes the focus that
    /// was meant for it.
    @ViewBuilder private func titleAnchor<Content: View>(_ content: Content, _ standsIn: Bool) -> some View {
        if standsIn { content.accessibilityFocused($focused, equals: MachinesWindow.title).id(MachinesWindow.title) }
        else { content }
    }

    /// Filled while it is the only thing to do, tonal beside the Machines already on this device.
    /// Alone, it is the empty state of the app.
    @ViewBuilder private func noSeeds(alone: Bool) -> some View {
        // Alone, the title keeps the style of the empty state. Beside the Machines it is one of a band.
        let heading = Text(failure(.noSeeds)).accessibilityAddTraits(.isHeader)
        let button = Button { window.configureSeeds() } label: {
            Text("Configurar").font(.body.weight(.medium)).frame(minHeight: 32)
                .foregroundStyle(palette.color(alone ? .onPrimary : .primary))
        }
        let configure = Group {
            if alone { button.buttonStyle(.borderedProminent) }
            else { button.buttonStyle(.bordered) }
        }
        .accessibilityLabel("Configurar máquinas de consulta")
        .accessibilityInputLabels(["Configurar"])
        .accessibilityIdentifier("configure-seeds")
        .accessibilityFocused($focused, equals: MachinesWindow.configure)
        .id(MachinesWindow.configure)
        if alone {
            ContentUnavailableView {
                Label { titleAnchor(heading, true) } icon: { Image(systemName: "desktopcomputer") }
            } actions: { configure }
            .listRowBackground(Color("Surface"))
        } else {
            band {
                heading.font(.headline)
                configure
            }
        }
    }

    /// A row like the others. The header of a Section stays at the top, over the rows that pass below it.
    private func title(_ text: String) -> some View {
        Text(text).font(.headline).accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)
            .listRowBackground(Color("Surface"))
            .listRowSeparator(.hidden)
    }

    // MARK: Sessions outside the list

    /// The Sessions that no Machine in sight stands for, open or ended. The search filters them too.
    private var outside: [LiveSession] {
        let noticed = notice != nil
        // The notice hides the search too.
        return Sessions.shared.outside(window.state, noticed: noticed).filter { noticed || window.browser.finds($0.machine) }
    }

    @ViewBuilder private var outsideSection: some View {
        if !outside.isEmpty {
            title("Sessões fora da lista")
            ForEach(outside) { row($0) }
        }
    }

    /// Only a way back to the Session. The app no longer knows the state, the user or the options of its Machine.
    private func row(_ live: LiveSession) -> some View {
        let name = live.machine.name
        let state = live.hasEnded ? "Sessão encerrada" : "Sessão aberta"
        let address = live.machine.magicDNSName ?? "Conecta por \(name)"
        return Button { goBack(live) } label: {
            HStack(alignment: .top) {
                if !size.isAccessibilitySize {
                    Image(systemName: "terminal").foregroundStyle(palette.color(.onSurfaceVariant))
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(verbatim: name).font(.headline)
                        if shown === live { Image(systemName: "checkmark") }
                    }
                    Text(state).font(.caption.bold()).foregroundStyle(palette.color(.primary))
                    Text(verbatim: size.isAccessibilitySize ? address.replacingOccurrences(of: ".", with: ".\u{200B}") : address)
                        .font(.subheadline).foregroundStyle(palette.color(.onSurfaceVariant))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("Voltar a \(name), \(state.lowercased()), \(live.machine.magicDNSName ?? "conecta por \(name)")")
        .accessibilityAddTraits(shown === live ? .isSelected : [])
        .accessibilityIdentifier("outside-" + live.machine.rowID)
        .accessibilityFocused($heard, equals: live.id.uuidString)
        .listRowBackground(Color("Surface"))
    }

    private var loading: some View {
        HStack { ProgressView(); Text("Buscando a lista de máquinas…") }
            .listRowBackground(Color("Surface"))
    }

    private func band<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4, content: content)
            .fixedSize(horizontal: false, vertical: true)
            .listRowBackground(Color("Surface"))
    }

    private func action(_ label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(label).font(.body.weight(.medium)).multilineTextAlignment(.leading).frame(minHeight: 44)
                .foregroundStyle(palette.color(.primary))
        }
        .buttonStyle(.borderless)
    }

    private var retry: some View { action("Tentar de novo") { refresh() } }
    private func refresh() { Task { await window.refresh() } }

    private func failure(_ reason: MachineListState.Failure) -> String {
        switch reason {
        case .noSeeds: "Nenhuma máquina de consulta configurada."
        case .seedsUnreadable: "Não foi possível ler as máquinas de consulta"
        case .vpnOff: "Sem conexão com a VPN."
        case .trust(.unavailableNow): "Não foi possível ler as identidades salvas"
        case .trust(.corrupt): "Não foi possível verificar as identidades salvas"
        case .trust: "A lista não foi atualizada"
        case .noAnswer: window.noAnswer.title
        }
    }

    /// A Machine in Recentes is also below, and just one of the two can take the focus.
    private func rows(_ machines: [Machine], takesFocus: Bool = true) -> some View {
        let names = window.names(open: connected?.rowID)
        let id: KeyPath<Machine, String> = takesFocus ? \.rowID : \.recentID
        return ForEach(machines, id: id) { machine in
            let text = MachineText(machine, among: names)
            if let problem = text.problem { unavailable(machine, text, problem) }
            else { row(machine, text, takesFocus: takesFocus) }
        }
    }

    /// It has no button: there is nothing to connect to or to configure.
    private func unavailable(_ machine: Machine, _ text: MachineText, _ problem: String) -> some View {
        HStack(alignment: .top) {
            if !size.isAccessibilitySize {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(palette.color(.onSurfaceVariant))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: text.name).font(.headline)
                Group {
                    if text.isRepeated { Text(verbatim: MachineText.breaking(text.identity)) }
                    Text(problem)
                }
                .font(.subheadline).foregroundStyle(palette.color(.onSurfaceVariant))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.problemLabel ?? "")
        .accessibilityFocused($focused, equals: machine.rowID)
        .accessibilityIdentifier("unavailable")
        .listRowBackground(Color("Surface"))
    }

    private func row(_ machine: Machine, _ text: MachineText, takesFocus: Bool) -> some View {
        Group {
            let connects = window.services?.connects == true
            let demo = window.services?.workspaceExample == true && machine.name == "oficina"
            // The default one is not the saved one.
            let known = machine.knowsOptions ? window.services?.user(machine) ?? machine.loginUser : nil
            let user = known?.isEmpty == true ? nil : known
            let manual = machine.status == .unknown
            let status = manual ? "adicionada manualmente" : machine.status == .online ? "online" : "offline"
            let row = SessionRow(machine)
            let live = row.live
            let session = live.map { $0.hasEnded ? "Sessão encerrada" : "Sessão aberta" }
            let action = row.action(connects: connects, demo: demo)
            let sampleID = text.isRepeated ? machine.rowID : machine.name
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                Button {
                    if demo { open(.session(1)) }
                    else if connects { enter(machine, .session) }
                    else { window.sheet = .options(machine) }
                } label: {
                    HStack(alignment: .top) {
                        if !size.isAccessibilitySize {
                            Image(systemName: manual ? "questionmark.square" :
                                  machine.os == .macOS ? "desktopcomputer" : "terminal")
                                .foregroundStyle(palette.color(.onSurfaceVariant))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(verbatim: machine.name).font(.headline)
                                if isSelected(machine, demo: demo) { Image(systemName: "checkmark") }
                                if !manual {
                                    Image(systemName: machine.status == .online ? "circle.fill" : "circle")
                                        .font(.caption2).foregroundStyle(palette.color(machine.status == .online ? .online : .offline))
                                }
                            }
                            if let session { Text(session).font(.caption.bold()).foregroundStyle(palette.color(.primary)) }
                            if manual { Text("Manual").font(.caption.bold()).foregroundStyle(palette.color(.primary)) }
                            Group {
                                if size.isAccessibilitySize {
                                    if let place = text.place { Text(verbatim: MachineText.breaking(place)) }
                                    if let user { Text(verbatim: user) }
                                } else if let detail = text.detail(user: user) { Text(verbatim: detail) }
                            }
                            .font(.subheadline).foregroundStyle(palette.color(.onSurfaceVariant))
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(text.rowLabel(action: action, status: status, user: user, session: session))
                .accessibilityHint(text.rowHint(action: action))
                .accessibilityInputLabels(text.voiceNames)
                .accessibilityAddTraits(isSelected(machine, demo: demo) ? .isSelected : [])
                .accessibilityFocused($focused, equals: takesFocus ? machine.rowID : machine.recentID)
                .accessibilityActions {
                    if machine.mark != nil, window.services?.access != nil {
                        Button("Arquivos") { enter(machine, .files) }
                    }
                }
                .accessibilityAction(named: "Opções") { window.sheet = .options(machine) }
                .accessibilityIdentifier(demo ? "machine-1" : window.services?.sample == true ? "row-" + sampleID : "machine")
                .accessibilityFocused($heard, equals: live?.id.uuidString ?? "machine-" + machine.rowID)
                if window.services?.access != nil {
                    Menu { options(machine) } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Ações de \(text.spoken)")
                    .accessibilityIdentifier(window.services?.sample == true ? "actions-" + sampleID : "machine-actions")
                } else {
                    Button { window.sheet = .options(machine) } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(text.optionsLabel)
                }
            }
            .onChange(of: window.returningFromFiles, initial: true) { _, row in
                if takesFocus, row == machine.rowID {
                    focused = row
                    window.returningFromFiles = nil
                }
            }
            .contextMenu { options(machine) }
            .listRowBackground(Color("Surface"))
        }
    }

    private func isSelected(_ machine: Machine, demo: Bool) -> Bool {
        guard !inDoubt else { return false }
        if demo { return selected == 1 }
        guard machine.mark != nil else { return false }
        // An address may have gone to another Machine since. The Session is still of the one that it opened.
        if let shown { return Sessions.shared[machine] === shown }
        return connected?.id == machine.id
    }

    @ViewBuilder private func options(_ machine: Machine) -> some View {
        if machine.mark != nil, window.services?.access != nil {
            Button("Arquivos", systemImage: "folder") { enter(machine, .files) }.accessibilityIdentifier("browse-files")
        }
        Button("Opções", systemImage: "slider.horizontal.3") { window.sheet = .options(machine) }
    }
}
