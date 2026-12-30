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
    public enum Approval: Sendable { case none, pending, accepted }

    private struct State {
        var record: EndRecord?
        var approval = Approval.none
        var probe: (@Sendable () async throws(AccessError) -> Void)?
    }
    private let state = Mutex(State())

    public init(_ machine: Machine, port: RemotePort = .standard) {
        self.machine = machine
        self.port = port
    }

    /// A snapshot of local facts, available even while SSH is closing.
    public var approval: Approval { state.withLock { $0.approval } }
    public var failure: RouteError? {
        guard let cause = state.withLock({ $0.record })?.cause, cause != .closed else { return nil }
        return RouteError(cause)
    }
    public var canProbe: Bool { state.withLock { $0.probe != nil } }

    /// Sends a fresh SSH inquiry. No network request is made by the snapshot getters.
    public func probe() async throws(AccessError) {
        guard let probe = state.withLock({ $0.probe }) else { throw .dropped }
        try await probe()
    }

    func begin(_ record: EndRecord) -> Bool {
        state.withLock {
            guard $0.record == nil else { return false }
            $0.record = record
            return true
        }
    }

    func approval(_ waiting: Bool) {
        state.withLock {
            if waiting, $0.approval == .none { $0.approval = .pending }
            if !waiting, $0.approval == .pending { $0.approval = .accepted }
        }
    }

    func authenticated(_ ssh: AuthenticatedLink) {
        state.withLock { $0.probe = { [weak ssh] () async throws(AccessError) in
            guard let ssh else { throw .dropped }
            try await ssh.probe()
        } }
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
        case .timeout, .portRefused, .targetConnectFailed,
             .access(.vpnOff), .access(.unreachable), .access(.dropped),
             .access(.approvalDenied), .access(.approvalExpired): true
        default: false
        }
    }
}
