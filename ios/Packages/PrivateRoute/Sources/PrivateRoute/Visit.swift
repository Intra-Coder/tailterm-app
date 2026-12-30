@_spi(PrivateRoute) import Access
import Foundation
import Machines
import Synchronization

public struct RemotePort: Sendable, Equatable {
    public static let standard = RemotePort("5900")!
    let port: LoopbackPort
    public var number: UInt16 { port.number }

    public init?(_ text: String) {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = UInt16(digits), let port = LoopbackPort(value) else { return nil }
        self.port = port
    }
}

/// Identity is by reference. A retry has a fresh attempt, even at the same port.
public final class RouteAttempt: Sendable, Redacted {
    public let machine: Machine
    public let port: RemotePort
    public enum Approval: Sendable { case inactive, pending, interrupted }
    private let approvalState = Mutex(Approval.inactive)

    /// Read at background entry. An interrupted Approval qualifies only a dropped login.
    public var approval: Approval { approvalState.withLock { $0 } }

    func setApproval(_ value: Approval) {
        approvalState.withLock { $0 = value }
    }

    private let used = Mutex(false)

    public init(_ machine: Machine, port: RemotePort = .standard) {
        self.machine = machine
        self.port = port
    }

    func begin() -> Bool {
        used.withLock { used in
            defer { used = true }
            return !used
        }
    }
}

public enum RouteError: Error, Equatable {
    case access(AccessError)
    case forwardingDenied, portRefused, targetConnectFailed, unsupported
    case timeout, alreadyUsed

    init(_ error: ForwardError) {
        switch error {
        case .access(let cause): self = .access(cause)
        case .forwardingDenied: self = .forwardingDenied
        case .portRefused: self = .portRefused
        case .targetConnectFailed: self = .targetConnectFailed
        case .unsupported: self = .unsupported
        }
    }

    init(_ cause: EndRecord.Cause) {
        switch cause {
        case .access(let error): self = .access(error)
        case .forward(let error): self = .init(error)
        case .deadline: self = .timeout
        case .closed: self = .access(.cancelled)
        }
    }

    public var canRetry: Bool {
        switch self {
        case .access(.cancelled), .timeout, .portRefused, .targetConnectFailed,
             .access(.vpnOff), .access(.unreachable), .access(.dropped),
             .access(.approvalDenied), .access(.approvalExpired): true
        default: false
        }
    }
}
