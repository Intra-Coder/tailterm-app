import Machines
import SwiftUI
import WorkspaceLayout

/// The page of a Machine before its Session opens, or after it closes.
struct ConnectionView: View {
    let window: ConnectionWindow
    let retry: () -> Void
    let back: () -> Void
    let options: () -> Void
    let machines: () -> Void
    /// Brings the window that asks to the front.
    let show: () -> Void
    var address: AddressNotice?
    /// For tests: the symbol above the title came on screen.
    var symbolAppeared: () -> Void = {}
    private func cancel() {
        if window.connectingAddress { window.cancelAddressLogin() } else { back() }
    }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var textSize
    @AccessibilityFocusState private var titleFocused: Bool
    private var palette: WorkspacePalette { scheme == .dark ? .dark : .light }
    private var name: String { window.machine?.name ?? "" }

    var body: some View {
        GeometryReader { space in
            ScrollView { page.frame(maxWidth: .infinity, minHeight: space.size.height) }
                // Each state starts at its top, however long the last one was.
                .id(title)
        }
        .foregroundStyle(palette.color(.onSurface))
        .background(Color("Surface"))
        .safeAreaInset(edge: .bottom) { buttons }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color("Surface"), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onChange(of: title) { _, value in
            if case .ended = window.phase {
                if titleFocused, let spoken { AccessibilityNotification.Announcement(spoken).post() }
                else { titleFocused = true }
            } else {
                // Both, once: another window that takes over the question changes neither.
                let spoken = window.elsewhere == nil ? value : [value, text].compactMap(\.self).joined(separator: ". ")
                AccessibilityNotification.Announcement(spoken).post()
            }
        }
    }

    static let showFailed = "Não foi possível mostrar a outra janela."

    private var page: some View {
        VStack(spacing: 12) {
            if drawsSymbol {
                symbol
                    .font(.largeTitle).foregroundStyle(palette.color(.onSurfaceVariant))
                    .frame(minHeight: 44).accessibilityHidden(true)
                    .onAppear(perform: symbolAppeared)
            }
            Text(verbatim: title)
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                .accessibilityLabel(Text(verbatim: spoken ?? title))
                .accessibilityFocused($titleFocused)
                .accessibilityIdentifier("connection-title")
            if let text {
                Text(verbatim: address?.display(text) ?? text).font(.body).foregroundStyle(palette.color(.onSurfaceVariant))
                    .accessibilityIdentifier("connection-text")
                    .accessibilityHidden(spoken != nil)
            }
            if window.pageFailed, let address = window.approval?.text {
                Text(verbatim: address).font(.body.monospaced()).textSelection(.enabled)
                    .accessibilityIdentifier("approval-address")
            }
            if window.showFailed {
                Text(Self.showFailed).font(.body).foregroundStyle(palette.color(.onSurfaceVariant))
                    .accessibilityIdentifier("show-failed")
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(maxWidth: 540)
    }

    /// At the accessibility sizes the text takes the place of the symbol. The progress of a login stays.
    private var drawsSymbol: Bool {
        guard textSize.isAccessibilitySize else { return true }
        guard case .connecting = window.phase else { return false }
        return window.elsewhere == nil && window.approval == nil
    }

    @ViewBuilder private var symbol: some View {
        switch window.phase {
        case .connecting where window.elsewhere != nil: Image(systemName: "macwindow.on.rectangle")
        case .connecting where window.approval == nil: ProgressView().controlSize(.large)
        case .connecting: Image(systemName: "person.badge.key")
        case .open, .filesOpen: EmptyView()
        case .unavailable: Image(systemName: "lock")
        case .ended: Image(systemName: "xmark.circle")
        }
    }

    private var title: String {
        switch window.phase {
        case .unavailable: "Entrar em \(name) ainda não está disponível"
        case .connecting where window.elsewhere != nil: "Responda na outra janela"
        case .connecting where window.pageFailed: ApprovalPage.failure
        case .connecting where window.approval != nil: ApprovalPage.title(name)
        case .connecting: "Conectando a \(name)…"
        case .open, .filesOpen: name
        case .ended(let ending): (address?.ending ?? ending).title
        }
    }

    /// The title then says the text too, and VoiceOver reads both when it moves there.
    private var spoken: String? {
        if case .ended(let ending) = window.phase { (address?.ending ?? ending).spoken } else { nil }
    }

    private var text: String? {
        switch window.phase {
        case .unavailable: "Esta versão ainda não consegue conferir a identidade das máquinas."
        case .connecting where window.elsewhere != nil:
            "Diga lá se você confia em \(name). A resposta vale para esta janela também."
        case .connecting where window.pageFailed: ApprovalPage.instructions
        case .connecting where window.approval != nil:
            "Entre no Tailscale e aprove o acesso. A conexão continua sozinha. Pode levar até 30 minutos."
        case .connecting, .open, .filesOpen: nil
        case .ended(let ending): (address?.ending ?? ending).text
        }
    }

    @ViewBuilder private var buttons: some View {
        VStack(spacing: 8) {
            switch window.phase {
            case .unavailable: action("Opções da máquina", "connection-options", options)
            case .connecting where window.elsewhere != nil:
                action("Mostrar", "connection-show", prominent: true, show)
                action("Cancelar", "connection-cancel", cancel)
            case .connecting where window.approval != nil:
                action(window.pageFailed ? ApprovalPage.retry : "Abrir página", "approval-open", prominent: true) { window.openPage() }
                action("Cancelar", "connection-cancel", cancel)
            case .connecting: action("Cancelar", "connection-cancel", cancel)
            case .open, .filesOpen: EmptyView()
            case .ended(let ending):
                if let text = ending.retry { action(text, "connection-retry", prominent: true, retry) }
                switch ending.second {
                case .back: action("Voltar", "connection-back", back)
                case .list: action("Ver máquinas", "connection-list", prominent: true, machines)
                case .options: action("Opções da máquina", "connection-options", options)
                case .machines:
                    if let address, let connect = address.connect {
                        action(address.display(address.title), "connection-address", prominent: true, connect)
                            .accessibilityLabel(address.title)
                    }
                    action("Ver máquinas", "connection-machines", prominent: address?.connect == nil, machines)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: 540)
        .frame(maxWidth: .infinity)
        .background(Color("Surface"))
    }

    @ViewBuilder
    private func action(_ title: String, _ id: String, prominent: Bool = false, _ perform: @escaping () -> Void) -> some View {
        if prominent {
            WideButton(title: title, perform: perform).buttonStyle(.borderedProminent)
                .foregroundStyle(palette.color(.onPrimary)).accessibilityIdentifier(id)
        } else {
            WideButton(title: title, perform: perform).buttonStyle(.bordered).accessibilityIdentifier(id)
        }
    }
}

/// The full width of the column, and as many lines as the text needs.
struct WideButton: View {
    let title: String
    let perform: () -> Void
    var body: some View {
        Button(action: perform) {
            Text(title).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: 32)
        }
    }
}
