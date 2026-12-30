import Drafts
import Editor
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct EditorScreen: View {
    let session: EditorSession
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State var document: Document?
    @State var reservationHelp = false
    @State var verificationDetails = false
    @AccessibilityFocusState var noticeFocused: Bool

    struct Document: Identifiable {
        let id = UUID()
        let title: String
        let text: String
    }

    var body: some View {
        GeometryReader { area in
            VStack(spacing: 0) {
                header
                Divider()
                if session.finished {
                    Color.clear
                } else if let state = session.state {
                    if state.text != nil {
                        controls(state)
                            .frame(maxHeight: area.size.height * (typeSize.isAccessibilitySize ? 0.55 : 0.40))
                        if let input = session.input {
                            EditorInputHost(input: input)
                                .opacity(state.previewing ? 0 : 1)
                                .accessibilityHidden(state.previewing)
                                .overlay {
                                    if state.previewing, let text = state.text {
                                        ScrollView {
                                            Text((try? AttributedString(markdown: text)) ?? AttributedString(text))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding()
                                        }
                                        .background(.background)
                                    }
                                }
                        }
                    } else {
                        ScrollView { opening(state).padding() }
                    }
                } else if let failure = session.refused {
                    ScrollView { readFailure(failure).padding() }
                } else if let scene = session.otherScene {
                    ScrollView {
                        card("Este salvamento está em outra janela") {
                            if let show = session.actions.showScene { action("Mostrar") { show(scene) } }
                        }
                        .padding()
                    }
                }
            }
        }
        .background(.background)
        .task { await session.observe() }
        .interactiveDismissDisabled()
        .onChange(of: phase) { _, phase in
            if phase != .active { session.flush(background: phase == .background) }
        }
        .overlay {
            if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea().accessibilityHidden(true) }
        }
        .sheet(item: $document) { document in
            sheet(document.title, close: { self.document = nil }) {
                Text(verbatim: document.text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                action("Copiar todo o texto") { copy(document.text) }
            }
        }
        .sheet(isPresented: $reservationHelp) { reservationSheet }
        .sheet(isPresented: $verificationDetails) { detailsSheet }
    }

    private var header: some View {
        let state = session.state
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top) {
                action("Fechar", id: "editor.close") { session.close() }
                    .keyboardShortcut(.escape, modifiers: [])
                Spacer(minLength: 4)
                Button { session.save() } label: {
                    Text("Salvar")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(state?.canSave != true || session.verifying)
                .keyboardShortcut("s", modifiers: .command)
                .accessibilityIdentifier("editor.save")
                .accessibilityHint(saveHint)
                Menu {
                    if let text = state?.memory?.text ?? state?.text {
                        Button("Copiar todo o texto") { copy(text) }
                    }
                    if state?.canPreview == true {
                        Button(state?.previewing == true ? "Editar" : "Visualizar") { session.togglePreview() }
                    }
                    if state?.canDiscardRecovered == true {
                        Button("Descartar rascunho…", role: .destructive) { session.discardRecovered() }
                    }
                    if let settings = session.actions.settings { Button("Ajustes", action: settings) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title2)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Opções do editor")
            }
            Text(verbatim: session.file.name)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let state, state.text != nil {
                Text(status(state))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("editor.status")
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private var saveHint: String {
        if session.pending { return "Indisponível. Verifique o último salvamento antes." }
        if session.state?.identityMismatch == true { return "Indisponível nesta visita." }
        if session.state?.choice != nil { return "Indisponível. Escolha uma cópia antes." }
        if session.state?.unreadable.isEmpty == false { return "Indisponível. Há uma cópia que não pode ser lida." }
        if session.state?.draftError != nil { return "Indisponível. Não foi possível guardar uma cópia do texto." }
        return ""
    }

    private func status(_ state: EditorState) -> String {
        if state.status == .saving, case .waiting = session.reservation { return "Esperando a vez de salvar…" }
        if state.status == .saving { return "Salvando…" }
        if state.status == .reloading { return "Recarregando \(session.file.name)…" }
        if state.choice != nil || session.pending || state.dirty || state.copiesUnchecked || !state.unreadable.isEmpty {
            return "Não salvo"
        }
        return "Salvo"
    }

    @ViewBuilder
    private func controls(_ state: EditorState) -> some View {
        if hasControls(state) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if state.prompt == .leave, let question = state.question {
                        leave(state, question)
                    } else if let confirmation = session.confirmation {
                        confirm(confirmation)
                    } else if state.prompt == .discardRecovered, let question = state.question {
                        card("Descartar o rascunho?", "O texto recuperado será apagado deste aparelho, e o arquivo volta a aparecer como está na máquina.") {
                            action("Cancelar") { session.dismiss() }
                            answer("Descartar", .discardRecovered, question, role: .destructive)
                        }
                    } else if showingConflict(state), let question = state.question {
                        conflict(state, question)
                    } else if let change = session.choiceChanged {
                        changed(change)
                    } else if let outcome = state.choiceOutcome {
                        choiceOutcome(state, outcome)
                    } else if session.choosing, !state.copies.isEmpty {
                        copies(state)
                    } else {
                        banners(state)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.never)
            .accessibilityIdentifier("editor.notices")
            .defaultScrollAnchor(.top)
        }
    }

    private func hasControls(_ state: EditorState) -> Bool {
        state.prompt != nil || session.confirmation != nil || session.choiceChanged != nil ||
        state.choice != nil || state.choiceOutcome != nil || state.recovered || session.pending ||
        session.verifying || session.verification != nil || state.identityMismatch || state.saveError != nil ||
        state.readError != nil || state.reloadError != nil || state.draftError != nil || !state.unreadable.isEmpty || state.copiesUnchecked ||
        state.canCancelReading || session.actionRefused
    }

    func showingConflict(_ state: EditorState) -> Bool {
        guard session.conflictVisible, !session.verifying, let actions = state.conflictActions, !state.refreshing
        else { return false }
        return actions.reload == nil || actions.overwrite == nil
    }

    @ViewBuilder
    private func opening(_ state: EditorState) -> some View {
        if let failure = state.readError {
            readFailure(failure)
            if state.canReadAgain { action("Tentar de novo", id: "editor.retryRead") { session.retryRead() } }
            ForEach(state.copyOnly, id: \.reference) { draft in
                action("Ver texto inteiro") { document = Document(title: session.file.name, text: draft.edit.text) }
                action("Copiar todo o texto") { copy(draft.edit.text) }
            }
        } else {
            ProgressView("Abrindo \(session.file.name)…")
                .accessibilityIdentifier("editor.opening")
        }
    }

    private func readFailure(_ failure: ReadFailure) -> some View {
        card("Não foi possível abrir \(session.file.name)", readReason(failure)) {}
    }

    func readReason(_ failure: ReadFailure) -> String {
        switch failure {
        case .tooLarge(let size):
            "Este arquivo tem \(size.formatted()) bytes, acima do limite de 1 MiB para edição."
        case .invalidUTF8: "Este arquivo não é texto UTF-8 e não pode ser editado aqui."
        case .missing: "\(session.file.name) não foi encontrado em \(session.file.machine)."
        case .permission: "O usuário não tem permissão para ler o arquivo."
        case .dropped: "A conexão com \(session.file.machine) caiu."
        case .identityMismatch: "A identidade de \(session.file.machine) mudou."
        case .failed: "\(session.file.name) não pôde ser lido em \(session.file.machine)."
        }
    }

    private func leave(_ state: EditorState, _ question: Question) -> some View {
        let text = leaveText(state, question)
        return card(text.title, text.body) {
            if question.loss.editorText || state.copiesUnchecked || !state.unreadable.isEmpty {
                copyAction(state)
            }
            action(text.safe) { session.dismiss() }
            if state.canSaveAndClose, !session.verifying {
                answer("Salvar e fechar", .saveAndClose, question)
            }
            answer(text.exit, .leave, question, role: question.loss.editorText ? .destructive : nil)
        }
    }

    private func leaveText(_ state: EditorState, _ question: Question) -> (title: String, body: String, safe: String, exit: String) {
        let name = session.file.name
        let send = state.status == .saving || (!state.pending.isEmpty && !question.keepsCopies)
        if session.saveAndCloseRefused && !state.identityMismatch {
            let cause = if session.pending {
                "O último salvamento deste arquivo não foi confirmado."
            } else if !state.copies.isEmpty {
                "Escolha uma cópia antes de salvar."
            } else if !state.unreadable.isEmpty {
                "Há uma cópia não salva deste arquivo que não pode ser lida agora."
            } else {
                "Não foi possível guardar uma cópia do seu texto antes de salvar."
            }
            if !question.loss.editorText {
                return ("\(name) não foi salvo", cause + " Seu texto fica guardado neste aparelho.", "Continuar editando", "Sair")
            }
            let loss = if question.keepsCopies {
                "O texto em edição se perde. As cópias já guardadas continuam neste aparelho."
            } else if state.copiesUnchecked {
                "Não foi possível conferir as cópias deste aparelho. O texto em edição pode se perder."
            } else {
                "O texto em edição se perde."
            }
            return ("\(name) não foi salvo", cause + " " + loss, "Continuar editando", "Sair sem guardar")
        }
        if !question.loss.editorText {
            if send {
                return ("Ainda salvando \(name)", "Se sair agora, será preciso verificar depois se ele foi salvo. Seu texto fica guardado.", "Continuar aqui", "Sair")
            }
            let stays = question.keepsCopies
                ? "Seu texto fica guardado neste aparelho." + (session.pending ? " O último salvamento continua sem confirmação." : "")
                : "Nada se perde ao sair."
            return ("Sair de \(name)?", stays, "Continuar editando", "Sair")
        }
        if state.identityMismatch && !state.durable {
            return ("Sair sem guardar este texto?", "Não foi possível confirmar uma cópia deste texto. Ele pode se perder. Copie-o antes de sair.", "Continuar editando", "Sair sem guardar")
        }
        let warning: String
        if question.keepsCopies {
            warning = "O texto em edição se perde. As cópias já guardadas continuam neste aparelho."
        } else if state.copiesUnchecked {
            warning = "Não foi possível conferir as cópias deste aparelho. O texto em edição pode se perder."
        } else {
            warning = "O texto em edição se perde."
        }
        let prefix = session.leaveTextChanged ? "O texto mudou depois que a pergunta abriu. " : ""
        let ordinary = state.canSaveAndClose && !session.pending && state.copies.isEmpty && state.unreadable.isEmpty && !state.copiesUnchecked
        if ordinary && !session.leaveTextChanged {
            return ("Salvar as alterações?", "As alterações em \(name) ainda não foram salvas na máquina. \(warning)", "Continuar editando", "Descartar")
        }
        return ("Sair sem guardar este texto?", prefix + warning, "Continuar editando", "Sair sem guardar")
    }

    func conflict(_ state: EditorState, _ question: Question) -> some View {
        let actions = state.conflictActions
        let base = "Este arquivo foi alterado na máquina depois que você o abriu."
        let message = if actions?.overwrite == nil && actions?.reload == nil {
            "\(base) Recarregar descarta suas alterações; sobrescrever substitui o arquivo na máquina pelo seu texto. Cancelar volta ao seu texto sem gravar nada."
        } else {
            base + " " + obstacle(actions?.overwrite ?? actions?.reload)
        }
        return card("O arquivo mudou na máquina", message) {
            action("Cancelar") { session.dismiss() }
            if actions?.reload == nil { answer("Recarregar", .reload, question, role: .destructive) }
            if actions?.overwrite == nil { answer("Sobrescrever", .overwrite, question, role: .destructive) }
            if state.copiesUnchecked || !state.unreadable.isEmpty { copyAction(state) }
        }
    }

    func obstacle(_ obstacle: EditorState.Obstacle?) -> String {
        switch obstacle {
        case .checking: "Verificando…"
        case .unconfirmedSave: "Para sobrescrever, verifique o último salvamento antes."
        case .unconfirmedSaveElsewhere(let path):
            "Há um salvamento não confirmado deste arquivo em \(String(decoding: path, as: UTF8.self))."
        case .copies: "Escolha uma cópia antes de salvar."
        case .unreadableCopies: "Para sobrescrever, o Tailterm precisa ler uma cópia não salva deste arquivo, e não conseguiu."
        case .draft: "Para sobrescrever, o Tailterm precisa guardar uma cópia do seu texto, e não conseguiu."
        case nil: ""
        }
    }

    func card<Content: View>(_ title: String, _ detail: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($noticeFocused)
            if let detail { Text(verbatim: detail).fixedSize(horizontal: false, vertical: true) }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    func action(_ title: String, id: String? = nil, role: ButtonRole? = nil, _ operation: @escaping () -> Void) -> some View {
        Button(role: role, action: operation) {
            Text(verbatim: title)
                .multilineTextAlignment(.leading)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier(id ?? title)
    }

    func answer(_ title: String, _ response: EditorSession.Response, _ question: Question, role: ButtonRole? = nil) -> some View {
        action(title, role: role) { session.answer(response, .init(question: question)) }
    }

    @ViewBuilder
    func copyAction(_ state: EditorState) -> some View {
        if let text = state.memory?.text ?? state.text {
            action("Copiar todo o texto") { copy(text) }
        }
    }

    func copy(_ text: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
        UIAccessibility.post(notification: .announcement, argument: "Texto copiado")
    }

    func sheet<Content: View>(_ title: String, close: @escaping () -> Void, @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: title).font(.title2).accessibilityAddTraits(.isHeader)
                content()
                action("Voltar ao editor", close)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
    }
}
