@testable import Access
import Synchronization

public final class TestNetworkClock: Sendable {
    public init() {}

    private struct State {
        var now = Duration.zero
        var sleeping: [Int: (until: Duration, wake: Promise<Bool>)] = [:]
        var next = 0
    }
    private let state = Mutex(State())

    public var access: AccessClock {
        AccessClock(now: { self.state.withLock { $0.now } }, sleep: { try await self.sleep($0) })
    }
    /// How much each sleeper still has to wait.
    public var waits: [Duration] { state.withLock { state in state.sleeping.values.map { $0.until - state.now }.sorted() } }

    public func advance(_ duration: Duration, wakeSleepers: Bool = true) {
        let due = state.withLock { state in
            state.now += duration
            guard wakeSleepers else { return [Promise<Bool>]() }
            let due = state.sleeping.filter { $0.value.until <= state.now }
            for id in due.keys { state.sleeping[id] = nil }
            return due.values.map(\.wake)
        }
        for wake in due { wake.resolve(true) }
    }

    private func sleep(_ duration: Duration) async throws {
        let wake = Promise<Bool>()
        let id = state.withLock { state in
            state.next += 1
            state.sleeping[state.next] = (state.now + duration, wake)
            return state.next
        }
        guard await wake.value() != nil else {
            state.withLock { $0.sleeping[id] = nil }
            throw CancellationError()
        }
    }
}
