import Directory
import Foundation
import Synchronization

public protocol SearchWindow: Sendable {
    var scene: UUID { get }
}

public struct SearchContext: Sendable, Equatable {
    public enum Origin: Sendable { case automatic, touch }
    public let id: UUID
    public let origin: Origin
    public let scene: UUID?
    public let seeds: [String]
    public let initial: String?
}

public enum SearchWait: Sendable, Equatable {
    case deferred
    case asking(String, UUID)
    case approval(String, UUID)
}

public enum SearchFailure: Error, Equatable {
    case unresolved, resolutionFailed, outsideTailnet, noAnswer, vpnOff
    case interrupted, seedsChanged, confirmedWithoutList, cancelled
    case approvalDenied, approvalExpired, approvalDropped
    case policyDenied, loginRefused, unknownLoginUser, missingLoginUser, unreadableKey
    case unanswered, trust(TrustError)
}

public struct SearchStop: Sendable, Equatable {
    public let context: SearchContext
    public let waitingAtEnd: SearchWait?
    public let name: String
    public let reason: SearchFailure
    public let next: String?
}

// Written synchronously at delivery, before the window can queue its work.
final class SearchProgress: Sendable {
    struct State {
        var wait: SearchWait?
        var delivered = false
        var approvalRequested = false
        // The last cancellation check and the decision to start writing are one turn.
        var writing = false
        var seedsChanged = false
        var confirmed = false
        var resolution: SearchFailure?
        var current: String?
        var cancelled = false
    }
    let state = Mutex(State())
    let changed: @Sendable () -> Void
    init(changed: @escaping @Sendable () -> Void) { self.changed = changed }
    var value: State { state.withLock { $0 } }
}

public struct SeedRequest: Sendable {
    public let seed: Seed
    public var name: String { seed.name }
    public var loginUser: String { seed.loginUser }
    public let context: SearchContext
    public let window: (any SearchWindow)?
    let progress: SearchProgress

    public var resolution: SearchFailure? {
        get { progress.value.resolution }
        nonmutating set { progress.state.withLock { if $0.current == name { $0.resolution = newValue } } }
    }

    public var retry: Bool { context.origin == .touch && !progress.value.delivered }

    public func deliverQuestion() -> Bool {
        guard let scene = context.scene else { return false }
        let accepted = progress.state.withLock { state in
            guard !state.cancelled, state.current == name, !state.delivered else { return false }
            state.delivered = true
            state.wait = .asking(name, scene)
            return true
        }
        progress.changed()
        return accepted
    }

    public func requestApproval() -> Bool {
        guard let scene = context.scene else { return false }
        let accepted = progress.state.withLock { state in
            guard !state.cancelled, state.current == name, !state.approvalRequested else { return false }
            state.approvalRequested = true
            state.wait = .approval(name, scene)
            return true
        }
        progress.changed()
        return accepted
    }

    func beginConfirmation() throws(TrustError) {
        try progress.state.withLock { state throws(TrustError) in
            guard !state.cancelled, state.current == name else { throw .cancelled }
            state.writing = true
        }
    }

    public func answered(confirmed: Bool = false) {
        progress.state.withLock {
            $0.wait = nil
            $0.writing = false
            $0.confirmed = $0.confirmed || confirmed
        }
        progress.changed()
    }

    public var confirmed: Bool { progress.value.confirmed }
    public var waiting: SearchWait? { progress.value.wait }
}
