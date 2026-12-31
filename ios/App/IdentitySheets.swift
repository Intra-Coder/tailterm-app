import Machines
import SwiftUI
import UIKit
import WorkspaceLayout
#if DEBUG && TAILTERMTEST && targetEnvironment(simulator)
import os
#endif

/// Temporary probe for Item 398: logs only in the simulator Debug test build.
enum DiagnosticProof {
    static func mark(_ event: String) {
        #if DEBUG && TAILTERMTEST && targetEnvironment(simulator)
        Logger(subsystem: "tech.intrador.tailterm.diag398", category: "mismatch")
            .notice("DIAG398 \(event, privacy: .public)")
        #endif
    }
}

/// The first contact with a Machine. Only a tap on "Confiar e conectar" trusts, and not before the
/// sheet has been still for half a second.
struct IdentityQuestionSheet: View {
    let question: ConnectionWindow.Question
    var names: MachineNames?
    let trust: () -> Void
    let refuse: () -> Void
    @State private var ready = false

    private var readyToTrust: Bool {
        #if DEBUG && TAILTERMTEST && targetEnvironment(simulator)
        if TestEvents.holdsIdentity { return TestEvents.shared.identityIsStill }
        #endif
        return ready
    }

    private var machine: MachineText? { MachineID(question.machine).map { MachineText($0, among: names) } }

    var body: some View {
        DecisionSheet(title: "Confirmar a identidade de \(machine?.name ?? question.machine)",
                      machine: machine?.identity, escape: refuse, appeared: {
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                ready = true
            }
        }) {
            if let machine { Text(machine.unknownIdentity).accessibilityIdentifier("identity-unknown") }
            Fingerprint(label: "Impressão digital", key: question.key)
            Text("Depois disso, o Tailterm não pergunta de novo e recusa outra identidade.")
        } safe: {
            // It answers Esc and ⌘ with a period. No button answers Enter.
            WideButton(title: "Recusar", perform: refuse)
                .keyboardShortcut(.cancelAction).accessibilityIdentifier("identity-refuse")
        } action: {
            trustButton
        }
    }

    @ViewBuilder private var trustButton: some View {
        let button = WideButton(title: "Confiar e conectar") { if readyToTrust { trust() } }
            .accessibilityIdentifier("identity-trust")
        #if DEBUG && TAILTERMTEST && targetEnvironment(simulator)
        if TestEvents.holdsIdentity { button.accessibilityValue(readyToTrust ? "sample-ready" : "sample-held") }
        else { button }
        #else
        button
        #endif
    }
}

/// Another key than the trusted one. There is no way past it here.
struct IdentityMismatchSheet: View {
    let mismatch: ConnectionWindow.Mismatch
    var names: MachineNames?
    /// What the list says now. It may take Remover away with the sheet open.
    var list: MachineListState?
    /// Whether Options offers Remover for it.
    var removable: () async -> Bool = { false }
    let close: () -> Void
    @State private var canRemove = false

    var body: some View {
        DecisionSheet(title: "A identidade de \(mismatch.machine.name) mudou",
                      machine: MachineText(mismatch.machine, among: names).identity, warning: true, escape: close) {
            Text((mismatch.wasOpen ? "A conexão foi encerrada." : "A conexão foi recusada antes de entrar.")
                + " Pode ser outra máquina no lugar dela.")
            if let text = RemovalText.reinstalled(reported: mismatch.machine.status != .unknown, canRemove: canRemove) {
                Text(text).accessibilityIdentifier("mismatch-reinstalled")
            }
            if let key = mismatch.key { Fingerprint(label: "Impressão digital recebida", key: key) }
        } safe: {
            WideButton(title: "Fechar", perform: close)
                .keyboardShortcut(.cancelAction).accessibilityIdentifier("mismatch-close")
        } action: {}
        .task(id: list) {
            let now = await removable()
            if !Task.isCancelled { canRemove = now }
        }
        .onAppear { DiagnosticProof.mark("sheet-appear id=\(mismatch.id.uuidString)") }
        .onDisappear { DiagnosticProof.mark("sheet-disappear id=\(mismatch.id.uuidString)") }
    }
}

/// At the accessibility sizes just the safe button stays in sight. The other one comes after all that
/// the person has to read, because the text and both buttons do not fit together.
struct DecisionSheet<Content: View, Safe: View, Action: View>: View {
    let title: String
    /// The full name, always in sight before what the person decides.
    var machine: String?
    var warning = false
    /// Above the title. While it is there, the focus goes to it.
    var notice: String?
    /// The same sheet with something else to say takes the focus again.
    var revision = 0
    let escape: () -> Void
    var appeared: () -> Void = {}
    /// Take the decision keys before the system can activate a focused control.
    var explicitDecisionKeys = false
    var safeActionFirst = false
    @ViewBuilder let content: Content
    @ViewBuilder let safe: Safe
    @ViewBuilder let action: Action
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @AccessibilityFocusState private var titleFocused: Bool
    @AccessibilityFocusState private var noticeFocused: Bool
    private var palette: WorkspacePalette { scheme == .dark ? .dark : .light }

    var body: some View {
        ScrollViewReader { reader in
            sheet.onChange(of: revision) {
                // What it says now starts at the top, and the button just touched may be at the end.
                reader.scrollTo("top", anchor: .top)
                if notice == nil { titleFocused = true } else { noticeFocused = true }
            }
        }
    }

    private var sheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if warning {
                    Image(systemName: "exclamationmark.shield").font(.largeTitle)
                        .foregroundStyle(palette.color(.error)).accessibilityHidden(true)
                }
                if let notice {
                    Text(verbatim: notice).font(.headline)
                        .accessibilityFocused($noticeFocused).accessibilityIdentifier("sheet-notice")
                }
                Text(verbatim: MachineText.breaking(title)).font(.title2.bold())
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(.isHeader).accessibilityFocused($titleFocused)
                    .accessibilityIdentifier("sheet-title")
                if let machine { MachineIdentity(text: machine) }
                content
                if type.isAccessibilitySize { VStack(spacing: 8) { action }.buttonStyle(.bordered) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            .id("top")
        }
        #if TAILTERMTEST && targetEnvironment(simulator)
        .accessibilityIdentifier("sample-decision-scroll")
        #endif
        .foregroundStyle(palette.color(.onSurface))
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                safe
                if !type.isAccessibilitySize { action }
            }.buttonStyle(.bordered)
                .padding(.horizontal, 24).padding(.vertical, 12)
                .background(Color("Surface"))
                .accessibilitySortPriority(safeActionFirst && type.isAccessibilitySize ? 1 : 0)
        }
        .background(Color("Surface"))
        .background {
            Appeared(escape: escape, explicitDecisionKeys: explicitDecisionKeys) {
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
    let explicitDecisionKeys: Bool
    let action: () -> Void
    func makeUIViewController(context: Context) -> Controller { Controller(escape, explicitDecisionKeys, action) }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        private let escape: () -> Void
        private let explicitDecisionKeys: Bool
        private var action: (() -> Void)?
        init(_ escape: @escaping () -> Void, _ explicitDecisionKeys: Bool, _ action: @escaping () -> Void) {
            self.escape = escape
            self.explicitDecisionKeys = explicitDecisionKeys
            self.action = action
            super.init(nibName: nil, bundle: nil)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }
        override var canBecomeFirstResponder: Bool { true }
        override var keyCommands: [UIKeyCommand]? {
            let escape = command(UIKeyCommand.inputEscape, action: #selector(pressedEscape))
            guard explicitDecisionKeys else { return [escape] }
            return [
                escape,
                command(".", modifiers: .command, action: #selector(pressedEscape)),
                command("\r", action: #selector(pressedReturn)),
                command("\u{3}", action: #selector(pressedReturn)),
            ]
        }

        private func command(_ input: String, modifiers: UIKeyModifierFlags = [], action: Selector) -> UIKeyCommand {
            let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }

        @objc private func pressedEscape() { escape() }
        @objc private func pressedReturn() {}
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            becomeFirstResponder()
            action?()
            action = nil
        }
    }
}

/// Which Machine a sheet is about. It breaks into lines and never loses a letter.
struct MachineIdentity: View {
    let text: String

    var body: some View {
        Text(verbatim: MachineText.breaking(text)).font(.body)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text)
            .accessibilityIdentifier("machine-identity")
    }
}

struct Fingerprint: View {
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
