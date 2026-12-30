#if DEBUG && targetEnvironment(simulator)
import Access
import Machines
import Shell
import SwiftUI
import Synchronization
import WorkspaceLayout

struct SessionTabsExample: View {
    @State private var example = TabsExampleOrigin.shared
    @State private var window: SessionTabWindow?
    @State private var extraKeys = false
    @State private var folderSelection = false
    @AccessibilityFocusState private var focus: String?
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var tabs: SessionTabs { example.tabs }

    var body: some View {
        GeometryReader { space in
            if let window {
                let width = sampleWidth.map { min($0, space.size.width) } ?? space.size.width
                let metrics = Page.metrics(size: CGSize(width: width, height: space.size.height),
                                           compact: widthClass == .compact || width <= 500)
                let placement = window.placement(metrics)
                layout(window, placement)
                    .frame(width: width)
                    .frame(maxWidth: .infinity)
                    .onChange(of: space.size, initial: true) { tabs.arrange(metrics, in: window) }
                    .onChange(of: placement.files) { tabs.arrange(metrics, in: window) }
                    .onChange(of: window.focusMachine, initial: true) { _, row in
                        if let row { focus = row; window.consumeFocus() }
                    }
                    .onChange(of: window.focusFiles, initial: true) { _, files in
                        if files { focus = folderSelection ? "documentos" : "pasta"; window.consumeFocus() }
                    }
                    .onChange(of: window.route, initial: true) {
                        let tab = tabs.tab(window.session)
                        window.scene?.title = switch window.route {
                        case .machines: "Máquinas"
                        case .session: tab.map { "\(tabs.title($0)) · Sessão" } ?? "Sessão"
                        case .files: tab.map { "\($0.name) · Arquivos" } ?? "Arquivos"
                        case .remoteScreen: "Tela remota"
                        }
                    }
                    .sheet(isPresented: $extraKeys) {
                        NavigationStack {
                            List { Text("Ctrl · Alt · Esc · Tab") }
                                .navigationTitle("Teclas extras")
                                .toolbar { Button("OK") { extraKeys = false } }
                        }
                    }
                    .onKeyPress(.escape) {
                        guard case .overlay(open: true) = placement.sidebar else { return .ignored }
                        window.closeSidebar()
                        return .handled
                    }
            }
        }
        .background { SceneReader { scene in
            let attached = ConnectionScenes.shared.keep(scene, tabs: tabs)
            Task { @MainActor in
                window = attached
                if let activity = scene.session.stateRestorationActivity { example.receiveMove(activity, in: attached) }
            }
        } }
        .onContinueUserActivity(TabsExampleOrigin.activityType) { activity in
            if let window { example.receiveMove(activity, in: window) }
        }
        .task(id: window.map(ObjectIdentifier.init)) {
            await example.loadMachines()
            if let window, ProcessInfo.processInfo.arguments.contains("-mixed-sample") {
                example.showMixedTabs(in: window)
            }
        }
        .ignoresSafeArea(.keyboard)
        .environment(\.dynamicTypeSize, ProcessInfo.processInfo.arguments.contains("-large-sample") ? .accessibility5 : typeSize)
        .preferredColorScheme(theme)
        .saturation(ProcessInfo.processInfo.arguments.contains("-gray-sample") ? 0 : 1)
    }

    private var sampleWidth: CGFloat? {
        guard let value = ProcessInfo.processInfo.environment["TAILTERM_WIDTH"],
              let points = Int(value), (320...500).contains(points) else { return nil }
        return CGFloat(points)
    }

    private var theme: ColorScheme? {
        switch ProcessInfo.processInfo.environment["TAILTERM_THEME"] {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    private func layout(_ window: SessionTabWindow, _ placement: Placement) -> some View {
        let darkBar = (scheme == .dark ? WorkspacePalette.dark : .light)
            .lightSystemIcons(on: window.route, sidebar: placement.sidebar, fullScreenImage: false)
        return VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    if placement.sidebar == .fixed {
                        machines(window, sidebar: true).frame(width: Page.sidebar)
                        Divider()
                    }
                    center(window, placement)
                }
                if case .overlay(open: true) = placement.sidebar, window.route != .machines {
                    Button(action: window.closeSidebar) { Color.black.opacity(0.35) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Fechar lateral")
                    machines(window, sidebar: true)
                        .frame(maxWidth: Page.sidebar)
                        .background(Color("Surface"))
                }
            }
        }
        .background(alignment: .top) {
            (darkBar && window.visibleSession != nil && placement.files != .besideTerminal
             ? Color(SessionScheme.bar) : Color("Surface"))
                .ignoresSafeArea(edges: .top)
        }
    }

    @ViewBuilder private func center(_ window: SessionTabWindow, _ placement: Placement) -> some View {
        switch window.route {
        case .machines:
            if placement.sidebar == .fixed || placement.sidebar == .overlay(open: false) {
                VStack {
                    Button("Máquinas", systemImage: "sidebar.left", action: window.openSidebar)
                        .frame(minHeight: 44)
                    sessionsButton(window)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                machines(window, sidebar: false)
            }
        case .session:
            terminal(window, placement)
        case .files:
            HStack(spacing: 0) {
                if placement.files == .besideTerminal { terminal(window, placement); Divider() }
                NavigationStack {
                    List {
                        Button("Documentos") {
                            folderSelection = true
                            window.setFocus(.files)
                        }
                        .frame(minHeight: 44)
                        .accessibilityFocused($focus, equals: "documentos")
                        .accessibilityAddTraits(folderSelection ? .isSelected : [])
                    }
                    .navigationTitle("Arquivos")
                    .accessibilityFocused($focus, equals: "pasta")
                    .toolbar {
                        Button("Voltar") { tabs.back(in: window) }
                    }
                }
                .frame(maxWidth: placement.files == .besideTerminal ? Page.panel : .infinity)
            }
        case .remoteScreen:
            VStack {
                Text("Tela remota")
                Button("Voltar") { tabs.back(in: window) }.frame(minHeight: 44)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func terminal(_ window: SessionTabWindow, _ placement: Placement) -> some View {
        VStack(spacing: 0) {
            SessionTabsScreen(tabs: tabs, window: window, covered: extraKeys, actions: .init(
                machines: {
                    if placement.sidebar == .stack { tabs.show(.machines, in: window) }
                    window.openSidebar()
                },
                files: { _ in
                    if let id = window.session { tabs.show(.files(visit: id, origin: .session(id)), in: window) }
                },
                extraKeys: { extraKeys = true },
                move: UIApplication.shared.supportsMultipleScenes ? { example.move($0) } : nil
            ))
            simulations(window)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func machines(_ window: SessionTabWindow, sidebar: Bool) -> some View {
        List {
            Section {
                ForEach(example.machines, id: \.rowID) { machine in
                    machineRow(machine, window: window, sidebar: widthClass != .compact)
                }
            } header: {
                HStack {
                    Text("Máquinas").font(.headline)
                    Spacer()
                    if !sidebar || window.route != .machines {
                        Button(action: window.closeSidebar) {
                            Image(systemName: "sidebar.left").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Fechar lateral")
                    }
                }
                .textCase(nil)
            }
            if !example.recent.isEmpty {
                Section("Recentes") {
                    ForEach(example.recent, id: \.rowID) { machine in
                        Button(machine.name) { tabs.open(machine, in: window) }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("tabs-recent-\(machine.name)")
                    }
                }
            }
            Section {
                sessionsButton(window)
                simulations(window)
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder private func machineRow(_ machine: Machine, window: SessionTabWindow, sidebar: Bool) -> some View {
        let open = tabs.tabs(for: machine)
        HStack {
            Button { tabs.open(machine, in: window) } label: {
                VStack(alignment: .leading) {
                    Text(verbatim: machine.name).font(.headline)
                    if !open.isEmpty {
                        Text("Sessões (\(open.count))").font(.caption)
                        if let recent = open.max(by: { $0.used < $1.used }),
                           let other = tabs.owner(of: recent), other !== window { Text("Em outra janela").font(.caption) }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("tabs-machine-\(machine.name)")
            .accessibilityFocused($focus, equals: machine.rowID)
            Menu {
                Button("Nova sessão") { tabs.open(machine, in: window, new: true) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Ações de \(machine.name)")
            .accessibilityIdentifier("tabs-new-\(machine.name)")
        }
        if sidebar {
            ForEach(open) { tab in
                Button {
                    tabs.select(tab, in: window)
                } label: {
                    VStack(alignment: .leading) {
                        Text(verbatim: tabs.title(tab))
                        Label(tab.status.title, systemImage: tab.status.symbol).font(.caption)
                        if let other = tabs.owner(of: tab), other !== window { Text("Em outra janela").font(.caption) }
                    }
                    .padding(.leading, 12)
                    .frame(minHeight: 44)
                }
                .accessibilityAddTraits(window.session == tab.id ? .isSelected : [])
                .accessibilityIdentifier("tabs-sidebar-\(tab.id)")
            }
        }
    }

    private func sessionsButton(_ window: SessionTabWindow) -> some View {
        Button("Sessões (\(tabs.tabs.count))") {
            if let recent = tabs.mostRecent { tabs.select(recent, in: window) }
        }
        .frame(minHeight: 44)
        .disabled(tabs.tabs.isEmpty)
        .accessibilityIdentifier("tabs-resume")
    }

    private func simulations(_ window: SessionTabWindow) -> some View {
        Menu("Simulação") {
            Button("Adiar próxima conexão") { example.next = .waiting }
            Button("Falhar próxima conexão") { example.next = .failing }
            Button("Pedir aprovação") { example.next = .approval }
            Button("Liberar conexão") { example.continueLogin() }
            Button("Derrubar estúdio") {
                if let tab = tabs.tabs.last(where: { $0.name == "estudio" }) { example.end(tab, .dropped) }
            }
            if let tab = tabs.visible(in: window) {
                Button("Derrubar esta sessão") { example.end(tab, .dropped) }
                Button("Sair com zero") { example.end(tab, .remoteExit(0)) }
                Button("Colagem lenta") { example.paste(tab, in: window) }
            }
            Button("Liberar colagem") { example.releasePaste() }
            Button("Tela remota") { tabs.show(.remoteScreen(visit: 1), in: window) }
            Button("Outra janela") { example.activateWindow() }
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("tabs-simulation")
        .accessibilityValue(example.inputStatus)
    }
}

@MainActor @Observable
private final class TabsExampleOrigin {
    static let shared = TabsExampleOrigin()
    enum Next { case ready, waiting, failing, approval }

    var next = Next.ready
    private var staged: [String: Next] = [:]
    private var showedMixedTabs = false
    var machines: [Machine] = []
    var recent: [Machine] = []
    var inputStatus = ""
    private var connections: [UInt64: ExamplePTY] = [:]
    private var attempts: [UInt64: Int] = [:]
    private var waiting: [(id: UUID, release: AsyncStream<Void>.Continuation)] = []
    private var slow: ExamplePTY?

    @ObservationIgnored private lazy var list = Task {
        let trust = TrustStore.shared(storage: ExampleTrust(), manual: ExampleStore(["oficina", "estudio", "barco"]),
                                      cache: ExampleCache(), unlocked: { true }, hasDrafts: { false })
        let options = MachineID("barco").map { [$0: MachineOptions(autoTmux: true)] } ?? [:]
        return await MachineList.shared(stores: MachineStores(trust: trust, recent: ExampleStore(),
                                                             options: ExampleStore(options), seeds: ExampleStore())) { _ in
            throw TrustError.cancelled
        }
    }

    @ObservationIgnored lazy var tabs = SessionTabs(source: .init(recordRecent: { [weak self] machine in
        self?.recent.removeAll { $0.id == machine.id }
        self?.recent.insert(machine, at: 0)
    }, currentMachine: { [weak self] identity in
        self?.machines.first(where: identity.matches).map(Reopening.open) ?? .removed
    }, open: { [weak self] request, approval in
        guard let self else { throw CancellationError() }
        return try await self.open(request, approval: approval)
    }))

    func loadMachines() async {
        let list = await list.value
        machines = await list.state.machines
    }

    func showMixedTabs(in window: SessionTabWindow) {
        guard !showedMixedTabs, machines.count == 3 else { return }
        showedMixedTabs = true
        for name in ["oficina", "estudio", "barco"] {
            guard let machine = machines.first(where: { $0.name == name }) else { continue }
            if name == "estudio" { staged[machine.rowID] = .failing }
            if name == "barco" { staged[machine.rowID] = .waiting }
            tabs.open(machine, in: window, new: true)
        }
    }

    func open(_ request: SessionTabSource.Request, approval: @MainActor (URL) -> Void) async throws -> any LoginTerminal {
        let stage = staged.removeValue(forKey: request.machine.rowID) ?? next
        next = .ready
        if stage == .failing { throw CancellationError() }
        if stage == .waiting || stage == .approval {
            let (events, release) = AsyncStream<Void>.makeStream()
            let id = UUID()
            waiting.append((id, release))
            defer { waiting.removeAll { $0.id == id } }
            if stage == .approval, let url = URL(string: "https://example.com") { approval(url) }
            for await _ in events { break }
            try Task.checkCancellation()
        }
        let name = request.machine.name
        let terminal = ExamplePTY(name: name) { [weak self] in self?.inputStatus = $0 }
        connections[request.tab] = terminal
        attempts[request.tab, default: 0] += 1
        let number = attempts[request.tab, default: 1]
        let command = request.command.starts(with: "tmux new -A -s mobile".utf8) ? "tmux mobile \(number)\r\n" : ""
        terminal.say("\r\n\(name) · Conexão \(number)\r\n\(command)$ ")
        return terminal
    }

    func continueLogin() {
        guard !waiting.isEmpty else { return }
        let release = waiting.removeFirst().release
        release.yield(())
        release.finish()
    }

    func end(_ tab: SessionTab, _ reason: EndReason) { connections[tab.id]?.end(reason) }

    func paste(_ tab: SessionTab, in window: SessionTabWindow) {
        guard let terminal = connections[tab.id], let live = tab.live, live.status.canWrite else { return }
        slow = terminal
        terminal.block()
        live.paste("texto em trânsito", from: .extraKey, in: window.inputScene)
    }

    func releasePaste() { slow?.release(); slow = nil }

    private var moving: [String: UInt64] = [:]
    static let activityType = "tech.intrador.tailterm.example.tabs"

    func activateWindow() { requestWindow(tab: nil) }
    func move(_ tab: SessionTab) { requestWindow(tab: tab.id) }

    private func requestWindow(tab: UInt64?) {
        guard UIApplication.shared.supportsMultipleScenes else { return }
        let activity = NSUserActivity(activityType: Self.activityType)
        let token = UUID().uuidString
        if let tab {
            moving[token] = tab
            activity.userInfo = ["move": token]
        }
        let request = UISceneSessionActivationRequest(role: .windowApplication, userActivity: activity, options: nil)
        UIApplication.shared.activateSceneSession(for: request) { [weak self] _ in
            Task { @MainActor in self?.moving[token] = nil }
        }
    }

    func receiveMove(_ activity: NSUserActivity, in window: SessionTabWindow) {
        guard activity.activityType == Self.activityType,
              let token = activity.userInfo?["move"] as? String,
              let id = moving.removeValue(forKey: token), let tab = tabs.tab(id) else { return }
        tabs.move(tab, to: window)
    }
}

private struct ExampleStore<Value: Sendable>: MachineStore {
    let value: Value?
    init(_ value: Value? = nil) { self.value = value }
    func load() -> Value? { value }
    func save(_ value: Value) throws { throw StorageFailure.save }
}

private struct ExampleCache: MachineCacheStorage {
    func load() -> MachineCache? { nil }
    func save(_ value: MachineCache) {}
    func remove() {}
}

private final class ExampleTrust: TrustStorage {
    func read() -> TrustContainer {
        TrustContainer(marker: false, record: .missing, integrityKey: false, matchesInstallation: false, contentIdentity: Data())
    }
    func discardOrphan() {}
    func replace(_ value: Data) throws { throw StorageFailure.save }
}

private final class ExamplePTY: LoginTerminal {
    private struct State {
        var gate: AsyncStream<Void>?
        var release: AsyncStream<Void>.Continuation?
        var ended = false
    }

    private let state = Mutex(State())
    private let output = AsyncStream<PTYEvent>.makeStream()
    private let name: String
    private let report: @MainActor @Sendable (String) -> Void

    init(name: String, report: @escaping @MainActor @Sendable (String) -> Void) {
        self.name = name
        self.report = report
    }

    var cause: AccessError? { nil }
    func say(_ text: String) { output.continuation.yield(.stdout(Array(text.utf8))) }
    func read() async -> PTYEvent? {
        for await event in output.stream { return event }
        return nil
    }

    func block() {
        let (gate, release) = AsyncStream<Void>.makeStream()
        state.withLock {
            $0.release?.finish()
            ($0.gate, $0.release) = (gate, release)
        }
    }

    func release() {
        state.withLock {
            $0.release?.finish()
            ($0.gate, $0.release) = (nil, nil)
        }
    }

    func send(_ bytes: [UInt8]) async throws {
        if let gate = state.withLock({ $0.gate }) {
            await report("Colagem aguardando em \(name)")
            for await _ in gate {}
        }
        try Task.checkCancellation()
        guard await probe() else { throw CancellationError() }
        say(String(decoding: bytes, as: UTF8.self))
        await report("Entrada recebida em \(name)")
    }

    func resize(_ grid: Shell.Grid) {}
    func probe() async -> Bool { state.withLock { !$0.ended } }
    func close() async { end(.closedByOwner) }

    func end(_ reason: EndReason) {
        let first = state.withLock { value in
            defer { value.ended = true }
            return !value.ended
        }
        guard first else { return }
        release()
        output.continuation.yield(.ended(reason))
        output.continuation.finish()
    }
}
#endif
