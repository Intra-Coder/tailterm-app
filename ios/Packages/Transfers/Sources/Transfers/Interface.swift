import FileBrowser
import FileListing
import Foundation

public enum TransferBlock: Sendable {
    case bytes(Data)
    /// The transport has confirmed EOF. Neither size nor a short read is EOF.
    case end
}

/// Create a fresh, lazy handle for each attempt. close must interrupt a
/// concurrent read and return after teardown. An SFTP open in progress
/// cannot be interrupted. The source waits for it and closes the late handle.
public protocol TransferSource: Sendable {
    func read() async throws(FileError) -> TransferBlock
    func close() async
}

public enum TransferFailure: Error, Equatable, Sendable {
    case missing, permission, dropped, download, noSpace, cannotOpen, identityMismatch, tooLarge, cancelled

    case visit(VisitEnd)

    /// Access supplies the machine-specific wording for a failed reconnect.
    public func message(for viewer: Viewer) -> String? {
        switch self {
        case .missing: "Este arquivo não existe mais."
        case .permission: "O usuário de login não tem permissão para ler este arquivo."
        case .dropped: "A conexão caiu durante o download. Reconecte e tente de novo."
        case .download: viewer == .pdf ? "Não foi possível baixar o PDF." : "Não foi possível baixar a imagem."
        case .noSpace: "Falta espaço neste aparelho. Libere espaço e tente de novo."
        case .cannotOpen: viewer == .pdf ? "Não foi possível abrir este arquivo." : "Imagem indisponível"
        case .identityMismatch, .visit, .tooLarge, .cancelled: nil
        }
    }

    init(_ error: FileError) {
        switch error {
        case .missing: self = .missing
        case .permission: self = .permission
        case .failed: self = .download
        case .ended(.identityMismatch): self = .identityMismatch
        case .ended(.dropped): self = .dropped
        case .ended(let reason): self = .visit(reason)
        }
    }
}

public enum TransferEvent: Sendable {
    case open(FileIntent), retry, unavailable(Opening)
    /// Cancel, Back, OK, or closing a viewer. The browser keeps its folder.
    case dismiss
    case ended(VisitEnd), close
}

public enum Viewer: Equatable, Sendable { case image, pdf }

public struct Opening: Equatable, Sendable {
    public let viewer: Viewer
    public let url: URL
}

public enum PDFShareFailure: Error, Equatable, Sendable {
    case cancelled, unavailable, preparationFailed
}

public struct PDFDelivery: Equatable, Sendable {
    public let url: URL
    public let suggestedName: String
}

public struct TransferState: Sendable, Equatable {
    public init() {}

    init(phase: Phase = .idle, viewer: Viewer? = nil, name: String = "", total: UInt64? = nil, attempt: Int) {
        self.phase = phase
        self.viewer = viewer
        self.name = name
        self.total = total
        self.attempt = attempt
    }

    public enum Phase: Sendable, Equatable {
        case idle, waitingForPrevious, downloading, reconnecting, waiting(VisitWait), cancelling
        case ready, viewing(Viewer), failed(TransferFailure), identityMismatch, closed
    }

    public internal(set) var phase: Phase = .idle
    public internal(set) var viewer: Viewer?
    public internal(set) var name = ""
    public internal(set) var received: UInt64 = 0
    public internal(set) var total: UInt64?
    public enum Sharing: Equatable, Sendable { case idle, preparing, delivering, failed }
    public internal(set) var sharing: Sharing = .idle
    public internal(set) var opened: Opening?
    public internal(set) var attempt = 0

    public var handlesBack: Bool {
        switch phase {
        case .idle, .closed, .identityMismatch: false
        default: true
        }
    }

    public var canRetry: Bool {
        guard case .failed(let reason) = phase else { return false }
        return reason != .identityMismatch && reason != .visit(.sftpUnavailable)
    }

    public var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(received) / Double(total))
    }
}

extension FileIntent {
    var originalName: String {
        String(decoding: entry.bytes.split(separator: 47).last ?? [], as: UTF8.self)
    }

    var viewer: Viewer? {
        switch action {
        case .viewImage: .image
        case .openPDF: .pdf
        default: nil
        }
    }
}

extension RemotePath {
    var safeSuffix: String {
        let suffix = String(decoding: bytes.split(separator: 46).last ?? [], as: UTF8.self).lowercased()
        switch suffix {
        case "png", "jpg", "jpeg", "gif", "webp", "pdf": return suffix
        default: return "bin"
        }
    }
}

protocol PrivateTransfer: CustomReflectable, CustomStringConvertible, CustomDebugStringConvertible {}

extension PrivateTransfer {
    public var customMirror: Mirror { Mirror(self, children: [:]) }
    public var description: String { "<private>" }
    public var debugDescription: String { description }
}

extension TransferBlock: PrivateTransfer {}
extension TransferEvent: PrivateTransfer {}
extension TransferState: PrivateTransfer {}
extension Opening: PrivateTransfer {}
extension PDFDelivery: PrivateTransfer {}
extension Transfers: PrivateTransfer {}
extension TransferCache: PrivateTransfer {}
