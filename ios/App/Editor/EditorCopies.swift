import Drafts
import Editor
import SwiftUI

extension EditorScreen {
    func copies(_ state: EditorState) -> some View {
        let count = state.copies.count
        let title = count == 2 ? "Há duas cópias não salvas de \(session.file.name)" :
            "Há \(count) cópias não salvas de \(session.file.name)"
        let detail = count == 2 ? "Escolha com qual continuar. As duas ficam neste aparelho até você confirmar." :
            "Escolha com qual continuar. Todas ficam neste aparelho até você confirmar."
        let comparison = state.memory?.text ?? state.copies.first?.edit.text
        return card(count == 1 ? "Escolha uma cópia" : title, detail) {
            if let memory = state.memory, session.typed {
                copyRow("Em edição agora", memory, against: state.copies.first?.edit.text) {
                    if state.canChoose { action("Usar este texto") { session.ask(.memory, from: state) } }
                }
            }
            let numbered = state.copies.filter { $0.reference != state.continued && $0.reference != state.chosen }
            ForEach(Array(state.copies.enumerated()), id: \.element.reference) { position, draft in
                let index = (numbered.firstIndex { $0.reference == draft.reference } ?? 0) + 1
                let label = if draft.reference == state.chosen {
                    "Escolhida"
                } else if draft.reference == state.continued {
                    "Versão guardada do texto em edição"
                } else if session.typed && numbered.count == 1 {
                    "Outra cópia"
                } else {
                    "Cópia \(index)"
                }
                let other = comparison?.utf8.elementsEqual(draft.edit.text.utf8) == true
                    ? state.copies.first(where: { $0.reference != draft.reference })?.edit.text : comparison
                copyRow(label, draft.edit, against: other, pending: draft.pending != nil) {
                    if state.canChoose {
                        action("Usar esta", id: "editor.use.\(position + 1)") {
                            session.ask(.stored(draft.reference), from: state)
                        }
                        .accessibilityHint(label)
                    }
                }
            }
            if state.canDefer { action("Decidir depois") { session.deferChoice() } }
        }
        .onAppear { noticeFocused = true }
    }

    private func copyRow<Actions: View>(_ label: String, _ edit: Edit, against other: String?, pending: Bool = false,
                                       @ViewBuilder actions: () -> Actions) -> some View {
        let lines = edit.text.split(separator: "\n", omittingEmptySubsequences: false)
        let comparison = other?.split(separator: "\n", omittingEmptySubsequences: false) ?? []
        let first = lines.indices.first { $0 >= comparison.count || !lines[$0].utf8.elementsEqual(comparison[$0].utf8) }
        let excerpt = first.map { String(lines[$0].prefix(96)) }
        return VStack(alignment: .leading, spacing: 4) {
            Divider()
            Text(verbatim: label).font(.headline)
            Text(lines.count == 1 ? "1 linha" : "\(lines.count) linhas")
            if let seconds = edit.base.seconds {
                Text(Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .shortened))
            }
            if pending { Text("Enviada a \(session.file.machine), sem confirmação") }
            if let excerpt { Text(verbatim: excerpt).font(.system(.body, design: .monospaced)) }
            action("Ver texto inteiro") { presentedSheet = .document(title: label, text: edit.text) }
                .accessibilityHint(label)
            actions()
        }
    }

    @ViewBuilder
    func confirm(_ shown: EditorSession.Confirmation) -> some View {
        let question = shown.question
        if question.kind == .abandonVerification {
            card("Abandonar a verificação de \(session.file.name)?",
                                "O Tailterm vai ler o arquivo de novo para você escolher a versão. Um envio atrasado ainda pode trocar o arquivo, e uma cópia temporária do seu texto pode ficar em \(session.file.machine). Seu texto continua no editor.") {
                action("Cancelar") { session.confirmation = nil }
                action("Abandonar verificação", role: .destructive) { session.answer(.abandon, shown) }
            }
        } else {
            confirmChoice(shown)
        }
    }

    private func confirmChoice(_ shown: EditorSession.Confirmation) -> some View {
        let question = shown.question
        let count = question.loss.copies
        let memory = question.kind == .choice(.memory)
        let title = if shown.leftovers {
            count == 1 ? "Apagar a outra cópia?" : "Apagar as outras \(count) cópias?"
        } else {
            memory ? "Continuar com o texto em edição?" : "Continuar com esta cópia?"
        }
        let erase = if count == 0 {
            ""
        } else if memory && !shown.leftovers {
            count == 1 ? "A cópia guardada será apagada deste aparelho. " : "As \(count) cópias guardadas serão apagadas deste aparelho. "
        } else {
            count == 1 ? "A outra cópia será apagada deste aparelho. " : "As outras \(count) cópias serão apagadas deste aparelho. "
        }
        let loseText = if question.loss.editorText {
            count == 0 ? "O texto em edição será descartado. " : "O texto em edição também será descartado. "
        } else { "" }
        let button = if shown.leftovers {
            "Apagar"
        } else if memory {
            count == 1 ? "Usar este texto e apagar a cópia" : "Usar este texto e apagar as \(count)"
        } else {
            switch count {
            case 0: "Usar esta e descartar o texto"
            case 1: "Usar esta e apagar a outra"
            default: "Usar esta e apagar as outras \(count)"
            }
        }
        return card(title, erase + loseText + "Isso não pode ser desfeito.") {
            action("Cancelar") { session.confirmation = nil }
            action(button, role: .destructive) { session.answer(.choose, shown) }
        }
        .onAppear { noticeFocused = true }
    }

    func changed(_ change: (Question.Change, Bool)) -> some View {
        let title: String
        let more: String
        switch change.0 {
        case .text:
            title = "O texto mudou enquanto você escolhia"
            more = " Confira a escolha com o texto atual."
        case .copies:
            title = "As cópias mudaram enquanto você escolhia"
            more = ""
        case .other:
            title = "Algo mudou enquanto você escolhia"
            more = " Confira de novo."
        }
        return card(title, (change.1 ? "Nenhuma cópia foi apagada desta vez." : "Nada foi apagado.") + more) {
            action("Ver de novo") { session.showChoices() }
        }
        .onAppear { noticeFocused = true }
    }

    @ViewBuilder
    func choiceOutcome(_ state: EditorState, _ outcome: EditorState.ChoiceOutcome) -> some View {
        switch outcome {
        case .nothingStored:
            if session.choosing {
                copies(state)
            } else {
                card("Não foi possível concluir a escolha", state.erasedEarlier ? "Nenhuma cópia foi apagada desta vez." :
                        "Nada foi apagado. As cópias guardadas continuam neste aparelho.") {
                    action("Tentar de novo") { session.showChoices() }
                    if state.canDefer { action("Decidir depois") { session.deferChoice() } }
                    unconfirmedMemory(state)
                }
            }
        case .stored(let remaining):
            let visible = state.loss(choosing: .memory).copies
            let hidden = remaining > visible
            let hiddenText = "Outra cópia não pode ser lida agora. Ela continua neste aparelho."
            let erase = remaining == 1 ? "Ainda falta apagar 1 cópia deste aparelho." :
                "Ainda falta apagar \(remaining) cópias deste aparelho."
            let detail = visible == 0 ? hiddenText : erase + " Salvar fica indisponível até lá." + (hidden ? " " + hiddenText : "")
            card("Sua escolha foi guardada", detail) {
                if let chosen = state.copies.first(where: { $0.reference == state.chosen }) {
                    copyRow("Escolhida", chosen.edit, against: nil, pending: chosen.pending != nil) {}
                }
                if visible > 0, state.canChoose {
                    action("Apagar…") { session.ask(.memory, from: state, leftovers: true) }
                } else if state.canVerify {
                    action("Conferir de novo") { session.retryDraft() }
                }
                if visible > 0, state.canDefer { action("Decidir depois") { session.deferChoice() } }
                else { keepEditing() }
                unconfirmedMemory(state)
            }
        case .storedUnchecked:
            card("Sua escolha foi guardada", session.noticeCollapsed ? nil :
                 "Não foi possível conferir as cópias deste aparelho. Salvar fica indisponível até lá.") {
                if state.canVerify { action("Conferir de novo") { session.retryDraft() } }
                if !session.noticeCollapsed {
                    keepEditing()
                    unconfirmedMemory(state)
                }
            }
        case .unknown:
            card("Não foi possível concluir a escolha", session.noticeCollapsed ? nil : "Não sabemos se alguma cópia foi apagada.") {
                if state.canVerify { action("Conferir de novo") { session.retryDraft() } }
                if !session.noticeCollapsed {
                    keepEditing()
                    if state.durable { copyAction(state) }
                    unconfirmedMemory(state)
                }
            }
        }
    }

    @ViewBuilder
    private func unconfirmedMemory(_ state: EditorState) -> some View {
        if !state.durable {
            Text("O texto em edição ainda não está guardado neste aparelho.")
            copyAction(state)
        }
    }
}
