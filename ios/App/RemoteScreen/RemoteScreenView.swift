import RemoteControl
import RemoteScreen
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The caller retains the scene across changes of presentation. Use its own pane or full-screen
/// presentation, with Voltar/Fechar as the exit controls.
struct RemoteScreenWindow: View {
    let scene: RemoteScreenScene
    var approvalView: ((URL, @escaping (Bool) -> Void) -> AnyView)?
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RemoteScreenHost(content: RemoteScreenView(scene: scene, approvalView: approvalView, type: type, scheme: scheme))
            .onChange(of: phase, initial: true) { _, value in scene.phaseChanged(value) }
    }
}

private struct RemoteScreenHost: UIViewControllerRepresentable {
    let content: RemoteScreenView

    func makeUIViewController(context: Context) -> Controller { Controller(rootView: content) }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.rootView = content
        controller.overrideUserInterfaceStyle = content.scheme == .dark ? .dark : .light
        controller.setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
    }

    final class Controller: UIHostingController<RemoteScreenView> {
        private weak var windowScene: UIWindowScene?

        override func viewDidLoad() {
            super.viewDidLoad()
            NotificationCenter.default.addObserver(self, selector: #selector(disconnected(_:)),
                                                   name: UIScene.didDisconnectNotification, object: nil)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if let scene = view.window?.windowScene { windowScene = scene }
        }

        override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            rootView.scene.password = ""
        }

        @objc private func disconnected(_ note: Notification) {
            guard let windowScene, note.object as? UIWindowScene === windowScene else { return }
            rootView.scene.closeWindow()
        }

        override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
            switch rootView.scene.stage {
            case .port, .ended, .leaving: []
            default: [.bottom, .left, .right]
            }
        }
    }
}

private struct RemoteScreenView: View {
    @Bindable var scene: RemoteScreenScene
    let approvalView: ((URL, @escaping (Bool) -> Void) -> AnyView)?
    let type: DynamicTypeSize
    let scheme: ColorScheme
    @AccessibilityFocusState private var statusFocused: Bool
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if scene.live, let frame = scene.frame, let control = scene.control {
                live(frame, control)
            } else if scene.stage == .live {
                Color(uiColor: .systemBackground).accessibilityHidden(true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { panel }
                        .frame(maxWidth: 520, alignment: .leading)
                        .padding(20)
                        .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.top)
                .id(scene.stage)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .onChange(of: scene.stage) {
            copied = false
            statusFocused = true
        }
        .sheet(isPresented: $scene.editingPort) {
            ScrollView {
                RemotePortForm(port: scene.portNumber, changed: true, cancel: { scene.editingPort = false }) {
                    if scene.applyPort($0) {
                        scene.editingPort = false
                        return true
                    }
                    return false
                }
                .padding(20)
            }
        }
        .sheet(item: $scene.page) { page in
            let close: (Bool) -> Void = { scene.closeApproval(page.id, failed: $0) }
            if let approvalView { approvalView(page.url, close) }
            else { ApprovalPage(url: page.url, close: close) }
        }
        .sheet(isPresented: Binding(get: { scene.identity != nil }, set: { if !$0 { scene.identity = nil } })) {
            if let identity = scene.identity {
                RemoteIdentitySheet(machine: scene.name, identity: identity,
                                    cancel: { scene.identity = nil }, confirm: scene.confirmIdentity)
            }
        }
        .environment(\.dynamicTypeSize, type)
        .environment(\.colorScheme, scheme)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                back
                name.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                if scene.stage == .live { disconnect }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    back
                    Spacer()
                    if scene.stage == .live { disconnect }
                }
                name
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private var name: some View {
        Text(scene.name)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var back: some View {
        Button(scene.ending?.closeOnly == true ? "Fechar" : "Voltar", action: scene.leave)
            .remoteTarget()
            .accessibilityIdentifier("remote-back")
    }

    private var disconnect: some View {
        Button(action: scene.disconnect) {
            Image(systemName: "power").font(.title3).frame(width: 44, height: 44)
        }
        .accessibilityLabel("Desconectar")
        .accessibilityIdentifier("remote-disconnect")
    }

    @ViewBuilder private var panel: some View {
        switch scene.stage {
        case .port:
            RemotePortForm(port: scene.portNumber, changed: false, cancel: scene.cancel, open: scene.applyPort)
        case .opening:
            status("Conectando a \(scene.name)…", "Abrindo a Tela remota pelo SSH, na porta \(scene.portNumber).")
            cancel
        case .approval:
            status("\(scene.name) pede sua aprovação",
                   "Entre no Tailscale e aprove o acesso. A Tela remota continua sozinha. Pode levar até 30 minutos.", busy: false)
            if scene.pageFailed {
                Text("Não foi possível abrir a página de aprovação.")
                if let address = scene.approvalAddress {
                    Text("Abra este endereço em outro aparelho:")
                    Text(address).textSelection(.enabled)
                }
            }
            Button(scene.pageFailed ? "Tentar abrir" : "Abrir página", action: scene.openApproval)
                .remoteTarget().disabled(scene.approvalAddress == nil)
            cancel
        case .verifying:
            status("Verificando a conexão…")
            cancel
        case .password:
            status("Senha VNC", "Digite a senha da Tela remota de \(scene.name).", busy: false)
            SecureField("Senha VNC", text: $scene.password)
                .textContentType(.none)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .frame(minHeight: 44)
                .onSubmit(scene.submit)
                .accessibilityIdentifier("remote-password")
            Button("Enviar", action: scene.submit)
                .remoteTarget()
                .buttonStyle(.borderedProminent)
                .disabled(scene.password.isEmpty)
                .accessibilityIdentifier("remote-password-send")
            cancel
        case .firstFrame:
            status("Aguardando a primeira imagem…")
            cancel
        case .ended:
            if scene.connectingAgain { status("Encerrando a conexão anterior…") }
            else if let end = scene.ending { ending(end) }
        case .live, .leaving: EmptyView()
        }
    }

    private var cancel: some View {
        Button("Cancelar", action: scene.cancel).remoteTarget().accessibilityIdentifier("remote-cancel")
    }

    @ViewBuilder private func status(_ title: String, _ detail: String = "", busy: Bool = true) -> some View {
        if busy { ProgressView().accessibilityHidden(true) }
        Text(title)
            .font(.title2.bold())
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($statusFocused)
        if !detail.isEmpty { Text(detail).fixedSize(horizontal: false, vertical: true) }
    }

    @ViewBuilder private func ending(_ end: RemoteScreenEnding) -> some View {
        status(end.title, end.text, busy: false)
        if scene.unreliableInput || end.inputOverflow || !scene.unsentText.isEmpty {
            Text("Parte da última entrada pode não ter chegado a \(scene.name). Confira antes de repetir.")
        }
        if !end.closeOnly, !scene.unsentText.isEmpty {
            Button(copied ? "Copiado" : "Copiar texto pendente") {
                guard !copied else { return }
                remoteCopy(scene.unsentText)
                copied = true
                AccessibilityNotification.Announcement("Copiado").post()
            }
            .remoteTarget()
            .buttonStyle(.bordered)
        }
        if end.details != nil || end.key != nil {
            DisclosureGroup("Detalhes") {
                if let details = end.details { Text(details).padding(.vertical, 8) }
                if let key = end.key {
                    Text("Chave \(key.kind)").font(.headline)
                    Text(verbatim: key.groups).font(.body.monospaced())
                        .accessibilityLabel("Impressão digital").accessibilityValue(key.fingerprint)
                }
            }
            .frame(minHeight: 44, alignment: .topLeading)
        }
        if end.retry {
            Button("Reconectar", action: scene.reconnect)
                .remoteTarget()
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("remote-reconnect")
        }
        if end.changePort {
            Button("Alterar porta") { scene.editingPort = true }.remoteTarget()
        }
        if end.session {
            Button("Abrir sessão") { scene.closeWindow(); scene.actions.openSession() }.remoteTarget()
        }
        if end.identity {
            identityActions
        }
        if end.tailscale { Button("Abrir Tailscale", action: scene.actions.openTailscale).remoteTarget() }
        if !end.closeOnly { Button("Voltar", action: scene.leave).remoteTarget() }
    }

    @ViewBuilder private var identityActions: some View {
        if let result = scene.identityResult {
            switch result {
            case .confirmed:
                Text("Identidade de \(scene.name) confirmada").font(.headline)
                Text("Agora você pode abrir a Tela remota.")
            case .changed:
                Text("A informação mudou enquanto você conferia").font(.headline)
                Text("Nada foi confirmado.")
                Button("Conferir de novo", action: scene.configureIdentity).remoteTarget()
            case .failed:
                Text("Não foi possível confirmar a identidade").font(.headline)
                Text("A Tela remota continua indisponível.")
                Button("Tentar de novo", action: scene.configureIdentity).remoteTarget()
            }
            Button("Fechar", action: scene.leave).remoteTarget()
        } else {
            Button("Conferir identidade…", action: scene.configureIdentity)
                .remoteTarget().disabled(scene.waitingForIdentity)
        }
    }

    private func live(_ frame: ScreenFrame, _ input: ControlAttempt) -> some View {
        VStack(spacing: 0) {
            RemoteScreenCanvas(frame: frame, viewport: input.viewport, input: input, keyboard: scene.keyboard,
                               compositionRevision: input.compositionRevision, keyboardHidden: { scene.keyboard = false })
                .id(scene.presentation)
                .frame(minHeight: 44, maxHeight: .infinity)
                .accessibilityValue("Conectada, zoom \(zoomPercent(input.viewport)) por cento")
                .overlay(alignment: .bottom) {
                    RemoteTypingNotice(input: input)
                }
            Divider()
            HStack(spacing: 0) {
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        icon(scene.keyboard ? "keyboard.chevron.compact.down" : "keyboard",
                             scene.keyboard ? "Ocultar teclado" : "Mostrar teclado") { scene.keyboard.toggle() }
                        icon("plus.magnifyingglass", "Aumentar zoom") { input.handle(.zoom(by: 1.5)) }
                        icon("minus.magnifyingglass", "Diminuir zoom") { input.handle(.zoom(by: 1 / 1.5)) }
                        wheel(input, "arrow.up.to.line", "Rolar para cima", -1)
                        wheel(input, "arrow.down.to.line", "Rolar para baixo", 1)
                        key(input, "escape", "Escape", .escape)
                        key(input, "arrow.right.to.line", "Tab", .tab)
                        key(input, "arrow.left", "Seta para esquerda", .left)
                        key(input, "arrow.right", "Seta para direita", .right)
                        key(input, "arrow.up", "Seta para cima", .up)
                        key(input, "arrow.down", "Seta para baixo", .down)
                        ForEach(Directions.allCases) { direction in
                            icon(direction.symbol, direction.label) { input.handle(.pan(by: direction.delta)) }
                        }
                    }
                }
                Divider().frame(height: 32)
                key(input, "delete.left", "Apagar", .backspace)
                key(input, "return", "Enter", .enter)
            }
            .padding(.horizontal, 4)
        }
    }

    private func zoomPercent(_ viewport: Viewport) -> Int {
        let fit = min(viewport.width / Double(viewport.frameWidth), viewport.height / Double(viewport.frameHeight))
        return Int((100 * viewport.scale / fit).rounded())
    }

    private enum Directions: String, CaseIterable, Identifiable {
        case left, right, up, down
        var id: Self { self }
        var symbol: String { "arrow.\(rawValue).square" }
        var label: String {
            switch self {
            case .left: "Mover imagem para a esquerda"
            case .right: "Mover imagem para a direita"
            case .up: "Mover imagem para cima"
            case .down: "Mover imagem para baixo"
            }
        }
        var delta: Point {
            switch self {
            case .left: Point(-48, 0)
            case .right: Point(48, 0)
            case .up: Point(0, -48)
            case .down: Point(0, 48)
            }
        }
    }

    private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func key(_ input: ControlAttempt, _ symbol: String, _ label: String, _ key: SpecialKey) -> some View {
        icon(symbol, label) { input.handle(.edit(.control(key))) }
    }

    private func wheel(_ input: ControlAttempt, _ symbol: String, _ label: String, _ steps: Int16) -> some View {
        icon(symbol, label) { input.handle(.scroll(steps)) }
    }
}

private struct RemotePortForm: View {
    @State private var value: String
    @State private var invalid = false
    let changed: Bool
    let cancel: () -> Void
    let open: (String) -> Bool

    init(port: Int, changed: Bool, cancel: @escaping () -> Void, open: @escaping (String) -> Bool) {
        _value = State(initialValue: String(port))
        self.changed = changed
        self.cancel = cancel
        self.open = open
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(changed ? "Alterar porta" : "Tela remota").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Porta VNC na máquina")
            TextField("Porta VNC", text: $value)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.numberPad)
                .frame(minHeight: 44)
                .accessibilityIdentifier("remote-port")
                .onChange(of: value) { invalid = false }
            if invalid { Text("Digite um número de 1 a 65535.").foregroundStyle(.red) }
            Button(changed ? "Aplicar" : "Conectar") { invalid = !open(value) }
                .remoteTarget()
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("remote-open")
            Button("Cancelar", action: cancel).remoteTarget()
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    func remoteTarget() -> some View { frame(minHeight: 44, alignment: .leading).contentShape(Rectangle()) }
}

@MainActor func remoteCopy(_ text: String) {
    UIPasteboard.general.setItems([[UTType.plainText.identifier: text]], options: [.localOnly: true])
}
