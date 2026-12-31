import FileBrowser
import FileListing
import SwiftUI
import Transfers

@MainActor @Observable
final class TransferPresentation {
    let visit: Transfers
    private(set) var state = TransferState()
    private(set) var previous = TransferState()
    private(set) var unsupported: FileIntent?
    private var cancellation: Int?
    private var identityClosed = false

    init(visit: Transfers) { self.visit = visit }

    var presented: Bool {
        unsupported != nil || state.handlesBack || (state.phase == .identityMismatch && !identityClosed)
    }

    /// The caller still routes folders and text. The path has already been resolved by FileBrowser.
    @discardableResult
    func open(_ intent: FileIntent) -> Bool {
        switch intent.action {
        case .viewImage, .openPDF:
            send(.open(intent))
        case .unsupported:
            guard !presented else { return false }
            unsupported = intent
        default:
            return false
        }
        return true
    }

    @discardableResult
    func back() -> Bool {
        if unsupported != nil {
            unsupported = nil
        } else if state.phase == .identityMismatch, !identityClosed {
            identityClosed = true
        } else {
            guard state.handlesBack else { return false }
            if state.phase == .cancelling { return true }
            switch state.phase {
            case .downloading, .waiting, .waitingForPrevious, .reconnecting, .ready:
                cancellation = state.attempt
            default: break
            }
            send(.dismiss)
        }
        return true
    }

    func send(_ event: TransferEvent) {
        Task { await visit.send(event) }
    }

    func observe() async {
        for await update in await visit.states() {
            if update.phase != .cancelling { previous = update }
            state = update
            if let attempt = cancellation {
                if update.phase == .idle, update.attempt == attempt {
                    AccessibilityNotification.Announcement("Download cancelado.").post()
                    cancellation = nil
                } else if update.attempt != attempt || update.phase == .identityMismatch || update.phase == .closed {
                    cancellation = nil
                }
            }
            if update.phase == .ready { _ = await visit.takeOpening() }
        }
    }
}

struct TransferVisitNotice {
    let text: String
    var retry = true
    var prefixName = true
}

struct TransferActions {
    var openApproval: () -> Void
    var openVPN: () -> Void
    var visitNotice: ((VisitEnd) -> TransferVisitNotice?)? = nil
    var identity: ConnectionWindow.Mismatch? = nil
}

func transferSize(_ bytes: UInt64) -> String {
    switch ReadableSize(bytes: bytes) {
    case .bytes(let count): "\(count) B"
    case .kib(let count): "\(count) KiB"
    case .mib(let count): "\(count) MiB"
    }
}

func transferVisitNotice(_ reason: VisitEnd, machine: String) -> TransferVisitNotice {
    switch reason {
    case .unreachable:
        TransferVisitNotice(text: "Verifique se \(machine) está ligada, conectada ao Tailscale e com o SSH ativo.")
    case .approvalDenied:
        TransferVisitNotice(text: "O acesso a \(machine) não foi aprovado.")
    case .approvalExpired:
        TransferVisitNotice(text: "O tempo para aprovar terminou. Conecte de novo para receber outra página.")
    case .sftpUnavailable:
        TransferVisitNotice(text: "\(machine) não oferece SFTP. No Tailscale SSH, confira se TS_SSH_DISABLE_SFTP está ativado.",
                            retry: false)
    case .sftpLost:
        TransferVisitNotice(text: "O acesso aos arquivos de \(machine) caiu. Reconecte para continuar.")
    case .machineRemoved:
        TransferVisitNotice(text: "Esta máquina foi removida do Tailterm.", retry: false, prefixName: false)
    case .chooseMachine:
        TransferVisitNotice(text: "Escolha a máquina na lista.", retry: false, prefixName: false)
    case .refused:
        TransferVisitNotice(text: "A máquina recusou a conexão.")
    case .cancelled:
        TransferVisitNotice(text: "Conexão cancelada.")
    case .dropped:
        TransferVisitNotice(text: "A conexão com \(machine) caiu.")
    case .identityMismatch:
        TransferVisitNotice(text: "A identidade de \(machine) mudou.", retry: false, prefixName: false)
    }
}
