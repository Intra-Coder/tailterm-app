import Foundation
import Machines

/// What the sheets that edit say about a name, and about a change that another window made first.
enum EditingText {
    static let seedField = "Nome na tailnet"
    static let seedExample = "Ex.: servidor"
    static let seedLogin = "Usuário de login das máquinas de consulta"
    static let invalidSeed = "Use o nome da máquina na tailnet, como homelab ou homelab.exemplo.ts.net."
    static let invalidAddress = "Digite um nome da tailnet (como homelab ou homelab.exemplo.ts.net) ou um endereço 100.x da tailnet."
    /// Under a saved Seed that no search can ask.
    static let silentSeed = "Não pode ser consultada. Remova e adicione com o nome completo."

    static func numeric(_ number: String) -> String {
        "Um nome só de números não funciona sozinho. Use o nome completo, como \(number).exemplo.ts.net."
    }

    /// Why the typed Seed cannot be added. nil when it can, or when nothing was typed.
    static func refusal(_ draft: SeedDraft) -> String? {
        switch draft.validation {
        case .empty, .valid: nil
        case .invalid: invalidSeed
        case .numeric: numeric(digits(draft.input))
        case .duplicate: "Esse nome já está na lista."
        }
    }

    /// The same for a Machine added by hand.
    static func refusal(address entry: String) -> String? {
        do throws(ManualAddress.Failure) { _ = try ManualAddress(entry) }
        catch { return error == .numericName ? numeric(digits(entry)) : invalidAddress }
        return nil
    }

    private static func digits(_ entry: String) -> String { entry.filter { $0.isASCII && $0.isNumber } }

    /// The alert instead of the save. Nothing was written.
    struct Conflict: Equatable {
        /// `open` reads what is saved now, and may find that the Machine left.
        enum Action: Equatable { case keep, open, close }
        let title: String
        let text: String
        let open: String
        let actions: [Action]
    }

    static let listConflict = Conflict(title: "A lista mudou enquanto você editava", text: "Nada foi substituído.",
                                       open: "Abrir lista atual", actions: [.keep, .open])
    static let optionsConflict = Conflict(title: "As opções mudaram enquanto você editava", text: "Suas alterações não foram salvas.",
                                          open: "Abrir opções atuais", actions: [.keep, .open])
    static func left(_ name: String) -> String { "\(name) não está mais na lista" }
    static func removed(_ name: String) -> Conflict {
        Conflict(title: left(name), text: "Suas alterações não foram salvas.", open: "", actions: [.close])
    }

    static func label(_ action: Conflict.Action, of conflict: Conflict) -> String {
        switch action {
        case .keep: "Continuar editando"
        case .open: conflict.open
        case .close: "Fechar"
        }
    }
}
