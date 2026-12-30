import Machines
import SwiftUI
import UIKit
import WorkspaceLayout

/// The first contact with a Machine. Only a tap on "Confiar e conectar" trusts, and not before the
/// sheet has been still for half a second.
struct IdentityQuestionSheet: View {
    let question: ConnectionWindow.Question
    let trust: () -> Void
    let refuse: () -> Void
    @State private var ready = false

    /// A tap meant for the list may land here.
    private static let stillness: Duration = {
        #if TAILTERMTEST && targetEnvironment(simulator)
        // Longer than a test needs to tap too early.
        if let text = ProcessInfo.processInfo.environment["TAILTERM_STILLNESS"], let seconds = Int(text) {
            return .seconds(seconds)
        }
        #endif
        return .milliseconds(500)
    }()

    var body: some View {
        DecisionSheet(title: "Confirmar a identidade de \(question.machine)", escape: refuse, appeared: {
            #if TAILTERMTEST && targetEnvironment(simulator)
            TestWindows.asked()
            #endif
            Task {
                try? await Task.sleep(for: Self.stillness)
                ready = true
            }
        }) {
            Text("É a primeira conexão com \(question.machine). A impressão digital deve ser igual à que a própria máquina mostra.")
            Fingerprint(label: "Impressão digital", key: question.key)
            Text("Depois disso, o Tailterm não pergunta de novo e recusa outra identidade.")
        } buttons: {
            // The safe action answers Esc and ⌘ with a period. No button answers Enter.
            WideButton(title: "Recusar", perform: refuse)
                .keyboardShortcut(.cancelAction).accessibilityIdentifier("identity-refuse")
            WideButton(title: "Confiar e conectar") { if ready { trust() } }
                .accessibilityIdentifier("identity-trust")
        }
    }
}

/// Another key than the trusted one. There is no way past it here.
struct IdentityMismatchSheet: View {
    let mismatch: ConnectionWindow.Mismatch
    let close: () -> Void

    var body: some View {
        DecisionSheet(title: "A identidade de \(mismatch.machine.name) mudou", warning: true, escape: close) {
            Text((mismatch.wasOpen ? "A conexão foi encerrada." : "A conexão foi recusada antes de entrar.")
                + " Pode ser outra máquina no lugar dela.")
            // A Machine added by hand needs Remover, which the app does not have yet.
            if mismatch.machine.status != .unknown {
                Text("Se você a reinstalou, atualize a lista. O Tailterm vai mostrar a nova identidade para você conferir.")
            }
            if let key = mismatch.key { Fingerprint(label: "Impressão digital recebida", key: key) }
        } buttons: {
            WideButton(title: "Fechar", perform: close)
                .keyboardShortcut(.cancelAction).accessibilityIdentifier("mismatch-close")
        }
    }
}

private struct DecisionSheet<Content: View, Buttons: View>: View {
    let title: String
    var warning = false
    let escape: () -> Void
    var appeared: () -> Void = {}
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons
    @Environment(\.colorScheme) private var scheme
    @AccessibilityFocusState private var titleFocused: Bool
    private var palette: WorkspacePalette { scheme == .dark ? .dark : .light }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if warning {
                    Image(systemName: "exclamationmark.shield").font(.largeTitle)
                        .foregroundStyle(palette.color(.error)).accessibilityHidden(true)
                }
                Text(verbatim: title).font(.title2.bold())
                    .accessibilityAddTraits(.isHeader).accessibilityFocused($titleFocused)
                    .accessibilityIdentifier("sheet-title")
                content
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .foregroundStyle(palette.color(.onSurface))
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) { buttons }.buttonStyle(.bordered)
                .padding(.horizontal, 24).padding(.vertical, 12)
                .background(Color("Surface"))
        }
        .background(Color("Surface"))
        .background {
            Appeared(escape: escape) {
                titleFocused = true
                appeared()
            }
        }
        .accessibilityAction(.escape, escape)
        .interactiveDismissDisabled()
        .presentationSizing(.form)
        .presentationDragIndicator(.hidden)
    }
}

/// Tells when the presentation has ended, which onAppear does not. It also takes the keys: the
/// sheet has no field, and without a first responder a key would reach nothing here.
private struct Appeared: UIViewControllerRepresentable {
    let escape: () -> Void
    let action: () -> Void
    func makeUIViewController(context: Context) -> Controller { Controller(escape, action) }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        private let escape: () -> Void
        private var action: (() -> Void)?
        init(_ escape: @escaping () -> Void, _ action: @escaping () -> Void) {
            self.escape = escape
            self.action = action
            super.init(nibName: nil, bundle: nil)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }
        override var canBecomeFirstResponder: Bool { true }
        override var keyCommands: [UIKeyCommand]? {
            let command = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(pressedEscape))
            command.wantsPriorityOverSystemBehavior = true
            return [command]
        }
        @objc private func pressedEscape() { escape() }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            becomeFirstResponder()
            action?()
            action = nil
        }
    }
}

private struct Fingerprint: View {
    let label: String
    let key: HostKey

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.headline)
            Text(verbatim: key.groups).font(.body.monospaced()).textSelection(.enabled)
                .accessibilityLabel(label)
                .accessibilityValue(key.fingerprint)
                .accessibilityAction(named: "Soletrar", spell)
                .accessibilityAction(named: "Copiar", copy)
                .accessibilityIdentifier("fingerprint")
            Button("Copiar", systemImage: "doc.on.doc", action: copy)
                .buttonStyle(.borderless).frame(minHeight: 44)
                .accessibilityIdentifier("copy-fingerprint")
            Text("Chave \(key.kind)").font(.subheadline)
        }
    }

    private func copy() {
        UIPasteboard.general.setItems([["public.utf8-plain-text": key.fingerprint]], options: [.localOnly: true])
        AccessibilityNotification.Announcement("Copiado").post()
    }

    private func spell() {
        var letters = AttributedString(key.groups)
        letters.accessibilitySpeechSpellsOutCharacters = true
        AccessibilityNotification.Announcement(letters).post()
    }
}
