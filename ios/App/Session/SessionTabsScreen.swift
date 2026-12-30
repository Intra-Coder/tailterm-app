import KeySettings
import Machines
import SwiftUI
import TerminalInput

/// The host supplies window navigation and the actions owned by other screens.
struct SessionTabsScreen: View {
    struct Actions {
        var machines: () -> Void
        var files: (Machine) -> Void
        var extraKeys: () -> Void
        var move: ((SessionTab) -> Void)?
        var options: (() -> Void)?
    }

    let tabs: SessionTabs
    let window: SessionTabWindow
    var keys: KeyPreferences?
    var covered = false
    var product = false
    var address: AddressNotice?
    let actions: Actions
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    @ScaledMetric(relativeTo: .body) private var barHeight = 62.0
    @State private var showsPicker = false
    @State private var confirmation: Confirmation?
    @AccessibilityFocusState private var focusedTab: UInt64?

    @MainActor private enum Confirmation {
        case close(SessionTab)
        case disconnect(SessionTabs.Disconnection)

        var title: String {
            switch self {
            case .close: "Fechar aba?"
            case .disconnect(let request): "Desconectar as \(request.count) sessões?"
            }
        }

        var button: String {
            switch self {
            case .close: "Fechar aba"
            case .disconnect: "Desconectar todas"
            }
        }

        var message: String {
            switch self {
            case .close(let tab): "Comandos em execução em \(tab.name) podem parar."
            case .disconnect: "Os comandos em execução nas sessões sem tmux podem ser interrompidos."
            }
        }
    }

    var body: some View {
        if let tab = tabs.visible(in: window) {
            VStack(spacing: 0) {
                if !hidesBar(tab) { header(tab) }
                if let url = tab.approval {
                    ScrollView {
                        VStack(alignment: .leading) {
                            Text("Aprovação necessária").font(.headline)
                            Button("Abrir aprovação") { openURL(url) }.frame(minHeight: 44)
                            Button("Cancelar aprovação") { tabs.cancelApproval(tab) }.frame(minHeight: 44)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                    .defaultScrollAnchor(.top)
                    .frame(maxHeight: 180)
                }
                if !product, let failure = tab.failure {
                    ScrollView {
                        Text(failure).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                    .frame(maxHeight: 140)
                    .accessibilityIdentifier("tabs-failure")
                }
                if let live = tab.live, live.holder == window.inputScene {
                    SessionScreen(live: live, window: tab.presentation, keys: keys,
                                  covered: covered || showsPicker || confirmation != nil,
                                  retry: { tabs.reconnect(tab) }, closeTab: { confirmClose(tab) },
                                  machines: actions.machines, options: actions.options,
                                  disconnect: { tabs.disconnect(tab) }, address: address, tabStatus: tab.status,
                                  leaseWindow: window.inputScene)
                        .id(tab.id)
                } else if product {
                    ConnectionView(window: tab.presentation, retry: { tabs.reconnect(tab) }, back: {
                        if tab.status == .connecting { tabs.cancelLogin(tab) }
                        else { actions.machines() }
                    }, options: { actions.options?() }, machines: actions.machines,
                                   show: { ConnectionScenes.shared.showAsker(of: tab.presentation) }, address: address)
                } else {
                    Spacer()
                    if tab.status == .ended {
                        Button("Reconectar") { tabs.reconnect(tab) }.frame(minHeight: 44)
                    } else {
                        ProgressView().accessibilityLabel("Conectando")
                    }
                    Spacer()
                }
            }
            .foregroundStyle(Color(SessionScheme.barText))
            .tint(Color(SessionScheme.accent))
            .background(Color(SessionScheme.background))
            .toolbarVisibility(.hidden, for: .navigationBar)
            .sheet(isPresented: $showsPicker) { picker(tab) }
            .alert(confirmation?.title ?? "", isPresented: Binding(
                get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
            ), presenting: confirmation) { action in
                Button("Cancelar", role: .cancel) {}
                Button(action.button, role: .destructive) {
                    switch action {
                    case .close(let tab):
                        if tabs.visible(in: window) === tab { tabs.close(tab) }
                    case .disconnect(let request): tabs.disconnect(request)
                    }
                }
            } message: { action in Text(action.message) }
            .onChange(of: tab.id) { _, id in
                if case .close = confirmation { confirmation = nil }
                if tabs.tab(id)?.live?.keepsKeyboardClosed != true { focusedTab = id }
            }
        }
    }

    private func hidesBar(_ tab: SessionTab) -> Bool {
        guard let live = tab.live else { return false }
        return height == .compact && live.showsKeyboard && !HardwareKeyboard.shared.isConnected && !live.hasEnded
    }

    private func header(_ tab: SessionTab) -> some View {
        HStack(spacing: 4) {
            Button(action: actions.machines) {
                Image(systemName: "sidebar.left").frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Máquinas")
            .accessibilityIdentifier(product ? "show-machines" : "tabs-machines")
            Group {
                if tabs.tabs.count == 1 {
                    compactLabel(tab)
                        .accessibilityLabel(spoken(tab))
                        .accessibilityFocused($focusedTab, equals: tab.id)
                } else if typeSize.isAccessibilitySize {
                    Button { showsPicker = true } label: {
                        compactLabel(tab, position: position(of: tab))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(spoken(tab) + ", " + position(of: tab))
                    .accessibilityHint("Mostra as sessões")
                    .accessibilityIdentifier("session-tab-picker")
                } else {
                    strip(tab)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            menu(tab)
        }
        .padding(.horizontal, 4)
        .frame(height: barHeight)
        .background(Color(SessionScheme.bar))
    }

    private func strip(_ current: SessionTab) -> some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(tabs.tabs) { tab in
                        let selected = current === tab
                        Button { tabs.select(tab, in: window) } label: {
                            compactLabel(tab)
                                .padding(.horizontal, 8)
                                .frame(minHeight: 44)
                                .frame(maxWidth: 200)
                                .background(Color(selected ? SessionScheme.key : SessionScheme.bar),
                                            in: RoundedRectangle(cornerRadius: 8))
                                .overlay(alignment: .bottom) {
                                    if selected {
                                        Capsule().fill(Color(SessionScheme.accent))
                                            .frame(height: 3).padding(.horizontal, 8)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(spoken(tab))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("session-tab-\(tab.id)")
                        .accessibilityFocused($focusedTab, equals: tab.id)
                        .contextMenu { moveAction(tab) }
                        .simultaneousGesture(DragGesture(minimumDistance: 28).onEnded { drag in
                            if abs(drag.translation.height) >= 60,
                               abs(drag.translation.height) > abs(drag.translation.width),
                               tabs.owner(of: tab) === window { actions.move?(tab) }
                        })
                        .id(tab.id)
                    }
                }
                .padding(.horizontal, 2)
                .frame(height: barHeight)
            }
            .accessibilityIdentifier("session-tab-strip")
            .onChange(of: current.id, initial: true) { _, id in scroll.scrollTo(id, anchor: .center) }
            .onChange(of: tabs.tabs.map(\.id)) { scroll.scrollTo(current.id, anchor: .center) }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { _ in
                scroll.scrollTo(current.id, anchor: .center)
            }
        }
    }

    private func compactLabel(_ tab: SessionTab, position: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: tab.status.symbol)
                Text(verbatim: tab.name).lineLimit(1)
                if let number = tabs.number(tab) {
                    Text("· \(number)").fixedSize()
                }
            }
            .font(.headline)
            if let position {
                Text(position).font(.caption).lineLimit(1)
            } else if tab.status != .connected {
                Text(tab.status.title).font(.caption).lineLimit(1)
            }
        }
        .frame(minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
    }

    private func picker(_ current: SessionTab) -> some View {
        NavigationStack {
            List(tabs.tabs) { tab in
                Button {
                    tabs.select(tab, in: window)
                    showsPicker = false
                } label: {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: tabs.title(tab)).font(.headline)
                            Label(tab.status.title, systemImage: tab.status.symbol).font(.subheadline)
                            if elsewhere(tab) { Text("Em outra janela").font(.subheadline) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if current === tab { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(spoken(tab))
                .accessibilityAddTraits(current === tab ? .isSelected : [])
                .accessibilityIdentifier("session-tab-\(tab.id)")
                .contextMenu { moveAction(tab) }
            }
            .navigationTitle("Sessões")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fechar") { showsPicker = false }.frame(minHeight: 44) }
        }
        .tint(Color(uiColor: .label))
    }

    private func position(of tab: SessionTab) -> String {
        let index = tabs.tabs.firstIndex { $0 === tab } ?? 0
        return "\(index + 1) de \(tabs.tabs.count)"
    }

    private func elsewhere(_ tab: SessionTab) -> Bool {
        tabs.owner(of: tab).map { $0 !== window } ?? false
    }

    private func spoken(_ tab: SessionTab) -> String {
        "\(tabs.title(tab)), \(tab.status.title)" + (elsewhere(tab) ? ", em outra janela" : "")
    }

    private func confirmClose(_ tab: SessionTab) {
        guard tabs.visible(in: window) === tab else { return }
        if tab.warnsBeforeClosing { confirmation = .close(tab) }
        else { tabs.close(tab) }
    }

    @ViewBuilder private func moveAction(_ tab: SessionTab) -> some View {
        if let move = actions.move, tabs.owner(of: tab) === window {
            Button("Mover para nova janela", systemImage: "macwindow.badge.plus") { move(tab) }
        }
    }

    private func menu(_ tab: SessionTab) -> some View {
        let canDisconnectAll = tabs.disconnection() != nil
        return Menu {
            if let live = tab.live {
                Section {
                    Button(product ? "Diminuir fonte" : "A− Diminuir fonte") { live.resizeFont { $0.smaller() } }
                        .disabled(!live.status.canShrink)
                    Button(product ? "Aumentar fonte" : "A+ Aumentar fonte") { live.resizeFont { $0.larger() } }
                        .disabled(!live.status.canGrow)
                }
                .menuActionDismissBehavior(.disabled)
                if live.status.selecting {
                    Button("Copiar seleção", systemImage: "doc.on.doc") { live.copyVisible() }
                }
                Button("Copiar tela", systemImage: "doc.on.doc") { live.copyVisible(selection: false) }
                Button("Selecionar tudo", systemImage: "selection.pin.in.out") { live.input.select(.all) }
                if let canvas = live.canvas, live.showsKeyboard {
                    Button("Ocultar teclado", systemImage: "keyboard.chevron.compact.down") { _ = canvas.resignFirstResponder() }
                }
            }
            Button("Arquivos", systemImage: "folder") { actions.files(tab.machine) }
            Button("Teclas extras", systemImage: "keyboard", action: actions.extraKeys)
            if let options = actions.options {
                Button("Opções da máquina", systemImage: "slider.horizontal.3", action: options)
            }
            if tab.status == .ended {
                Button("Reconectar", systemImage: "arrow.clockwise") { tabs.reconnect(tab) }
                    .keyboardShortcut("r", modifiers: .command)
            }
            if tab.status != .ended || canDisconnectAll {
                Section {
                    Button("Desconectar", systemImage: "xmark.circle") { tabs.disconnect(tab) }
                        .disabled(tab.status == .ended)
                    if canDisconnectAll {
                        Button("Desconectar todas", systemImage: "power", role: .destructive) {
                            guard let request = tabs.disconnection() else { return }
                            if request.needsConfirmation { confirmation = .disconnect(request) }
                            else { tabs.disconnect(request) }
                        }
                    }
                }
            }
            Button("Fechar aba", systemImage: "xmark") { confirmClose(tab) }
                .keyboardShortcut("w", modifiers: .command)
            moveAction(tab)
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44)
        }
        .accessibilityLabel("Ações da sessão")
        .accessibilityIdentifier(product ? "session-actions" : "tabs-actions")
    }
}
