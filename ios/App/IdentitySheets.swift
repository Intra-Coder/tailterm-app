import Machines
import SwiftUI
import UIKit
import WorkspaceLayout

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
    /// What the sheet reads from the device about the Machine.
    struct Facts: Equatable {
        /// The keys of the saved trust of the Machine that was touched. Empty when there is none to read.
        var saved: [HostKey] = []
        var reinstalled: String?
    }

    /// What goes under the warning, one below the other.
    enum Part: Hashable { case reinstalled(String), saved(HostKey), received(HostKey) }

    let mismatch: ConnectionWindow.Mismatch
    var names: MachineNames?
    /// What the list says now. It may take Remover away with the sheet open.
    var list: MachineListState?
    /// Whether Options offers Remover for it.
    var removable: () async -> Bool = { false }
    /// For an example, which reads nothing.
    var example: Facts?
    /// Ends when the sheet stops holding the received key back for what it reads.
    var patience: @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(1)) }
    var trust: @Sendable () async -> TrustStore = { await MachineServices.process.value.trust }
    /// For tests: the parts on screen, from the top.
    var shows: ([Part]) -> Void = { _ in }
    let close: () -> Void
    @State private var placed: [Part] = []

    private var parts: [Part] { example.map { Self.place($0, key: mismatch.key, under: []) } ?? placed }

    var body: some View {
        DecisionSheet(title: "A identidade de \(mismatch.machine.name) mudou",
                      machine: MachineText(mismatch.machine, among: names).identity, warning: true, escape: close) {
            Text((mismatch.wasOpen ? "A conexão foi encerrada." : "A conexão foi recusada antes de entrar.")
                + " Pode ser outra máquina no lugar dela.")
            // Two fingerprints make two buttons "Copiar": then each says which one it copies.
            let two = parts.filter { if case .reinstalled = $0 { false } else { true } }.count > 1
            ForEach(parts, id: \.self) { part in
                switch part {
                case .reinstalled(let text): Text(text).accessibilityIdentifier("mismatch-reinstalled")
                case .saved(let key):
                    Fingerprint(label: "Salva neste aparelho", key: key, id: "saved-fingerprint",
                                copies: two ? "Copiar a impressão salva neste aparelho" : nil)
                case .received(let key):
                    Fingerprint(label: "Recebida agora", key: key,
                                copies: two ? "Copiar a impressão recebida agora" : nil)
                }
            }
        } safe: {
            WideButton(title: "Fechar", perform: close)
                .keyboardShortcut(.cancelAction).accessibilityIdentifier("mismatch-close")
        } action: {}
        .task(id: list) {
            guard example == nil else { return }
            let canRemove = await removable()
            let now = await Self.facts(mismatch, canRemove: canRemove, trust: await trust())
            if !Task.isCancelled { placed = Self.place(now, key: mismatch.key, under: placed) }
        }
        // A read that takes too long does not keep the received key off the screen.
        .task {
            guard example == nil else { return }
            await patience()
            if !Task.isCancelled, placed.isEmpty { placed = Self.place(Facts(), key: mismatch.key, under: []) }
        }
        .onChange(of: parts, initial: true) { _, now in shows(now) }
    }

    /// What is already on screen keeps its order, and what comes later goes under it, so nothing that the
    /// person is reading is pushed down. What no longer holds leaves.
    static func place(_ facts: Facts, key: HostKey?, under shown: [Part]) -> [Part] {
        let all = (facts.reinstalled.map { [Part.reinstalled($0)] } ?? []) + facts.saved.map(Part.saved)
            + (key.map { [Part.received($0)] } ?? [])
        let kept = shown.filter(all.contains)
        return kept + all.filter { !kept.contains($0) }
    }

    /// The saved keys and the orientation are about the registration that the touched row had, never
    /// about a later one of the same name.
    static func facts(_ mismatch: ConnectionWindow.Mismatch, canRemove: Bool, trust: TrustStore) async -> Facts {
        // `canRemove` is about the name, which another window may have removed and added again.
        guard let id = mismatch.machine.id,
              let keys = await trust.savedKeysIfCurrent(of: id, as: mismatch.machine.mark) else { return Facts() }
        // The one of the type received comes first. Each says its type beside it.
        let saved = keys.map(\.display).sorted {
            ($0.algorithm == mismatch.key?.algorithm ? 0 : 1, $0.algorithm, $0.fingerprint)
                < ($1.algorithm == mismatch.key?.algorithm ? 0 : 1, $1.algorithm, $1.fingerprint)
        }
        return Facts(saved: saved, reinstalled: RemovalText.reinstalled(canRemove: canRemove))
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
    /// Two of them in one sheet have to be told apart.
    var id = "fingerprint"
    /// What VoiceOver calls the button when another one in the sheet also says "Copiar".
    var copies: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.headline)
            Text(verbatim: key.groups).font(.body.monospaced()).textSelection(.enabled)
                .accessibilityLabel(label)
                .accessibilityValue(key.fingerprint)
                .accessibilityAction(named: "Soletrar", spell)
                .accessibilityAction(named: "Copiar", copy)
                .accessibilityIdentifier(id)
            Button("Copiar", systemImage: "doc.on.doc", action: copy)
                .buttonStyle(.borderless).frame(minHeight: 44)
                .accessibilityLabel(copies ?? "Copiar")
                // Voice Control still takes the word on screen.
                .accessibilityInputLabels(["Copiar"])
                .accessibilityIdentifier("copy-" + id)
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
