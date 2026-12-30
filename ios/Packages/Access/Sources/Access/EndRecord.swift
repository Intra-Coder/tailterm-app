import Synchronization

/// The one place that says why an attempt ended: its login, its link and the route over it write
/// here, from the tap to the end of the connection. The first failure recorded stays, whoever
/// reports it. There is one exception: another host key replaces any other cause, for as long as
/// the connection is still closing. Recording never waits or calls application code.
@_spi(PrivateRoute) public final class EndRecord: Sendable {
    public enum Cause: Sendable, Equatable {
        case access(AccessError)
        /// The channel of the visit was refused.
        case forward(ForwardError)
        /// The limit of the whole visit, which only the route knows.
        case deadline
        /// The owner let go of an open link.
        case closed

        var isMismatch: Bool {
            if case .access(.hostKeyMismatch) = self { true } else { false }
        }

        /// What the operations of the link say.
        var accessError: AccessError {
            switch self {
            case .access(let error): error
            case .forward, .deadline, .closed: .cancelled
            }
        }
    }

    private struct Limit {
        let end: Duration
        let now: @Sendable () -> Duration
        let cause: @Sendable () -> Cause
    }

    private struct State {
        var cause: Cause?
        var limit: Limit?

        mutating func record(_ new: Cause) {
            if let cause {
                if new.isMismatch && !cause.isMismatch { self.cause = new }
            } else if !new.isMismatch, let limit, limit.now() >= limit.end {
                // The time ran out before this. Only its alarm is late.
                cause = limit.cause()
            } else {
                cause = new
            }
        }
    }

    private let state = Mutex(State())
    private let news = AsyncStream<Cause>.makeStream(bufferingPolicy: .bufferingNewest(2))

    public init() {}

    /// The route has one consumer. The record is already updated when it wakes.
    public var changes: AsyncStream<Cause> { news.stream }

    deinit { news.continuation.finish() }

    public var cause: Cause? { state.withLock { $0.cause } }

    /// Returns the cause that stands.
    @discardableResult
    public func record(_ cause: Cause) -> Cause {
        state.withLock { state in
            store(cause, in: &state)
            return state.cause!
        }
    }

    /// The cause that stands, counting a limit that ran out and whose alarm is late.
    public func check() -> Cause? {
        state.withLock { state in
            if let limit = state.limit, limit.now() >= limit.end { store(limit.cause(), in: &state) }
            return state.cause
        }
    }

    private func store(_ cause: Cause, in state: inout State) {
        let previous = state.cause
        state.record(cause)
        if let standing = state.cause, standing != previous { news.continuation.yield(standing) }
    }

    /// Replaces the limit under way. `now` and `cause` must not come back to this record.
    public func setLimit(_ end: Duration, now: @escaping @Sendable () -> Duration, cause: @escaping @Sendable () -> Cause) {
        state.withLock { $0.limit = Limit(end: end, now: now, cause: cause) }
    }

    public func clearLimit() { state.withLock { $0.limit = nil } }
}
