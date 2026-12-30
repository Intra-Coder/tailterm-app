import Drafts
import Editor
import SwiftUI

extension EditorScreen {
    @ViewBuilder
    func banners(_ state: EditorState) -> some View {
        if state.identityMismatch {
            if session.noticeCollapsed {
                card("Salvar e verificar indisponíveis nesta visita") {
                    if let details = session.actions.identityDetails { action("Ver detalhes", details) }
                }
            } else {
                card("A identidade de \(session.file.machine) mudou", identityMessage(state)) {
                    if let details = session.actions.identityDetails { action("Ver detalhes", details) }
                    if !state.durable { copyAction(state) }
                    keepEditing()
                }
            }
        } else if session.verifying || (session.pending && state.refreshing) {
            card("Verificando o salvamento…") {
                if session.verifying { action("Cancelar") { session.stopVerifying() } }
                else if state.canCancelReading { action("Cancelar") { session.cancelReading() } }
            }
        } else if waitingForReservation(state) {
            card("Esperando a vez de salvar…") {}
        } else if state.status == .reloading, state.canCancelReading {
            card("Recarregando \(session.file.name)…") {
                action("Cancelar") { session.cancelReading() }
            }
        } else if state.choice == .verifyPublication {
            let count = Set(state.copies.compactMap { $0.pending?.id }).count
            card("Verifique um salvamento antes de escolher",
                 count > 2 ? "Mais de uma cópia pode ter sido enviada a \(session.file.machine)." :
                    "As duas cópias podem ter sido enviadas a \(session.file.machine).") {
                ForEach(Array(state.pending.enumerated()), id: \.element.id) { index, reference in
                    if session.actions.verify != nil {
                        action("Verificar salvamento", id: "editor.verify.\(index)") { session.verify(reference) }
                        Text(String(decoding: reference.original, as: UTF8.self))
                    }
                }
                if state.canDefer { action("Decidir depois") { session.deferChoice() } }
            }
        } else if let alternate = session.otherPath {
            let path = "Há um salvamento não confirmado deste arquivo em \(String(decoding: alternate, as: UTF8.self))."
            card(session.noticeCollapsed ? "Último salvamento não confirmado" : "\(session.file.name) mudou em \(session.file.machine)",
                 session.noticeCollapsed ? nil : path) {
                if let open = session.actions.openOther { action("Abrir") { open(alternate) } }
                if !session.noticeCollapsed { keepEditing() }
            }
        } else if state.conflictActions?.reload == .unconfirmedSave && state.conflictActions?.overwrite == .unconfirmedSave && !session.noticeCollapsed {
            card("\(session.file.name) mudou em \(session.file.machine)", "Verifique o último salvamento antes de escolher a versão.") {
                verifyButton(state)
                keepEditing()
            }
        } else if session.pending {
            unconfirmed(state)
        } else if state.choice == .deferred {
            card("Cópias não salvas de \(session.file.name)", "Escolha uma cópia antes de salvar.") {
                action("Escolher…") { session.showChoices() }
            }
        } else if !state.copies.isEmpty {
            if state.memory != nil && state.leavingLosesText && !session.noticeCollapsed {
                card("O texto em edição ainda não pode ser guardado",
                     "Copie-o ou continue com uma das cópias guardadas. Se o app fechar, este texto se perde.") {
                    copyAction(state)
                    if state.canChoose { action("Escolher uma cópia") { session.showChoices() } }
                    keepEditing()
                }
            } else if !session.noticeCollapsed {
                card("Outra cópia não salva de \(session.file.name) reapareceu",
                     "Escolha uma antes de salvar. O que você digitar agora ainda não fica guardado neste aparelho.") {
                    if state.canChoose { action("Escolher…") { session.showChoices() } }
                    keepEditing()
                }
            } else if state.canChoose {
                action("Escolher…") { session.showChoices() }
            }
        } else if !session.noticeCollapsed && state.conflictActions?.reload == .unreadableCopies && state.conflictActions?.overwrite == .unreadableCopies {
            card("\(session.file.name) mudou em \(session.file.machine)", state.canDiscardUnreadable
                 ? "Há uma cópia não salva deste arquivo que não pode ser lida. Antes de escolher a versão, tente de novo ou descarte essa cópia em Ajustes."
                 : "Há uma cópia não salva deste arquivo que não pode ser lida agora. Ela continua neste aparelho.") {
                if state.canVerify { action("Tentar de novo") { session.retryDraft() } }
                copyAction(state)
                keepEditing()
            }
        } else if !state.unreadable.isEmpty {
            card("Não foi possível ler um rascunho de \(session.file.name)", state.canDiscardUnreadable
                 ? "Há uma cópia não salva deste arquivo que não pode ser lida. Tente de novo ou descarte essa cópia em Ajustes."
                 : "Ele foi mantido neste aparelho. Você pode ver o arquivo, mas não salvar até recuperar ou descartar o rascunho. Os outros arquivos não são afetados.") {
                if state.canVerify { action("Tentar de novo") { session.retryDraft() } }
                if let text = session.lastReadText() { action("Ver arquivo") { presentedSheet = .document(title: session.file.name, text: text) } }
                if let settings = session.actions.settings, state.canDiscardUnreadable { action("Ajustes", settings) }
                copyAction(state)
            }
        } else if let error = state.readError {
            card("Não foi possível recarregar \(session.file.name)", readReason(error)) {
                if state.canVerify { action("Tentar de novo") { session.retryDraft() } }
                copyAction(state)
            }
        } else if let failure = state.saveError, !session.noticeCollapsed {
            saveFailure(state, failure)
        } else if state.draftError != nil || state.reloadError != nil || state.copiesUnchecked {
            card("Não foi possível conferir as cópias deste aparelho", storageMessage(state)) {
                if state.canVerify { action("Tentar de novo") { session.retryDraft() } }
                copyAction(state)
            }
        } else if let verification = session.verification, !session.noticeCollapsed {
            verified(state, verification)
        } else if state.recovered && !session.noticeCollapsed {
            card("Rascunho recuperado", "Este texto ainda não foi salvo na máquina.") {
                if state.canDiscardRecovered { action("Descartar rascunho…") { session.discardRecovered() } }
                copyAction(state)
                keepEditing()
            }
        }
        if session.actionRefused {
            Text("A ação ficou indisponível. Confira o estado atual do editor.")
        }
    }

    private func storageMessage(_ state: EditorState) -> String {
        state.durable ? "Seu texto está guardado neste aparelho." :
            "Não foi possível guardar uma cópia do seu texto. Copie-o antes de fechar."
    }

    private func identityMessage(_ state: EditorState) -> String {
        let uncertain = session.pending ? " Também não sabemos se \(session.file.name) foi salvo." : ""
        let storage = state.durable ? "Seu texto está guardado neste aparelho." :
            "Não foi possível confirmar que seu texto está guardado. Copie-o antes de fechar."
        return "A conexão foi encerrada por segurança.\(uncertain) \(storage)"
    }

    func keepEditing() -> some View {
        action("Continuar editando") {
            session.noticeCollapsed = true
            if presentedSheet?.isNotice == true { presentedSheet = nil }
        }
    }

    @ViewBuilder
    private func verifyButton(_ state: EditorState, label: String = "Verificar salvamento") -> some View {
        let own = state.pending.first { $0.original == session.file.path }
        if state.canVerify, own == nil || session.actions.verify != nil {
            action(label, id: "editor.verify") { session.verify(own) }
        }
    }

    @ViewBuilder
    private func unconfirmed(_ state: EditorState) -> some View {
        if session.noticeCollapsed {
            card("Último salvamento não confirmado") { verifyButton(state, label: "Verificar") }
        } else if let cause = verificationCause(state) {
            card("Ainda não foi possível confirmar", cause + " " + storageMessage(state)) {
                verifyButton(state, label: "Verificar de novo")
                action("Ver detalhes") { presentedSheet = .verification }
                keepEditing()
                if !state.durable { copyAction(state) }
            }
        } else {
            let cause = session.actions.interrupted() ? "O salvamento foi interrompido." :
                "A conexão terminou antes da resposta de \(session.file.machine)."
            card("Não sabemos se \(session.file.name) foi salvo", cause + " " + storageMessage(state)) {
                verifyButton(state)
                keepEditing()
                if !state.durable { copyAction(state) }
            }
        }
    }

    private func verificationCause(_ state: EditorState) -> String? {
        if case .failed(let reason) = session.verification { return reason }
        if let failure = state.readError { return readReason(failure) }
        return nil
    }

    @ViewBuilder
    private func verified(_ state: EditorState, _ result: EditorSession.Verification) -> some View {
        switch result {
        case .sent:
            if state.dirty {
                card("\(session.file.name) tem a versão que você enviou", "Você fez alterações depois disso.") {
                    if state.canSave { action("Salvar") { session.save() } }
                    keepEditing()
                }
            } else {
                card("\(session.file.name) já tem o seu texto") {}
            }
        case .previous:
            card("\(session.file.name) ainda está como antes", "Seu texto está aqui e pode ser salvo de novo.") {
                if state.canSave { action("Salvar") { session.save() } }
                keepEditing()
            }
        case .different:
            card("\(session.file.name) mudou em \(session.file.machine)", "O conteúdo não é o anterior nem o que você enviou.") {
                if state.prompt == .conflict {
                    action("Escolher versão") { session.conflictVisible = true }
                }
                keepEditing()
            }
        case .failed: EmptyView()
        }
    }

    @ViewBuilder
    private func saveFailure(_ state: EditorState, _ failure: SaveFailure) -> some View {
        switch failure {
        case .lockUnavailable:
            if case .held(let folder, _) = session.reservation {
                card("\(session.file.name) não foi salvo",
                     "Outro salvamento reservou a pasta \(folder) e pode estar em andamento. Seu texto continua aqui.") {
                    if state.canSave { action("Tentar de novo") { session.save() } }
                    action("O que fazer") { presentedSheet = .reservation }
                }
            } else {
                card("\(session.file.name) não foi salvo", "Outro salvamento reservou a pasta. Seu texto continua aqui.") {
                    if state.canSave { action("Tentar de novo") { session.save() } }
                }
            }
        case .dropped:
            card("\(session.file.name) não foi salvo",
                 "A conexão caiu antes de trocar o arquivo. Ele continua como estava, e " +
                    (state.durable ? "seu texto está guardado neste aparelho." : "seu texto continua aqui. Copie-o antes de fechar.")) {
                if state.canSave { action("Salvar") { session.save() } }
                keepEditing()
            }
        case .conflict where !state.dirty:
            card("\(session.file.name) mudou em \(session.file.machine)", "Você não tem alterações a perder.") {
                if state.canVerify { action("Ver versão atual") { session.retryDraft() } }
                keepEditing()
            }
        case .conflict:
            if state.conflictActions?.reload == .checking || state.conflictActions?.overwrite == .checking {
                card("Verificando…") {}
            } else if state.prompt == .conflict {
                card("\(session.file.name) mudou em \(session.file.machine)") {
                    action("Escolher versão") { session.conflictVisible = true }
                    keepEditing()
                }
            } else {
                card("\(session.file.name) mudou em \(session.file.machine)", "Seu texto continua aqui.") {
                    if state.canSave { action("Escolher versão") { session.save() } }
                    keepEditing()
                }
            }
        default:
            let reason: String = switch failure {
            case .permission: "O usuário não tem permissão na pasta. "
            case .tooLarge: "O texto ficaria acima do limite de 1 MiB. "
            case .missing: "\(session.file.name) não foi encontrado em \(session.file.machine). "
            default: ""
            }
            card("Não foi possível salvar \(session.file.name)", reason + storageMessage(state)) {
                if state.canVerify { action("Tentar de novo") { session.save(retry: true) } }
                keepEditing()
            }
        }
    }

    var reservationSheet: some View {
        sheet("A pasta continua reservada?", close: { presentedSheet = nil }) {
            Text("Espere um pouco e tente de novo.")
            Text("Veja se o Tailterm está salvando nessa pasta em outro aparelho.")
            if case .held(_, let lock) = session.reservation {
                Text("Se tiver certeza de que nada está salvando, apague este arquivo em \(session.file.machine):")
                Text(verbatim: lock).textSelection(.enabled)
                action("Copiar") { copy(lock) }
            }
            Text("O Tailterm não apaga essa reserva porque ela pode ser de outro aparelho.")
        }
    }

    var detailsSheet: some View {
        sheet("Ainda não foi possível confirmar", close: { presentedSheet = nil }) {
            if let state = session.state, let cause = verificationCause(state) { Text(verbatim: cause) }
            if let question = session.state?.abandonQuestion {
                action("Abandonar verificação…") {
                    presentedSheet = nil
                    session.confirmation = .init(question: question)
                }
            }
        }
    }
}
