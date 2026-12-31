import Access
import FileBrowser
import FileListing

/// The strip above the listing: what happened, to which path, and the way out.
struct FilesNotice: Equatable {
    enum Action: Equatable { case reconnect(String), retry, close, machines }
    let title: String
    var target: String?
    var text: String?
    var action: Action?
    /// The cause is the Login user, which Options of the Machine changes. The action stays, for after that.
    var options = false

    /// VoiceOver and the announcement get the whole strip.
    var spoken: String { [title, target, text].compactMap { $0 }.joined(separator: "\n") }

    init?(_ state: BrowserState, machine: String, cause: AccessError?, ending: ConnectionEnding?) {
        guard case .ended(let reason) = state.phase else {
            // The path field shows its own error below it. This one, and its retry, stay.
            guard let failure = state.failure else { return nil }
            title = failure.error.title
            target = failure.target.display
            action = state.phase == .ready ? .retry : nil
            return
        }
        let folder = state.folder == nil ? nil : state.failure?.target.display
        if state.canReconnect { action = .reconnect(state.folder == nil ? "Tentar de novo" : "Reconectar") }
        if reason == .sftpUnavailable {
            title = "Não foi possível abrir os arquivos de \(machine)"
            text = "\(machine) não oferece SFTP. No Tailscale SSH, confira se TS_SSH_DISABLE_SFTP está ativado."
            action = .close
        } else if reason == .sftpLost {
            title = "O acesso aos arquivos de \(machine) caiu"
            // Leaving the path field forgets the jump that failed.
            target = (state.failure?.target ?? state.folder.map(FileTarget.folder))?.display
            text = "Reconecte para continuar."
            action = .reconnect("Reconectar")
        } else if cause == .identityReplaced {
            title = "A identidade de \(machine) foi substituída. Reconecte para usar a nova identidade."
            action = .reconnect("Reconectar")
        } else if let ending {
            title = ending.title
            text = ending.text
            options = ending.second == .options
            if ending.second == .machines || ending.second == .list { action = .machines } else { target = folder }
        } else {
            title = reason == .cancelled ? "Conexão cancelada." : "A conexão caiu."
        }
    }
}

private extension FileTarget {
    var display: String {
        switch self {
        case .file(let path): "Arquivo «\(path.text)»"
        case .link(let path): "Link «\(path.text)»"
        case .folder(let path): "Pasta «\(path.text)»"
        case .path(let path): "Caminho «\(path.text)»"
        }
    }
}

extension FileError {
    var title: String {
        switch self {
        case .missing: "Este caminho não existe"
        case .permission: "Sem permissão para ler"
        case .failed: "Não foi possível abrir"
        case .ended: "A conexão foi encerrada"
        }
    }

    /// Below the path field, which already shows the path.
    var reason: String {
        switch self {
        case .missing: "Este caminho não existe."
        case .permission: "O usuário de login não tem permissão para ler este caminho."
        case .failed: "Não foi possível abrir."
        case .ended: "A conexão foi encerrada."
        }
    }
}

extension RemotePath {
    /// Only to show. The original bytes remain the only input to an operation.
    var text: String { FileLabel(bytes).oneLine }
    var component: String { FileLabel(Array(bytes.split(separator: 47).last ?? [47])).oneLine }
}
