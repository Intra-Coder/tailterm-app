/// What Access needs from contracts/Transport/Transport.objc.h, one method each. The next slice
/// adapts the generated classes to these protocols and decides nothing.
///
/// Every method may block its thread. Access never calls one from the main thread or from the
/// cooperative pool, except `probe` before it accepts the key. `close` ends every wait.
public protocol SSHDialer: Sendable {
    /// `TransportNewConnection`. An IP literal, port 22. Nothing is sent.
    func connection(to literal: String, forwardPort: UInt16) throws(SSHCode) -> any SSHConnection
}

public protocol SSHConnection: AnyObject, Sendable {
    func preferHostKey(_ blob: [UInt8]) throws(SSHCode)
    /// TCP only. Sends nothing.
    func connect() throws(SSHCode)
    func login(user: String) throws(SSHCode)
    /// One reader. After `.ended`, returns it again.
    func next() -> SSHEvent
    func answer(_ question: Int64, trusted: Bool) throws(SSHCode)
    /// Until `.loggedIn` it uses no network and returns at once: `wrongState` while the connection
    /// stands, or how it ended.
    func probe() throws(SSHCode)
    func openTerminal(command: [UInt8], columns: Int32, rows: Int32) throws(SSHCode) -> any SSHChannel
    func run(_ command: [UInt8]) throws(SSHCode) -> any SSHChannel
    func seedQuery()
    func fileOpening() -> any SSHFileOpening
    func openLoopback() throws(SSHCode) -> any SSHChannel
    /// Returns when all of its work has stopped. Again is harmless.
    func close()
}

/// Created without network work. Cancellation applies to this request alone.
public protocol SSHFileOpening: Sendable {
    func start() throws(SSHCode) -> any SSHFiles
    func cancel()
}

extension SSHConnection {
    public func openFiles() throws(SSHCode) -> any SSHFiles { try fileOpening().start() }
}

public enum SSHEvent: Sendable, Equatable {
    case hostKey([UInt8], question: Int64, rekey: Bool)
    case banner([UInt8])
    case loggedIn
    case ended(SSHCode)
}

public protocol SSHChannel: AnyObject, Sendable {
    /// One reader. After `.ended`, returns it again.
    func read() -> SSHOutput
    /// One writer.
    func write(_ bytes: [UInt8]) throws(SSHCode)
    func resize(columns: Int32, rows: Int32) throws(SSHCode)
    func close()
}

public enum SSHOutput: Sendable, Equatable {
    case data([UInt8], isError: Bool)
    case exited(Int64), signal, eof
    /// Every other end, by its code.
    case ended(SSHCode)
}

public protocol SSHFiles: AnyObject, Sendable {
    func realPath(_ name: [UInt8]) throws(SSHCode) -> [UInt8]
    func resolve(_ name: [UInt8]) throws(SSHCode) -> [UInt8]
    func readLink(_ name: [UInt8]) throws(SSHCode) -> [UInt8]
    func list(_ name: [UInt8]) throws(SSHCode) -> [RemoteEntry]
    func stat(_ name: [UInt8]) throws(SSHCode) -> RemoteAttributes
    func lstat(_ name: [UInt8]) throws(SSHCode) -> RemoteAttributes
    func openDownload(_ name: [UInt8]) throws(SSHCode) -> any SSHDownload
    func checkWritable(_ name: [UInt8]) throws(SSHCode)
    func createStaging(_ name: [UInt8]) throws(SSHCode) -> any SSHStaging
    func remove(_ name: [UInt8]) throws(SSHCode)
    func close()
}

public protocol SSHDownload: AnyObject, Sendable {
    var attributes: RemoteAttributes { get }
    /// The last piece says so and may carry bytes.
    func next() throws(SSHCode) -> (bytes: [UInt8], last: Bool)
    func close()
}

public protocol SSHStaging: AnyObject, Sendable {
    func finish(_ content: [UInt8], group: Int64, mode: Int32) throws(SSHCode) -> RemoteAttributes
    func close()
}

/// What the Machine reported. An absent value was not reported.
public struct RemoteAttributes: Sendable, Equatable {
    public enum Kind: String, Sendable { case file, folder, link, other }
    public var kind: Kind
    public var mode: Int32?
    public var size: Int64?
    public var user: Int64?
    public var group: Int64?
    /// Whole seconds.
    public var modified: Int64?

    public init(kind: Kind, mode: Int32? = nil, size: Int64? = nil, user: Int64? = nil,
                group: Int64? = nil, modified: Int64? = nil) {
        self.kind = kind
        self.mode = mode
        self.size = size
        self.user = user
        self.group = group
        self.modified = modified
    }
}

/// A name in a folder, in bytes. A link is not followed.
public struct RemoteEntry: Sendable, Equatable {
    public let name: [UInt8]
    public let attributes: RemoteAttributes
    public init(name: [UInt8], attributes: RemoteAttributes) {
        self.name = name
        self.attributes = attributes
    }
}

/// The transport's codes, spelled as in the header. An unknown text is `.internal`.
public enum SSHCode: String, Error, CaseIterable {
    case closed, unreachable, hostKeyRefused, hostKeyUnanswered, hostKeyChanged
    case loginRefused, loginTimeout, dropped, flooded
    case `internal` = "internal"
    case invalidArgument, wrongState
    case channelRefused, commandRefused
    /// A write or a resize on a channel that the Machine has ended, or a terminal that it closed
    /// without answering the start. That command may have run.
    case eof
    case forwardingDenied, forwardingUnsupported, portRefused, targetConnectFailed
    case filesUnavailable, missing, permission, notFile, tooManyLinks, fileFailed

    /// How the connection ended, as opposed to one operation on it. For `internal`, only the
    /// connection can tell.
    var endsConnection: Bool {
        switch self {
        case .closed, .unreachable, .hostKeyRefused, .hostKeyUnanswered, .hostKeyChanged,
             .loginRefused, .loginTimeout, .dropped, .flooded, .internal: true
        default: false
        }
    }

    /// Before Access adds what the banners explained.
    var accessError: AccessError {
        switch self {
        case .unreachable: .unreachable
        case .hostKeyRefused: .declined
        case .hostKeyUnanswered: .unanswered
        case .hostKeyChanged: .hostKeyMismatch(nil)
        case .loginRefused: .loginRefused
        case .loginTimeout: .approvalExpired
        case .closed: .cancelled
        case .channelRefused, .commandRefused: .channelRefused
        case .filesUnavailable: .sftpUnavailable
        case .wrongState, .invalidArgument: .wrongPurpose
        case .dropped, .flooded, .internal: .dropped
        default: .channelEnded
        }
    }
}
