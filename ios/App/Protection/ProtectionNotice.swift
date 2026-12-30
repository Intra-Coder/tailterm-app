import Foundation
import Machines

/// What takes the place of the list. One problem at a time, in a fixed order:
/// the storage, then the trust with the registrations.
struct ProtectionNotice: Equatable {
    let title: String
    let text: String
    /// Only proved damage offers it.
    var resets = false

    /// `added`: the list of the added Machines, or nil before its first reading.
    init?(_ preparation: PreparationState, _ problem: RecoveryProblem?, added: RecordCondition?) {
        if case .unavailable(let reason) = preparation {
            title = "O Tailterm não conseguiu preparar o armazenamento"
            text = switch reason {
            case .space: "Falta espaço neste aparelho. Libere espaço e tente de novo."
            case .other: "Suas máquinas não podem ser lidas agora. Se continuar, bloqueie e desbloqueie o aparelho."
            }
            return
        }
        switch problem {
        case nil: return nil
        case .unavailableNow:
            title = "Não foi possível ler as identidades salvas"
            text = "Nada foi apagado. Se continuar, bloqueie e desbloqueie o aparelho."
        case .orphanKey:
            title = "Não foi possível preparar a proteção das identidades"
            text = "Nenhuma identidade foi salva ainda. Se continuar, bloqueie e desbloqueie o aparelho."
        case .synchronizationPending:
            title = "Falta concluir a gravação das identidades"
            text = "A última mudança pode já ter sido feita. Novas conexões esperam a confirmação do aparelho. Se continuar, verifique o espaço livre."
        case .damaged(let scope):
            title = "Não foi possível verificar as identidades salvas"
            text = switch scope {
            case .trust: "Por segurança, novas conexões estão bloqueadas. Isso pode acontecer depois de restaurar ou trocar de aparelho."
            case .trustAndRegistrations: "Por segurança, novas conexões estão bloqueadas. "
                + (added == .damaged ? "Seus" : "Suas máquinas e seus") + " textos não salvos continuam neste aparelho."
            }
            resets = true
        }
    }
}

/// The band about the added Machines, below the notice above.
struct AddedNotice: Equatable {
    enum Action { case retry, add }
    let title: String
    let text: String
    let action: Action?

    init?(_ condition: RecordCondition, below notice: ProtectionNotice?) {
        // The retry of that notice reads this list again too.
        if let notice, !notice.resets { return nil }
        switch condition {
        case .intact: return nil
        case .unavailableNow:
            title = "Não foi possível ler as máquinas que você adicionou"
            text = "Elas não foram apagadas."
            action = .retry
        case .damaged:
            title = "A lista das máquinas que você adicionou está ilegível"
            text = notice == nil ? "Para usá-las, adicione-as de novo." : "Primeiro, redefina a confiança."
            action = notice == nil ? .add : nil
        }
    }

    /// Every offer to add a Machine disappears while the answer would be no.
    static func canAdd(_ condition: RecordCondition?, below notice: ProtectionNotice?) -> Bool {
        notice == nil && condition != .unavailableNow
    }
}

extension ResetQuestion {
    /// Never say that something stays when it already cannot be read.
    var message: String {
        let added = manual == .intact ? "as que adicionou à mão" : "as que adicionar de novo à mão"
        let start = "O Tailterm vai esquecer a identidade de todas as máquinas e a lista atual. "
            + "Você vai conferir de novo a primeira máquina de consulta e \(added). "
        let texts: String? = if drafts != .intact {
            "Pode haver textos não salvos que não abrem agora. Nenhum é apagado."
        } else if scope == .trustAndRegistrations {
            "Se houver textos não salvos, eles ficam em Ajustes, para copiar ou descartar."
        } else { nil }
        let kept = switch manual {
        case .intact: texts == nil ? "Suas máquinas adicionadas, opções e rascunhos continuam."
                                   : "Suas máquinas adicionadas e opções continuam."
        case .damaged: "As opções continuam. A lista das máquinas que você adicionou já está ilegível e não muda agora."
        case .unavailableNow: "As opções continuam. A lista das máquinas que você adicionou não pôde ser lida agora e não muda."
        }
        return start + kept + (texts.map { " " + $0 } ?? "")
    }
}

enum AddFailure: Equatable {
    /// `pending`: the name may already be in the list. Repeating it finishes the write.
    case unchanged(String), pending(String)
    /// Another window replaced the list first. Repeating adds to that one.
    case conflict(String)

    var title: String {
        switch self {
        case .unchanged(let name): "Não foi possível adicionar \(name)"
        case .pending: "Falta concluir a gravação"
        case .conflict: "A lista mudou enquanto você editava"
        }
    }
    var text: String {
        switch self {
        case .unchanged: "A lista não mudou."
        case .pending(let name): "\(name) pode já estar na lista. Tente de novo para confirmar."
        case .conflict(let name): "Nada foi substituído. Tente de novo para adicionar \(name)."
        }
    }

    /// nil when the owner said no.
    init?(_ error: any Error, adding name: String) {
        switch error {
        case TrustError.declined: return nil
        case TrustError.stale: self = .conflict(name)
        case DurableFile.Failure.published: self = .pending(name)
        default: self = .unchanged(name)
        }
    }
}
