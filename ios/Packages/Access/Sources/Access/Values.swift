import Machines

/// Where to log in and as whom.
public struct Target: Sendable, Equatable, Redacted {
    public let machine: MachineID
    public let loginUser: String
    /// What the list reported. Evidence about the VPN route only, never dialled.
    let reported: [IPAddress]
    /// The machine that the login user was chosen for. Another one may have the name by now. nil for a
    /// Seed, and never accepted for a row.
    let mark: IdentityMark?

    public init(machine: MachineID, loginUser: String, reportedAddresses: [String] = [], mark: IdentityMark?) {
        self.machine = machine
        self.mark = mark
        self.loginUser = loginUser
        reported = reportedAddresses.compactMap(IPAddress.init(literal:))
    }

    /// The full name whenever the list has one. nil for a row that cannot connect.
    public init?(_ machine: Machine) {
        guard let id = machine.id else { return nil }
        self.init(machine: id, loginUser: machine.loginUser, reportedAddresses: machine.tailnetAddresses, mark: machine.mark)
    }
}

/// A port on the Machine's own 127.0.0.1.
public struct LoopbackPort: Sendable, Equatable {
    public let number: UInt16
    public init?(_ number: UInt16) {
        guard number != 0 else { return nil }
        self.number = number
    }
}

/// Fixed at the login. A link opens nothing else.
public struct LoginPurpose: Sendable, Equatable {
    enum Kind: Equatable { case session, files, remoteScreen(LoopbackPort), seed }
    let kind: Kind
    private(set) var approvalWait: (@Sendable (Bool) -> Void)?
    /// Shared by the login, its link and the route. Not part of what the link may open.
    var ending: EndRecord?
    var search: SeedRequest?
    var loggedIn: (@Sendable () -> Void)?

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.kind == rhs.kind }

    /// The network deadline cannot wait for the UI's asynchronous notifications.
    @_spi(PrivateRoute) public static func remoteScreen(
        port: LoopbackPort, ending: EndRecord, approvalWait: @escaping @Sendable (Bool) -> Void
    ) -> Self {
        Self(kind: .remoteScreen(port), approvalWait: approvalWait, ending: ending)
    }

    public static let session = Self(kind: .session)
    public static let files = Self(kind: .files)
    public static func remoteScreen(port: LoopbackPort) -> Self { Self(kind: .remoteScreen(port)) }
    static let seed = Self(kind: .seed)

    var forwardPort: UInt16 {
        if case .remoteScreen(let port) = kind { port.number } else { 0 }
    }
}

/// The trusted keys, in the order in which the login should ask for them. It accepts nothing.
public struct HostAlgorithms: Sendable, Equatable, Redacted {
    let keys: [HostKeyBlob]

    init(preferring keys: some Collection<HostKeyBlob>) {
        // The same order every time. Without a trusted key, the transport's default stands.
        let types = ["ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521", "ssh-rsa"]
        self.keys = keys.sorted {
            let left = types.firstIndex(of: $0.algorithm) ?? types.count
            let right = types.firstIndex(of: $1.algorithm) ?? types.count
            return left == right ? $0.bytes.lexicographicallyPrecedes($1.bytes) : left < right
        }
    }
}

/// Names, users, addresses, URLs and keys never reach a log through a description.
public protocol Redacted: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}

extension Redacted {
    public var description: String { "<private>" }
    public var debugDescription: String { "<private>" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
