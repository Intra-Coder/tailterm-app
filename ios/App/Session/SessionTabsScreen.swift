import KeySettings
import Machines
import SwiftUI

/// The host supplies window navigation and the actions owned by other screens.
struct SessionTabsScreen: View {
    struct Actions {
        var machines: () -> Void
        var files: (Machine) -> Void
        var extraKeys: () -> Void
        var move: ((SessionTab) -> Void)?
    }

    let tabs: SessionTabs
    let window: SessionTabWindow
    var keys: KeyPreferences?
    var covered = false
    let actions: Actions
    @Environment(\.openURL) private var openURL
    @State private var closing: SessionTab?
    @AccessibilityFocusState private var focusedTab: UInt64?

    var body: some View {
        if let tab = tabs.visible(in: window) {
            VStack(spacing: 0) {
                header(tab)
                if tabs.tabs.count > 1 { strip(tab) }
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
                if let failure = tab.failure {
                    ScrollView {
                        Text(failure).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                    .frame(maxHeight: 140)
                    .accessibilityIdentifier("tabs-failure")
                }
                if let live = tab.live, live.holder == window.terminal.id {
                    SessionScreen(live: live, window: window.terminal, keys: keys, covered: covered,
                                  retry: { tabs.reconnect(tab) }, closeTab: { confirmClose(tab) },
                                  machines: actions.machines, options: nil,
                                  disconnect: { tabs.disconnect(tab) }, tabStatus: tab.status)
                        .id(tab.id)
                } else {
                    Spacer()
                    if tab.status == .ended {
                        Button("Reconectar") { tabs.reconnect(tab) }
                            .frame(minHeight: 44)
                    } else {
                        ProgressView().accessibilityLabel("Conectando")
                    }
                    Spacer()
                }
            }
            .foregroundStyle(Color(SessionScheme.barText))
            .tint(Color(SessionScheme.accent))
            .background(Color(SessionScheme.background))
            .alert("Fechar aba?", isPresented: Binding(
                get: { closing != nil }, set: { if !$0 { closing = nil } }
            ), presenting: closing) { tab in
                Button("Cancelar", role: .cancel) {}
                Button("Fechar aba", role: .destructive) {
                    if tabs.visible(in: window) === tab { tabs.close(tab) }
                }
            } message: { tab in
                Text("Comandos em execução em \(tab.name) podem parar.")
            }
            .onChange(of: tab.id) { _, id in
                closing = nil
                if tabs.tab(id)?.live?.keepsKeyboardClosed != true { focusedTab = id }
            }
        }
    }

    private func header(_ tab: SessionTab) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Button(action: actions.machines) {
                Image(systemName: "sidebar.left").frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Máquinas")
            .accessibilityIdentifier("tabs-machines")
            if tabs.tabs.count == 1 {
                tabLabel(tab)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityFocused($focusedTab, equals: tab.id)
            } else {
                Spacer()
            }
            menu(tab)
        }
        .padding(.horizontal, 4)
        .background(Color(SessionScheme.bar))
    }

    private func strip(_ current: SessionTab) -> some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(tabs.tabs) { tab in
                        let selected = current === tab
                        Button { tabs.select(tab, in: window) } label: {
                            tabLabel(tab)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .frame(minHeight: 44, alignment: .leading)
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
                .padding(.horizontal, 8).padding(.bottom, 6)
            }
            .accessibilityIdentifier("session-tab-strip")
            .onChange(of: current.id, initial: true) { _, id in scroll.scrollTo(id) }
        }
        .background(Color(SessionScheme.bar))
    }

    private func tabLabel(_ tab: SessionTab) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: tabs.title(tab)).font(.headline)
            Label(tab.status.title, systemImage: tab.status.symbol).font(.caption)
            if let other = tabs.owner(of: tab), other !== window {
                Text("Em outra janela").font(.caption)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 250, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func confirmClose(_ tab: SessionTab) {
        guard tabs.visible(in: window) === tab else { return }
        if tab.warnsBeforeClosing { closing = tab }
        else { tabs.close(tab) }
    }

    @ViewBuilder private func moveAction(_ tab: SessionTab) -> some View {
        if let move = actions.move, tabs.owner(of: tab) === window {
            Button("Mover para nova janela", systemImage: "macwindow.badge.plus") { move(tab) }
        }
    }

    private func menu(_ tab: SessionTab) -> some View {
        Menu {
            if let live = tab.live {
                Section {
                    Button("A− Diminuir fonte") { live.resizeFont { $0.smaller() } }
                        .disabled(!live.status.canShrink)
                    Button("A+ Aumentar fonte") { live.resizeFont { $0.larger() } }
                        .disabled(!live.status.canGrow)
                }
                .menuActionDismissBehavior(.disabled)
                Button("Copiar tela", systemImage: "doc.on.doc") { live.copyVisible(selection: false) }
            }
            Button("Arquivos", systemImage: "folder") { actions.files(tab.machine) }
            Button("Teclas extras", systemImage: "keyboard", action: actions.extraKeys)
            if tab.status == .ended {
                Button("Reconectar", systemImage: "arrow.clockwise") { tabs.reconnect(tab) }
                    .keyboardShortcut("r", modifiers: .command)
            } else {
                Button("Desconectar", systemImage: "xmark.circle") { tabs.disconnect(tab) }
            }
            Button("Fechar aba", systemImage: "xmark") { confirmClose(tab) }
                .keyboardShortcut("w", modifiers: .command)
            moveAction(tab)
            Button("Desconectar todas", systemImage: "power", role: .destructive) { tabs.disconnectAll() }
                .disabled(!tabs.tabs.contains { $0.status != .ended })
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44)
        }
        .accessibilityLabel("Ações da sessão")
        .accessibilityIdentifier("tabs-actions")
    }
}
