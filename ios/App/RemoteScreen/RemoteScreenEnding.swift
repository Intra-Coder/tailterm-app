import Access
import Foundation
import Machines
import PrivateRoute
import RemoteScreen

struct RemoteScreenEnding {
    let title: String
    let text: String
    var retry: Bool
    var changePort: Bool
    var identity = false
    var session = false
    var tailscale = false
    var closeOnly = false
    var securityStop = false
    var details: String?
    var key: HostKey?
    var inputOverflow = false

    init(_ title: String, _ text: String = "", retry: Bool = false, changePort: Bool = false) {
        self.title = title
        self.text = text
        self.retry = retry
        self.changePort = changePort
    }

    static var vpn: Self {
        var end = Self("Tailscale indisponível", "Abra o Tailscale e confira se a VPN está ligada.", retry: true)
        end.tailscale = true
        return end
    }

    static func security(_ reason: RouteError?, machine: String, hadFrame: Bool) -> Self? {
        var end: Self
        switch reason {
        case .access(.trust(.mismatch(let key))):
            return security(.access(.hostKeyMismatch(key)), machine: machine, hadFrame: hadFrame)
        case .access(.hostKeyMismatch(let key)):
            end = .init("A identidade de \(machine) mudou",
                        hadFrame ? "A Tela remota foi encerrada. Pode ser outra máquina no lugar dela."
                        : "A Tela remota não foi aberta. Confira a identidade na própria máquina antes de voltar.")
            end.key = key
            end.closeOnly = true
        case .access(.identityReplaced):
            end = .init("A identidade de \(machine) foi trocada",
                        "A Tela remota foi encerrada. Volte à lista e abra de novo para usar a nova identidade.")
        case .access(.machineRemoved):
            end = .init("\(machine) foi removida", "A Tela remota foi encerrada.")
        default: return nil
        }
        end.securityStop = true
        return end
    }

    static func route(_ reason: RouteError, machine: String, port: UInt16, approving: Bool) -> Self {
        let local = "O servidor de tela precisa aceitar conexões na própria máquina, em 127.0.0.1."
        let forwarding = "O SSH de \(machine) não permite a Tela remota"
        switch reason {
        case .forwardingDenied:
            var end = Self(forwarding, "O acesso funcionou, mas a máquina não aceita encaminhar conexões. Quem cuida dela precisa permitir isso no SSH. A restrição pode ser só da porta \(port).", changePort: true)
            end.details = "OpenSSH: AllowTcpForwarding e PermitOpen. Tailscale SSH: TS_SSH_DISABLE_FORWARDING e a política de acesso."
            return end
        case .unsupported:
            return .init(forwarding, "O servidor SSH dela não oferece encaminhamento de conexões.")
        case .portRefused:
            return .init("\(machine) recusou a porta \(port)", "\(local) Confira também o número da porta.", retry: true, changePort: true)
        case .targetConnectFailed:
            return .init("Não foi possível abrir a Tela remota",
                         "\(machine) não conseguiu acessar a porta \(port) e não informou o motivo. \(local)", retry: true, changePort: true)
        case .timeout:
            return .init("\(machine) demorou a responder", "A Tela remota não foi aberta.", retry: true, changePort: true)
        case .access(.identityRequired(.missing)):
            var end = Self("Falta conferir a identidade de \(machine)",
                           "A Tela remota só abre com uma identidade confirmada. Abra uma sessão para conferir e depois volte aqui.")
            end.session = true
            return end
        case .access(.identityRequired(.automaticOnly)):
            var end = Self("Confirme a identidade de \(machine)",
                           "A identidade salva veio de uma máquina de consulta que você ainda não confirmou.")
            end.identity = true
            return end
        case .access(.cancelled):
            return .init("Conexão interrompida", "A Tela remota de \(machine) foi encerrada.")
        case .access(.dropped) where approving, .access(.unreachable) where approving, .access(.vpnOff) where approving:
            let message = ConnectionEnding.failed(.dropped, machine: machine, approving: true)
            return .init(message.title, message.text?.replacingOccurrences(of: "Conecte de novo", with: "Toque em Reconectar") ?? "", retry: true)
        case .access(.vpnOff): return .vpn
        case .access(.outsideTailnet):
            return .init("Endereço fora da tailnet", "Confira o nome ou o endereço de \(machine).")
        case .access(.dropped) where !approving:
            return .init("Conexão caiu", "A Tela remota de \(machine) foi encerrada.", retry: true)
        case .access(let access):
            if let end = security(reason, machine: machine, hadFrame: false) { return end }
            let message = ConnectionEnding.failed(access, machine: machine, approving: approving)
            return .init(message.title, message.text?.replacingOccurrences(of: "Conecte de novo", with: "Toque em Reconectar") ?? "",
                         retry: reason.canRetry || (approving && access == .dropped))
        case .alreadyUsed:
            return .init("Conexão interrompida", "A Tela remota de \(machine) foi encerrada.")
        }
    }

    static func screen(_ reason: ScreenEnd, machine: String, port: UInt16, askedPassword: Bool) -> Self {
        let ended = "A Tela remota de \(machine) foi encerrada."
        switch reason {
        case .hostKeyMismatch: return security(.access(.hostKeyMismatch(nil)), machine: machine, hadFrame: askedPassword)!
        case .identityReplaced: return security(.access(.identityReplaced), machine: machine, hadFrame: askedPassword)!
        case .machineRemoved: return security(.access(.machineRemoved), machine: machine, hadFrame: askedPassword)!
        case .dropped, .unreachable, .routeLost:
            if askedPassword { return .init("Conexão caiu", ended, retry: true) }
            return .init("Não foi possível abrir a Tela remota",
                         "A conexão fechou antes de pedir a senha. Confira se a porta \(port) é a da Tela remota e se ela aceita conexões na própria máquina, em 127.0.0.1.",
                         retry: true, changePort: true)
        case .authenticationFailed:
            return .init("Senha VNC recusada", "\(machine) não aceitou a senha. Confira e digite de novo ao reconectar.", retry: true)
        case .closedByOwner: return .init("Desconectado", "Você encerrou a Tela remota de \(machine).", retry: true)
        case .cancelled: return .init("Conexão interrompida", ended)
        case .background:
            return .init("Tela remota encerrada", "A Tela remota de \(machine) foi encerrada quando o app foi para segundo plano.", retry: true)
        case .inputOverflow:
            var end = Self("Envio interrompido", "A conexão com \(machine) não acompanhou os comandos e foi encerrada.", retry: true)
            end.inputOverflow = true
            return end
        case .timeout: return .route(.timeout, machine: machine, port: port, approving: false)
        case .unsupportedVersion: return .init("Versão VNC não suportada", ended)
        case .unauthenticatedRefused: return .init("Conexão sem senha recusada", ended)
        case .unsupportedAuthentication: return .init("Autenticação VNC não suportada", ended)
        case .unsupportedEncoding: return .init("Formato de imagem não suportado", ended)
        case .protocolError: return .init("Falha de protocolo VNC", ended)
        }
    }
}
