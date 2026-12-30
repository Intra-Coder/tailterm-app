import FileListing

/// One authenticated visit. The adapter retains the first end (including for late
/// observers), rejects subsequent requests and reports the same cause to blocked
/// operations. One listing can request up to 16 concurrent link walks.
/// close() must wake end() and cancel outstanding transport work.
public protocol RemoteFiles: AnyObject, Sendable {
    func realpath(_ path: RemotePath) async throws(FileError) -> RemotePath
    func list(_ path: RemotePath) async throws(FileError) -> [Entry]
    func readLink(_ path: RemotePath) async throws(FileError) -> RemotePath
    func stat(_ path: RemotePath, follow: Bool) async throws(FileError) -> Entry
    func end() async -> VisitEnd
    func close() async
}

public enum VisitEnd: Error, Equatable, Sendable {
    case unreachable, dropped, identityMismatch, machineRemoved, refused, approvalDenied, approvalExpired, cancelled
    /// Only the owner can say which Machine this is. Another visit starts from the list.
    case chooseMachine
    /// The Machine did not open SFTP. Trying again would not change that.
    case sftpUnavailable
    /// SFTP had opened and ended during the visit. It can be opened again.
    case sftpLost
}

public enum VisitWait: Sendable { case approval, vpn }

public enum FileError: Error, Equatable, Sendable {
    case missing, permission, failed, ended(VisitEnd)
}

public enum FileTarget: Equatable, Sendable {
    case folder(RemotePath), path(RemotePath), file(RemotePath), link(RemotePath)
}

public struct FileIntent: Equatable, Sendable {
    public let entry: RemotePath
    public let destination: RemotePath
    public let action: FileRow.Action
    public let size: UInt64?
}

public enum BrowserEvent: Sendable {
    case start, close, back, refresh, toggleHidden, retry, reconnect, cancelWait
    case editPath, dismissPath, jump(RemotePath)
    case open(Entry, in: RemotePath), crumb(RemotePath)
    case remember(RemotePath, index: Int, offset: Int)

    public static func jump(_ text: String) -> Self {
        .jump(RemotePath(bytes: Array(text.utf8)))
    }
}

public struct BrowserState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case initial, opening, waiting(VisitWait), loading, refreshing, ready, ended(VisitEnd), closed
    }

    public struct Position: Equatable, Sendable {
        public let index: Int
        public let offset: Int

        public init(index: Int, offset: Int) {
            self.index = index
            self.offset = offset
        }
    }

    public struct Field: Equatable, Sendable {
        public let text: String
        public internal(set) var error: FileError?

        public init(text: String, error: FileError? = nil) {
            self.text = text
            self.error = error
        }
    }

    public struct Failure: Equatable, Sendable {
        public let target: FileTarget
        public let error: FileError

        public init(target: FileTarget, error: FileError) {
            self.target = target
            self.error = error
        }
    }

    public internal(set) var phase: Phase
    public internal(set) var folder: RemotePath?
    public internal(set) var entries: [Entry]
    /// Desired filter while work is pending. The displayed rows use listedWithHidden.
    public internal(set) var showHidden: Bool
    public internal(set) var listedWithHidden: Bool
    public internal(set) var hasOmittedHidden: Bool
    public internal(set) var position: Position?
    public internal(set) var field: Field?
    public internal(set) var failure: Failure?
    public internal(set) var pending: FileTarget?
    public internal(set) var backLeavesVisit: Bool

    public init(phase: Phase = .initial, folder: RemotePath? = nil, entries: [Entry] = [],
                showHidden: Bool = false, listedWithHidden: Bool? = nil, hasOmittedHidden: Bool = false,
                position: Position? = nil, field: Field? = nil, failure: Failure? = nil,
                pending: FileTarget? = nil, backLeavesVisit: Bool = true) {
        self.phase = phase
        self.folder = folder
        self.entries = entries
        self.showHidden = showHidden
        self.listedWithHidden = listedWithHidden ?? showHidden
        self.hasOmittedHidden = hasOmittedHidden
        self.position = position
        self.field = field
        self.failure = failure
        self.pending = pending
        self.backLeavesVisit = backLeavesVisit
    }

    public var canReconnect: Bool {
        guard case .ended(let reason) = phase else { return false }
        return ![.identityMismatch, .machineRemoved, .chooseMachine, .sftpUnavailable].contains(reason)
    }

    /// The last element is current. Every segment is an absolute byte path.
    public var trail: [RemotePath] {
        guard let folder else { return [] }
        var result = [RemotePath.root]
        for name in folder.components { result.append(result.last!.child(name)) }
        return result
    }
}
