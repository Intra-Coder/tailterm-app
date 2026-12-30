protocol HandshakeClock: Sendable {
    var now: Duration { get }
    func schedule(at deadline: Duration, _ action: @escaping @Sendable () async -> Void) -> @Sendable () -> Void
}

struct MonotonicClock: HandshakeClock {
    private let origin = ContinuousClock.now
    var now: Duration { origin.duration(to: .now) }

    func schedule(at deadline: Duration, _ action: @escaping @Sendable () async -> Void) -> @Sendable () -> Void {
        let task = Task {
            do {
                try await Task.sleep(until: origin.advanced(by: deadline), clock: .continuous)
                await action()
            } catch { return }
        }
        return { task.cancel() }
    }
}
