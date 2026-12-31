import FileBrowser
import FileListing
import SwiftUI
import Transfers

/// Mount at the window root on iPhone, or in the Files pane on iPad.
struct TransferPanel<Folder: View>: View {
    let model: TransferPresentation
    let machine: String
    let actions: TransferActions
    var returnedToFolder: () -> Void = {}
    @ViewBuilder let folder: Folder

    var body: some View {
        ZStack {
            folder
                .opacity(model.presented ? 0 : 1)
                .allowsHitTesting(!model.presented)
                .accessibilityHidden(model.presented)
            if model.presented {
                TransferPage(model: model, machine: machine, actions: actions)
                    .background(Color("Surface"))
                    .accessibilityAction(.escape) { _ = model.back() }
            }
        }
        .task { await model.observe() }
        .onChange(of: model.presented) { wasPresented, presented in
            if wasPresented && !presented { returnedToFolder() }
        }
    }
}

private struct TransferPage: View {
    let model: TransferPresentation
    let machine: String
    let actions: TransferActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var delayed = false
    @State private var announced: [TransferState.Phase] = []
    @State private var announcedAttempt: Int?
    private var state: TransferState { model.state }

    var body: some View {
        page
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
                guard drag.startLocation.x < 22,
                      drag.translation.width >= 72, drag.translation.width > abs(drag.translation.height) * 2 else { return }
                _ = model.back()
            }, including: UIDevice.current.userInterfaceIdiom == .phone ? .all : .subviews)
            .task(id: PhaseKey(attempt: state.attempt, phase: state.phase)) {
                delayed = false
                announce()
                if state.phase == .cancelling || state.phase == .waitingForPrevious {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    delayed = true
                    if state.phase == .waitingForPrevious {
                        AccessibilityNotification.Announcement(waitingForPrevious).post()
                    }
                }
            }
    }

    @ViewBuilder private var page: some View {
        if let file = model.unsupported {
            details {
                heading("Tipo não suportado")
                transferFileName(String(decoding: file.entry.bytes.split(separator: 47).last ?? [], as: UTF8.self))
                if let size = file.size { Text("Tamanho: \(transferSize(size))") }
                Text("O Tailterm abre textos (.md, .txt), imagens (.png, .jpg, .jpeg, .gif, .webp) e PDF.")
            } controls: {
                transferButton("OK", id: "transfer-unsupported-close", prominent: true) { _ = model.back() }
            }
        } else if let opened = state.opened {
            TransferViewer(model: model, opening: opened)
                .id(opened.url)
        } else if state.phase == .identityMismatch {
            if let mismatch = actions.identity {
                IdentityMismatchSheet(mismatch: mismatch, close: { _ = model.back() })
            } else {
                details {
                    heading("A identidade de \(machine) mudou")
                    Text("A chave da máquina não confere com a esperada e a conexão foi recusada. Pode ser outra máquina no lugar dela.")
                } controls: { closeButton }
            }
        } else if case .failed(let failure) = state.phase {
            let notice = failureNotice(failure)
            details {
                VStack(alignment: .leading, spacing: 4) {
                    if notice.prefixName { transferFileName(state.name, suffix: ":") }
                    heading(notice.text)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(notice.prefixName ? "\(state.name): \(notice.text)" : notice.text)
                .accessibilityAddTraits([.isStaticText, .isHeader])
                .accessibilityIdentifier("transfer-error")
            } controls: {
                if state.canRetry && notice.retry {
                    transferButton("Tentar de novo", id: "transfer-retry", prominent: true) { model.send(.retry) }
                }
                closeButton
            }
        } else {
            inProgress
        }
    }

    private var inProgress: some View {
        let cancelling = state.phase == .cancelling
        let shown = cancelling ? model.previous : state
        return details {
            heading(cancelling && delayed ? "Cancelando…" : title(shown.phase))
                .accessibilityIdentifier("transfer-progress-title")
            if !shown.name.isEmpty { transferFileName(shown.name) }
            switch shown.phase {
            case .downloading: progress(shown)
            case .waiting(.approval):
                Text("Entre no Tailscale e aprove o acesso. A pasta abre sozinha. Pode levar até 30 minutos.")
            case .waiting(.vpn): Text("Aguardando a conexão do Tailscale…")
            default: EmptyView()
            }
        } controls: {
            if case .waiting(.approval) = shown.phase, !cancelling {
                transferButton("Abrir", id: "transfer-approval", prominent: true, perform: actions.openApproval)
            }
            if case .waiting(.vpn) = shown.phase, !cancelling {
                transferButton("Ligar", id: "transfer-vpn", prominent: true, perform: actions.openVPN)
            }
            transferButton("Cancelar", id: "transfer-cancel") { _ = model.back() }
                .disabled(cancelling)
                .keyboardShortcut(.cancelAction)
        }
    }

    private func progress(_ state: TransferState) -> some View {
        let received = transferSize(state.received)
        let value = state.total.map { "\(received) de \(transferSize($0))" } ?? received
        return VStack(alignment: .leading, spacing: 8) {
            Group {
                if let fraction = state.fraction {
                    ProgressView(value: fraction)
                } else {
                    TransferIndeterminateBar(animated: !reduceMotion)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Progresso do download")
            .accessibilityValue(value)
            .accessibilityIdentifier("transfer-progress")
            Text(verbatim: value).accessibilityHidden(true)
        }
    }

    private var waitingForPrevious: String { "Aguardando \(machine) encerrar o download anterior…" }

    private func title(_ phase: TransferState.Phase) -> String {
        switch phase {
        case .reconnecting: "Conectando a \(machine)…"
        case .waiting(.approval): "\(machine) pede sua aprovação"
        case .waiting(.vpn): "A VPN do Tailscale está desligada."
        case .waitingForPrevious where delayed: waitingForPrevious
        default: "Baixando…"
        }
    }

    private func failureNotice(_ failure: TransferFailure) -> TransferVisitNotice {
        if case .visit(let reason) = failure {
            return actions.visitNotice?(reason) ?? transferVisitNotice(reason, machine: machine)
        }
        return TransferVisitNotice(text: failure.message(for: state.viewer ?? .image) ?? "Não foi possível concluir o download.")
    }

    private func announce() {
        if announcedAttempt != state.attempt {
            announcedAttempt = state.attempt
            announced = []
        }
        guard !announced.contains(state.phase) else { return }
        let name = state.name
        let text: String
        switch state.phase {
        case .failed(let failure):
            let notice = failureNotice(failure)
            text = notice.prefixName ? "\(name): \(notice.text)" : notice.text
        case .downloading, .waiting, .reconnecting: text = "\(title(state.phase)) \(name)"
        default: return
        }
        announced.append(state.phase)
        AccessibilityNotification.Announcement(text).post()
    }

    private var closeButton: some View {
        transferButton("Fechar", id: "transfer-close") { _ = model.back() }.keyboardShortcut(.cancelAction)
    }

    private func details<Content: View, Controls: View>(@ViewBuilder _ content: () -> Content,
                                                        @ViewBuilder controls: () -> Controls) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12, content: content)
                    .frame(maxWidth: 520, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(16)
            }
            VStack(spacing: 4, content: controls)
                .frame(maxWidth: 520)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
        }
    }

    private func heading(_ title: String) -> some View {
        Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private struct PhaseKey: Equatable {
        let attempt: Int
        let phase: TransferState.Phase
    }
}

func visibleTransferName(_ name: String) -> String { FileLabel(Array(name.utf8)).oneLine }

@MainActor
func transferFileName(_ name: String, heading: Bool = false, color: Color = .primary, suffix: String = "") -> some View {
    NameLabel(visibleTransferName(name) + suffix, style: heading ? .headline : .body, lines: 1, color: color)
        .accessibilityLabel(name)
        .accessibilityIdentifier("transfer-name")
}

@MainActor
func transferButton(_ title: String, id: String, prominent: Bool = false, perform: @escaping () -> Void) -> some View {
    Button(action: perform) {
        Text(verbatim: title)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .font(.body.weight(prominent ? .semibold : .regular))
    .accessibilityIdentifier(id)
}

private struct TransferIndeterminateBar: View {
    let animated: Bool
    @State private var advanced = false

    var body: some View {
        GeometryReader { track in
            let width = track.size.width
            let marker = width * 0.32
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.18))
                Capsule().fill(.primary)
                    .frame(width: marker)
                    .offset(x: animated && advanced ? width - marker : 0)
                    .animation(animated ? .easeInOut(duration: 1.15).repeatForever(autoreverses: true) : nil,
                               value: advanced)
            }
        }
        .frame(height: 4)
        .onChange(of: animated, initial: true) { _, animated in advanced = animated }
    }
}

struct TransferCleanupBanner: View {
    let storage: TransferStorage
    @State private var dismissed = false

    var body: some View {
        if storage.warning && !dismissed {
            ViewThatFits(in: .vertical) {
                notice.fixedSize(horizontal: false, vertical: true)
                ScrollView { notice }
            }
            .frame(maxHeight: 176)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial)
        }
        Color.clear.frame(height: 0)
            .onChange(of: storage.warning) { _, visible in if !visible { dismissed = false } }
    }

    private var notice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Uma cópia temporária ficou neste aparelho").font(.headline)
            Text("O Tailterm vai tentar apagá-la de novo.")
            HStack(spacing: 8) {
                transferButton("Apagar agora", id: "transfer-cleanup", prominent: true) { Task { await storage.retry() } }
                    .disabled(storage.cleaning)
                transferButton("Fechar", id: "transfer-cleanup-close") { dismissed = true }
            }
        }
        .padding(12)
    }
}
