import Access
import Foundation
import Machines

/// What the page says when a connection is over. The texts carry the Machine's name and nothing else
/// about it.
struct ConnectionEnding: Equatable {
    /// `machines` asks the owner to choose how to proceed.
    enum Second { case back, options, machines, list }
    /// The question of the identity was open, nobody answered it, and the identity is not saved.
    /// Nothing else may say so.
    enum Asking: Equatable {
        case session
        /// Another window was asking, and this one waited for its answer.
        case elsewhere
        /// The first Machine asked for the list, on the page of Machines.
        case firstSeed
    }
    let title: String
    var text: String?
    /// nil when there is nothing left to connect to.
    var retry: String? = "Tentar de novo"
    var second = Second.back
    var selectsMachine = true

    /// One reading of title and text, when both must be heard at once.
    var spoken: String? { second == .machines ? [title, text].compactMap(\.self).joined(separator: ". ") : nil }

    static func disconnected(_ machine: String) -> Self {
        Self(title: "Desconectado de \(machine)", retry: "Reconectar", selectsMachine: false)
    }

    /// The list was read, and this Machine is not in it. Only an ending of Access says that the owner removed it.
    static func missing(_ machine: Machine) -> Self {
        Self(title: "\(machine.name) não está mais na lista",
             text: "O Tailterm não se conectou. Atualize a lista ou adicione a máquina de novo.", retry: nil, second: .list)
    }

    /// The list has something that may or may not be it.
    static func choose(_ machine: Machine) -> Self {
        failed(.chooseMachine, machine: machine.magicDNSName ?? machine.name)
    }

    static func failed(_ error: AccessError, machine: String, wasOpen: Bool = false, approving: Bool = false,
                       asking: Asking? = nil, terminal: Bool = false) -> Self {
        func failed(_ text: String) -> Self { Self(title: "Não foi possível conectar a \(machine)", text: text) }
        func notOpened(_ text: String) -> Self { Self(title: "O terminal de \(machine) não abriu", text: text) }
        let notIn = "O Tailterm não entrou na máquina."
        switch error {
        case .vpnOff: return failed("A VPN do Tailscale está desligada. Ligue-a e tente de novo.")
        case .unreachable: return failed("Verifique se ela está ligada, conectada ao Tailscale e com o SSH ativo.")
        case .outsideTailnet:
            return failed("O nome da máquina aponta para um endereço fora da tailnet, e o app não se conectou a ele. Confira o nome ou o DNS da rede.")
        case .declined, .trust(.declined): return Self(title: "Você não confiou em \(machine)", text: notIn)
        case .cancelled, .trust(.cancelled): return Self(title: "Conexão cancelada.")
        case .trust(.blocked), .trust(.refreshRequired):
            return Self(title: "A identidade de \(machine) precisa ser conferida",
                        text: "Atualize a lista de máquinas antes de conectar.")
        case .chooseMachine:
            if MachineID(machine)?.isAddress == true {
                return Self(title: "Escolha como conectar",
                            text: "Um nome da lista tem agora o endereço \(machine). Pode ser outra máquina, e o Tailterm não se conectou.",
                            retry: nil, second: .machines)
            }
            return Self(title: "Escolha a máquina na lista",
                        text: "O Tailterm não conseguiu confirmar qual delas é \(machine) e não se conectou.",
                        retry: nil, second: .machines)
        case .unanswered: return Self(title: "A confirmação expirou", text: notIn)
        case .hostKeyMismatch, .trust(.mismatch): return Self(title: "A identidade de \(machine) mudou")
        case .loginRefused:
            return failed("A máquina recusou o login sem senha. Verifique se o Tailscale SSH está ativo e permite esse usuário.")
        case .policyDenied:
            return failed("A política da tailnet negou o login. Revise as regras de SSH para esta máquina e este usuário.")
        case .unknownLoginUser:
            var ending = failed("O usuário de login não existe na máquina. Confira o nome ou crie a conta na máquina.")
            ending.second = .options
            return ending
        case .channelRefused where terminal: return notOpened("A máquina recusou abrir o terminal.")
        case .channelEnded where terminal:
            // The connection was still up, so nothing here may blame the network.
            guard wasOpen else {
                return notOpened("A máquina fechou o terminal antes de responder. O comando pode ter sido executado.")
            }
            return Self(title: "Sessão encerrada", text: "\(machine) encerrou o terminal.", retry: "Reconectar")
        case .approvalDenied: return Self(title: "O acesso a \(machine) não foi aprovado")
        case .approvalExpired:
            return Self(title: "O tempo para aprovar terminou", text: "Conecte de novo para receber outra página.",
                        retry: "Conectar de novo")
        case .channelEnded:
            return Self(title: "Não foi possível concluir a operação em \(machine)", text: "A conexão continua ativa.")
        case .dropped where approving:
            return Self(title: "A conexão caiu durante a aprovação",
                        text: "O aparelho pode interromper o Tailterm quando você abre outro app. Conecte de novo e, se pegar um código em outro app, volte logo. Talvez seja preciso aprovar outra vez.",
                        retry: "Conectar de novo")
        case .dropped where asking != nil:
            return Self(title: "A conexão caiu durante a confirmação",
                        text: asking == .firstSeed ? "A lista não foi buscada. Conecte de novo e responda logo."
                            : "A identidade não foi salva. A máquina pode encerrar a espera após alguns minutos. Conecte de novo e responda logo"
                                + (asking == .elsewhere ? ", aqui ou na outra janela." : "."),
                        retry: "Conectar de novo")
        case .machineRemoved:
            return Self(title: "\(machine) foi removida",
                        text: wasOpen ? "A conexão foi encerrada." : "O Tailterm não se conectou.", retry: nil)
        case .identityReplaced:
            let title = "A identidade de \(machine) foi trocada"
            guard wasOpen else {
                return Self(title: title, text: "O Tailterm não se conectou. Tente de novo para usar a nova identidade.")
            }
            return Self(title: title, text: "A conexão foi encerrada. Reconecte para usar a nova identidade.", retry: "Reconectar")
        case .trustWithdrawn, .trust(.stale):
            return Self(title: "A confiança em \(machine) mudou durante a conexão", text: "\(notIn) Tente de novo.")
        case .trust(.unavailableNow):
            return Self(title: "Não foi possível ler as identidades salvas",
                        text: "Nada foi apagado. Se continuar, bloqueie e desbloqueie o aparelho.")
        case .trust(.corrupt):
            return Self(title: "Não foi possível verificar as identidades salvas",
                        text: "Por segurança, novas conexões estão bloqueadas. Isso pode acontecer depois de restaurar ou trocar de aparelho.")
        case .trust(.writeFailed):
            return Self(title: "Não foi possível salvar a identidade de \(machine)", text: notIn)
        default:
            if wasOpen {
                return Self(title: "A conexão com \(machine) caiu", text: "Verifique a rede e reconecte.", retry: "Reconectar")
            }
            return failed("A conexão caiu. Verifique a rede e tente de novo.")
        }
    }
}

extension HostKey {
    /// "Ed25519", for the line of detail.
    var kind: String {
        switch algorithm {
        case "ssh-ed25519": "Ed25519"
        case "ssh-rsa": "RSA"
        case "ecdsa-sha2-nistp256": "ECDSA P-256"
        case "ecdsa-sha2-nistp384": "ECDSA P-384"
        case "ecdsa-sha2-nistp521": "ECDSA P-521"
        default: algorithm
        }
    }

    /// The 43 characters after "SHA256:", in groups of four.
    var groups: String {
        let digits = Array(fingerprint.drop { $0 != ":" }.dropFirst())
        return stride(from: 0, to: digits.count, by: 4)
            .map { String(digits[$0..<min($0 + 4, digits.count)]) }.joined(separator: " ")
    }
}

/// The actions are derived from the rows displayed in this window. A tap reads the list again.
@MainActor
struct AddressNotice {
    static let output = "Conectar abre um terminal novo e apaga a saída desta tela."
    let ending: ConnectionEnding
    let title: String
    let connect: (() -> Void)?
    private let address: String

    /// A narrow column can wrap at separators, even at the largest text size.
    /// Speech always uses the original address.
    func display(_ text: String) -> String {
        let wrapped = address.replacingOccurrences(of: ".", with: ".\u{200B}")
            .replacingOccurrences(of: ":", with: ":\u{200B}")
        return text.replacingOccurrences(of: address, with: wrapped)
    }

    init?(_ machine: Machine, rows: [Machine], connect: @escaping () -> Void) {
        guard let id = machine.id, id.isAddress else { return nil }
        address = id.name
        title = "Conectar a \(id.name)"
        if rows.contains(where: { $0.id == id && $0.mark != nil }) {
            ending = .choose(machine)
            self.connect = connect
        } else {
            self.connect = nil
            if rows.contains(where: { $0.magicDNSName != nil && $0.tailnetAddresses.contains { MachineID($0) == id } }) {
                ending = ConnectionEnding(title: "Escolha a máquina na lista",
                                          text: "O endereço \(id.name) não aparece mais na lista. Para conectar, escolha pelo nome.",
                                          retry: nil, second: .machines)
            } else {
                ending = .missing(machine)
            }
        }
    }
}
