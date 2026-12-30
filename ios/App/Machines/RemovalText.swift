import Foundation
import Machines

/// Every word of "Tirar da lista manual" and of "Remover", in one place. `name` is the full DNS or,
/// without one, what was typed. The conditions are in `MachineRemoval`.
enum RemovalText {
    // MARK: Tirar da lista manual

    static let unmarkSection = "Também na sua lista manual"
    static let unmark = "Tirar da lista manual"
    static let unmarked = "Retirada da lista manual"
    static let retry = "Tentar de novo"

    static func effect(_ row: MachineRemoval.Row) -> String {
        switch row {
        case .stays: "Ela continua na lista enquanto a consulta a informar. Opções, identidade e rascunhos não mudam."
        case .leaves: "Ela sai da lista até a consulta informá-la de novo. Opções, identidade e rascunhos não mudam."
        case .notOffered: "Ela sai da lista, porque a consulta não a oferece para conexão. Opções, identidade e rascunhos não mudam."
        }
    }

    /// What happens in Options once the mark has gone.
    enum AfterUnmark: Equatable { case leave, announce, ask }
    static func afterUnmark(rowLeft: Bool, editing: Bool) -> AfterUnmark {
        rowLeft ? (editing ? .ask : .leave) : .announce
    }

    static let discard = "Descartar as alterações?"
    /// `left`: the Machine that Tirar just took out of the list. nil for the usual way out.
    static func discarding(left name: String?) -> String {
        name.map { "\($0) já saiu da lista. O que você mudou nas opções não foi salvo." } ?? "O que você mudou não foi salvo."
    }

    static func unmarkFailure(_ state: MachineRemoval.Unmarking, _ name: String) -> (title: String, text: String)? {
        switch state {
        case .idle: nil
        case .failed: ("Não foi possível tirar da lista manual", "Nada mudou.")
        case .unconfirmed: ("Falta concluir a gravação", "\(name) pode já ter saído da lista manual. Tente de novo para confirmar.")
        }
    }

    // MARK: Remover, in Options

    static let open = "Remover…"
    static let consequence = "Apaga deste aparelho as opções, a identidade e os textos não salvos."
    static func blocked(_ name: String) -> String {
        "Não é possível remover \(name) agora, porque o Tailterm não consegue verificar todos os rascunhos dela."
    }

    /// The place of a Machine among the Seeds.
    enum SeedStanding: Equatable { case notOne, oneOfMany, only }

    /// In "A identidade de … mudou": the one thing to do in this case. nil when nothing in the app helps.
    /// A Seed cannot confirm its own new identity, and leaves the Seeds before Remover.
    static func reinstalled(seed: SeedStanding = .notOne, reported: Bool, canRemove: Bool) -> String? {
        let check = "O Tailterm vai mostrar a nova identidade para você conferir."
        switch seed {
        case .oneOfMany: return "Se você a reinstalou, atualize a lista por outra máquina de consulta. " + check
        case .only:
            return "Se você a reinstalou, configure uma segunda máquina de consulta. Sem outra, o Tailterm não tem como confirmar a identidade nova desta."
        case .notOne:
            if canRemove { return "Se você a reinstalou, remova-a e adicione de novo." }
            return reported ? "Se você a reinstalou, atualize a lista. " + check : nil
        }
    }

    // MARK: Remover, its sheet

    struct Sheet: Equatable {
        enum Action: Equatable {
            case cancel, close, remove, retry, finish, openSeeds
            /// It changes nothing, so it can be always in sight.
            var isSafe: Bool { self == .cancel || self == .close }
        }
        let title: String
        /// "Conecta por nas", only for a repeated name typed by hand.
        var place: String?
        /// "Algo mudou…" or what is already gone, above all the rest.
        var notice: String?
        var paragraphs: [String] = []
        var losses: [String] = []
        var sessions: String?
        var stays: String?
        /// The safe one first.
        var actions: [Action]
    }

    static let failedAgain = "Ainda não foi possível."

    static let losses = "Se remover, serão apagados deste aparelho:"

    /// What the removal erased before it stopped. nil when that is nothing.
    private static func gone(_ change: MachineRemoval.Change?, _ shown: RemovalFacts) -> String? {
        switch change {
        case nil, .deciding: nil
        case .afterTexts:
            (shown.drafts?.texts ?? 0) > 0 ? "Os textos não salvos de antes já foram apagados, e há texto novo." : "Os textos não salvos já foram apagados."
        // The start is noted before anything is erased.
        case .afterPart: "Parte do que havia dela pode já ter sido apagada."
        }
    }

    private static func notice(_ change: MachineRemoval.Change?, _ shown: RemovalFacts) -> String? {
        if let gone = gone(change, shown) { return "Algo mudou durante a remoção. \(gone) Confira o que falta." }
        return change == nil ? nil : "Algo mudou enquanto você decidia. Confira de novo."
    }
    static let staysHere = "Continua neste aparelho"
    static func removed(_ name: String) -> String { "\(name) foi removida" }

    static func label(_ action: Sheet.Action) -> String {
        switch action {
        case .cancel: "Cancelar"
        case .close: "Fechar"
        case .remove: "Remover"
        case .retry: retry
        case .finish: "Terminar remoção"
        case .openSeeds: "Abrir Máquinas de consulta"
        }
    }

    static func sheet(_ step: MachineRemoval.Step, _ shown: RemovalFacts, changed: MachineRemoval.Change?, failedAgain: Bool = false,
                      repeated: Bool, now: Date) -> Sheet {
        let retryNotice = failedAgain ? Self.failedAgain : nil
        let name = shown.removal.machine.name
        switch step {
        case .question: return question(shown, name, changed: changed, repeated: repeated, now: now)
        case .seed:
            let seed = shown.removal.seed
            var text = ["Tire-a primeiro de Máquinas de consulta. Depois, volte aqui para remover."
                + (shown.removal.hasIdentity ? " Até lá, a identidade dela continua salva." : "")]
            // Under the name of the title there is nothing to explain.
            let names = (seed?.names ?? []).filter { MachineID($0) != shown.removal.machine }
            if !names.isEmpty { text.append("Ela está lá como \(names.joined(separator: " e ")).") }
            if seed?.isOnlySeed == true { text.append("Adicione outra antes, para a lista continuar funcionando.") }
            return Sheet(title: "\(name) também é máquina de consulta", notice: gone(changed, shown),
                         paragraphs: text, actions: [.cancel, .openSeeds])
        case .appeared(let erased, let informed):
            // After "Ela apareceu na última consulta", what is new is the identity or the row.
            let title = shown.removal.presence != .withoutIdentity ? "\(name) apareceu na consulta"
                : informed ? "A consulta agora informa a identidade de \(name)" : "A consulta agora oferece \(name) para conexão"
            return Sheet(title: title,
                         paragraphs: [erased ? "A remoção parou. Parte do que havia dela pode já ter sido apagada deste aparelho." : "Nada foi apagado."],
                         actions: [.close])
        case .failed:
            return Sheet(title: "Não foi possível remover \(name)", paragraphs: ["Nada foi apagado."], actions: [.close, .retry])
        case .unfinished:
            return Sheet(title: "A remoção de \(name) não terminou", notice: retryNotice, paragraphs: ["Parte do que havia dela pode já ter sido apagada deste aparelho. Tente terminar a remoção."], actions: [.close, .finish])
        case .cachePending:
            return Sheet(title: "A remoção de \(name) não terminou", notice: retryNotice,
                         paragraphs: ["Parte do que havia dela pode já ter sido apagada deste aparelho. "
                                      + "Falta gravar a mudança na lista de máquinas. Se continuar, verifique o espaço livre."],
                         actions: [.close, .finish])
        case .unconfirmed:
            return Sheet(title: "A remoção de \(name) não terminou", notice: retryNotice,
                         paragraphs: ["Ela pode já ter saído da lista. Termine para confirmar."], actions: [.close, .finish])
        }
    }

    private static func question(_ shown: RemovalFacts, _ name: String, changed: MachineRemoval.Change?, repeated: Bool, now: Date) -> Sheet {
        let removal = shown.removal, drafts = shown.drafts
        var lost: [String] = []
        if removal.hasOptions { lost.append("opções") }
        if removal.hasIdentity { lost.append("identidade salva") }
        if (drafts?.texts ?? 0) > 0 { lost.append("textos não salvos") }
        var text: [String] = []
        if removal.presence != .neverReported, let answer = removal.answer {
            let source = "respondida por \(answer.seed) \(answer.age(at: now).text)"
            text.append(removal.presence == .withoutIdentity
                ? "Ela apareceu na última consulta, \(source), mas sem identidade para conferir."
                : "Ela não apareceu na última consulta, \(source). Isso não prova que ela deixou de existir.")
            // In place of the losses, or nothing would say what the button does.
            if lost.isEmpty, removal.isManual { text.append("Se remover, ela sai da lista.") }
        } else if removal.isManual { text.append("Ela sai da lista.") }
        return Sheet(title: "Remover \(name)?",
                     place: repeated && !removal.machine.isFullName ? "Conecta por \(name)" : nil,
                     notice: notice(changed, shown),
                     paragraphs: text, losses: lost, sessions: sessions(shown.sessions),
                     stays: unattributed(drafts?.unattributed ?? 0, name), actions: [.cancel, .remove])
    }

    private static func sessions(_ count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1: "A sessão aberta nela será encerrada."
        default: "As \(count) sessões abertas nela serão encerradas."
        }
    }

    private static func unattributed(_ count: Int, _ name: String) -> String? {
        switch count {
        case ...0: nil
        case 1: "1 rascunho que o Tailterm não consegue ler. Não sabemos de que máquina ele é, por isso remover \(name) não o apaga."
        default: "\(count) rascunhos que o Tailterm não consegue ler. Não sabemos de que máquina eles são, por isso remover \(name) não os apaga."
        }
    }
}
