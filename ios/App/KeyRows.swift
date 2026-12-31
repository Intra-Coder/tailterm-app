import KeySettings
import SwiftUI
import WorkspaceLayout

struct MoveMenu: View {
    let name: String
    let id: String
    let index: Int
    let count: Int
    let move: (Int) -> Void

    @ViewBuilder private var actions: some View {
        if index > 0 { Button("Mover para cima", systemImage: "arrow.up") { move(index - 1) } }
        if index + 1 < count { Button("Mover para baixo", systemImage: "arrow.down") { move(index + 1) } }
    }

    var body: some View {
        if count > 1 {
            Menu { actions } label: {
                Image(systemName: "arrow.up.arrow.down").frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Mover \(name)")
            .accessibilityIdentifier("move-" + id)
            .accessibilityActions { actions }
        }
    }
}

struct KeyRows: View {
    @Binding var selection: KeyPreferences.Selection
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    private var palette: WorkspacePalette { scheme == .dark ? .dark : .light }
    private var draft: KeyLayout { selection.editor.draft }

    var body: some View {
        Section {
            if selection.damaged { Text("Não foi possível ler suas teclas. O padrão está em uso.") }
            preview
            Toggle("Mostrar com teclado físico", isOn: $selection.physical)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            HStack {
                Text("Amostra").foregroundStyle(palette.color(.onSurfaceVariant))
                Spacer()
                Menu {
                    Button("Restaurar padrão") {
                        selection.editor.edit(.restoreDefaults)
                        selection.physical = false
                    }
                    .disabled(draft == KeyLayout() && !selection.physical)
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }.accessibilityLabel("Mais opções")
            }
        }
        Section {
            ForEach(Array(draft.order.enumerated()), id: \.element) { index, key in
                let locked = draft.shown == [key]
                let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    Toggle(key.title, isOn: Binding(
                        get: { draft.shown.contains(key) },
                        set: { _ in selection.editor.edit(.toggle(key)) }
                    ))
                    .disabled(locked)
                    .frame(minHeight: 44)
                    MoveMenu(name: key.title, id: key.rawValue, index: index, count: draft.order.count) {
                        selection.editor.edit(.move(key, to: $0))
                    }
                }
                if locked { Text("Pelo menos uma tecla fica visível") }
            }
            .onMove { from, to in
                guard let index = from.first else { return }
                selection.editor.edit(.move(draft.order[index], to: to > index ? to - 1 : to))
            }
        } footer: {
            Text("Escolha as teclas mostradas sob o terminal e arraste para mudar a ordem. Vale para todas as sessões.")
        }
    }

    private var preview: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(Array(draft.rowGroups.enumerated()), id: \.offset) { _, group in
                    HStack(spacing: 4) {
                        ForEach(Array(group.enumerated()), id: \.offset) { _, cap in
                            Text(cap.symbol)
                                .font(.body.monospaced())
                                .padding(.horizontal, 6)
                                .frame(minWidth: 40, minHeight: 40)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.color(.onSurfaceVariant)))
                                .accessibilityLabel(cap.spoken)
                        }
                    }
                }
            }.padding(2)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private extension ExtraKey {
    var title: String {
        switch self {
        case .escape: "Esc"
        case .paste: "Colar"
        case .arrows: "Setas"
        case .pipe: "Barra vertical"
        case .slash: "Barra"
        case .dash: "Hífen"
        case .tilde: "Til"
        case .pageUp: "PgUp"
        case .pageDown: "PgDn"
        default: rawValue
        }
    }
}

extension KeyCap {
    var symbol: String {
        switch self {
        case .escape: "Esc"
        case .paste: "Colar"
        case .ctrl: "Ctrl"
        case .alt: "Alt"
        case .tab: "Tab"
        case .left: "←"
        case .up: "↑"
        case .down: "↓"
        case .right: "→"
        case .pipe: "|"
        case .slash: "/"
        case .dash: "-"
        case .tilde: "~"
        case .home: "Home"
        case .end: "End"
        case .pageUp: "PgUp"
        case .pageDown: "PgDn"
        }
    }

    var spoken: String {
        switch self {
        case .left: "Seta para a esquerda"
        case .up: "Seta para cima"
        case .down: "Seta para baixo"
        case .right: "Seta para a direita"
        case .pipe: "Barra vertical"
        case .slash: "Barra"
        case .dash: "Hífen"
        case .tilde: "Til"
        default: symbol
        }
    }
}
