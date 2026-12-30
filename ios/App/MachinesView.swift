import Machines
import SwiftUI
import WorkspaceLayout

enum PreferencePage: Identifiable {
    case add, options(Machine), settings, seeds
    var id: String {
        switch self {
        case .add: "add"
        case .options: "options"
        case .settings: "settings"
        case .seeds: "seeds"
        }
    }
}

@Observable @MainActor
final class MachinesWindow {
    var services: MachineServices?
    var state: MachineListState?
    var browser = MachineBrowser()
    var sheet: PreferencePage?
    var manualDamage = false
    var seedDamage = false
    var position: String?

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
            if !update.searchable { browser.closeSearch() }
            if update.manualReadFailed {
                manualDamage = await services.files.canReplaceManual(trust: services.trust)
            } else { manualDamage = false }
            if case .failed(.seedsUnreadable, _) = update.phase {
                seedDamage = (try? services.files.damaged(.seeds)) != nil
            } else { seedDamage = false }
            state = update
        }
    }

    var content: MachineBrowser.Content? {
        var copy = browser
        return state.map { copy.content(for: $0) }
    }
}

struct MachinesView: View {
    @Bindable var window: MachinesWindow
    let selected: UInt64?
    let connected: String?
    let open: (Page) -> Void
    let connect: (Machine) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    private var palette: WorkspacePalette { scheme == .dark ? .dark : .light }
    private var list: MachineList? { window.services?.list }

    var body: some View {
        Group {
            if let state = window.state, state.searchable {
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
                Button("Ajustes", systemImage: "gearshape") { window.sheet = .settings }
                    .accessibilityIdentifier("settings")
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        .disabled(window.services == nil)
        .onChange(of: announcement) { _, value in
            if let value { AccessibilityNotification.Announcement(value).post() }
        }
    }

    private var announcement: String? {
        guard let state = window.state else { return nil }
        var result = state.manualReadFailed ? "Não foi possível ler as máquinas que você adicionou. " : ""
        switch state.phase {
        case .loading: result += "Buscando a lista de máquinas…"
        case .empty: result += "Nenhuma máquina ainda"
        case .ready: result += "Todas as máquinas · \(state.machines.count)"
        case .failed(let reason, _): result += failure(reason)
        }
        return result
    }

    @ViewBuilder private var refreshableDirectory: some View {
        if window.services?.sample == true {
            directory.refreshable { await list?.refreshIfIdle() }
                .background { Button("Atualizar") { refresh() }.keyboardShortcut("r").hidden() }
        } else { directory }
    }

    private var directory: some View {
        List {
            if window.services?.sample == true && window.services?.access == nil {
                Text("Exemplo sem conexão")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.color(.onSurface))
                    .listRowBackground(palette.color(.surface))
            }
            if window.state?.manualReadFailed == true {
                notice {
                    Text("Não foi possível ler as máquinas que você adicionou").font(.headline)
                    Text("Elas não foram apagadas.")
                    if window.manualDamage { Text("Se não voltarem, adicione-as de novo.") }
                    action("Tentar de novo") {
                        DeviceEvents.shared.retry()
                        refresh()
                    }
                    if window.manualDamage {
                        action("Adicionar máquina") { window.sheet = .add }.accessibilityIdentifier("replace-manual")
                    }
                }
            }
            if let source = window.state?.source, let age = window.state?.age {
                Text("Lista obtida de \(source.seed) · \(age.text)")
                    .font(.subheadline).foregroundStyle(palette.color(.onSurfaceVariant))
                    .listRowBackground(palette.color(.surface))
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch window.content {
            case .none: loading
            case .groups(let groups): sections(groups)
            case let .matches(text, matches):
                if matches.isEmpty {
                    notice {
                        Text("Nenhuma máquina com “\(text)” no nome.")
                        action("Limpar a busca") { window.browser.search("") }
                    }
                } else { rows(matches) }
            }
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
    }

    @ViewBuilder
    private func sections(_ groups: MachineBrowser.Groups) -> some View {
        switch groups.phase {
        case .loading: loading
        case .empty:
            ContentUnavailableView("Nenhuma máquina ainda", systemImage: "desktopcomputer",
                                   description: Text("Toque em Adicionar para incluir a primeira."))
                .listRowBackground(Color("Surface"))
        case .ready:
            if groups.noneOnline {
                notice {
                    Text("Nenhuma máquina online.")
                    action("Atualizar") { refresh() }
                }
            }
        case .failed(let reason, let cache):
            notice {
                Text(failure(reason)).font(.headline)
                if reason == .seedsUnreadable {
                    Text(groups.total > 0 ? "Nada foi apagado. A lista anterior continua aqui." : "Nada foi apagado.")
                } else if cache && groups.total > 0 { Text("A lista anterior continua aqui.") }
                if reason == .noSeeds { action("Configurar") { window.sheet = .seeds } }
                if reason != .noSeeds && (window.services?.sample == true || reason == .seedsUnreadable) { retry }
                if reason == .seedsUnreadable && window.seedDamage {
                    action("Máquinas de consulta…") { window.sheet = .seeds }
                }
                if case .noAnswer = reason, window.services?.sample == false {
                    Text("Você pode adicionar uma máquina pelo nome.")
                    action("Adicionar máquina") { window.sheet = .add }
                }
            }
        }
        if !groups.recent.isEmpty { Section("Recentes") { rows(groups.recent) } }
        if groups.total > 0 {
            Section("Todas as máquinas · \(groups.total)") {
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
            }
        }
    }

    private var loading: some View {
        HStack { ProgressView(); Text("Buscando a lista de máquinas…") }
            .listRowBackground(Color("Surface"))
    }

    private func notice<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4, content: content)
            .fixedSize(horizontal: false, vertical: true)
            .listRowBackground(Color("Surface"))
    }

    private func action(_ label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(label).font(.body.weight(.medium)).frame(minHeight: 44)
                .foregroundStyle(palette.color(.primary))
        }
        .buttonStyle(.borderless)
    }

    private var retry: some View { action("Tentar de novo") { refresh() } }
    private func refresh() { Task { await list?.refreshIfIdle() } }

    private func failure(_ reason: MachineListState.Failure) -> String {
        switch reason {
        case .noSeeds: "Nenhuma máquina de consulta configurada."
        case .seedsUnreadable: "Não foi possível ler as máquinas de consulta"
        case .vpnOff: "Sem conexão com a VPN."
        case .trust(.unavailableNow): "Não foi possível ler as identidades salvas"
        case .trust(.corrupt): "Não foi possível verificar as identidades salvas"
        case .trust: "A lista não foi atualizada"
        case .noAnswer:
            window.services?.sample == true ? "Nenhuma máquina de consulta respondeu." :
                "A busca de máquinas ainda não está disponível nesta versão"
        }
    }

    private func rows(_ machines: [Machine]) -> some View {
        ForEach(machines, id: \.rowID) { machine in
            let connects = window.services?.connects == true
            let demo = window.services?.workspaceExample == true && machine.name == "oficina"
            let user = window.services?.user(machine) ?? machine.loginUser
            let manual = machine.status == .unknown
            let status = manual ? "adicionada manualmente" : machine.status == .online ? "online" : "offline"
            let address = machine.rowAddress.map { $0 + ", " } ?? ""
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                Button {
                    if demo { open(.session(1)) }
                    else if connects { connect(machine) }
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
                            if manual { Text("Manual").font(.caption.bold()).foregroundStyle(palette.color(.primary)) }
                            Group {
                                if size.isAccessibilitySize {
                                    if let address = machine.rowAddress {
                                        Text(verbatim: address.replacingOccurrences(of: ".", with: ".\u{200B}"))
                                    }
                                    Text(verbatim: user)
                                } else {
                                    Text(verbatim: (machine.rowAddress.map { $0 + " · " } ?? "") + user)
                                }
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
                .accessibilityLabel("\(demo || connects ? "Conectar a" : "Opções de") \(machine.name), \(status), \(address)entra como \(user)")
                .accessibilityAddTraits(isSelected(machine, demo: demo) ? .isSelected : [])
                .accessibilityAction(named: "Opções") { window.sheet = .options(machine) }
                .accessibilityIdentifier(demo ? "machine-1" : window.services?.sample == true ? "row-" + machine.name : "machine")
                Button { window.sheet = .options(machine) } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Opções de \(machine.name)")
                .accessibilityHidden(true)
            }
            .contextMenu { options(machine) }
            .listRowBackground(Color("Surface"))
        }
    }

    private func isSelected(_ machine: Machine, demo: Bool) -> Bool {
        demo ? selected == 1 : machine.name == connected
    }

    private func options(_ machine: Machine) -> some View {
        Button("Opções", systemImage: "slider.horizontal.3") { window.sheet = .options(machine) }
    }
}

private extension Machine {
    var rowID: String { magicDNSName ?? name }
}

private extension MachineSource.Age {
    var text: String {
        switch self {
        case .now: "agora"
        case .minutes(let n): "há \(n) min"
        case .hours(let n): "há \(n) h"
        case .days(let n): n == 1 ? "há 1 dia" : "há \(n) dias"
        }
    }
}
