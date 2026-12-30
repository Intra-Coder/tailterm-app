import Access
import Machines
import Shell

/// The panel under the last output. A colour never tells the cases apart: the icon, the title and
/// the text do. Red is only for a possible impostor, on its own sheet.
struct SessionEnding: Equatable {
    let title: String
    let text: String
    let symbol: String
    var reconnects = true
    /// The key received, to show again.
    var identity: Identity?
    struct Identity: Equatable { let key: HostKey? }

    static let unsent = "O que você digitou ou colou por último pode não ter chegado."

    /// `away` when the app was in the background, which is then the likely cause of a drop. `unsent` when
    /// something that the app had accepted was still here.
    static func of(_ reason: EndReason, cause: AccessError?, machine: String, away: Bool, unsent: Bool) -> Self {
        let ending = of(reason, cause: cause, machine: machine, away: away)
        guard unsent else { return ending }
        return Self(title: ending.title, text: ending.text + " " + Self.unsent, symbol: ending.symbol,
                    reconnects: ending.reconnects, identity: ending.identity)
    }

    static func of(_ reason: EndReason, cause: AccessError?, machine: String, away: Bool) -> Self {
        let ended = "Sessão encerrada"
        switch (reason, cause) {
        case (.remoteExit(let status), _):
            return Self(title: ended, text: "O terminal remoto saiu com código \(status). Se foi inesperado, verifique a saída acima.",
                        symbol: "terminal")
        case (.remoteSignal, _):
            return Self(title: ended, text: "O terminal remoto foi encerrado por um sinal. Verifique o que encerrou o processo na máquina.",
                        symbol: "bolt")
        case (.hostKeyMismatch, .hostKeyMismatch(let key)):
            return mismatch(machine, key)
        case (.hostKeyMismatch, _):
            return mismatch(machine, nil)
        case (_, .identityReplaced):
            return Self(title: ended, text: "Você confirmou outra identidade para \(machine).", symbol: "key")
        case (_, .machineRemoved):
            return Self(title: ended, text: "Você removeu \(machine) da lista.", symbol: "trash", reconnects: false)
        case (_, .channelRefused):
            return Self(title: ended, text: "\(machine) não abriu um terminal.", symbol: "nosign")
        case (_, .channelEnded):
            return Self(title: ended, text: "\(machine) encerrou o terminal sem informar o código de saída.", symbol: "stop.circle")
        default:
            return Self(title: "A conexão com \(machine) caiu",
                        text: away ? "O Tailterm estava em segundo plano." : "Verifique a rede e reconecte.", symbol: "wifi.slash")
        }
    }

    /// Reconectar did not connect. The output of the Session that ended is still above.
    static func refused(_ refusal: ConnectionEnding) -> Self {
        Self(title: refusal.title, text: refusal.text ?? "", symbol: "list.bullet", reconnects: false)
    }

    private static func mismatch(_ machine: String, _ key: HostKey?) -> Self {
        Self(title: "Sessão encerrada", text: "A identidade de \(machine) mudou.", symbol: "exclamationmark.shield",
             reconnects: false, identity: Identity(key: key))
    }
}
