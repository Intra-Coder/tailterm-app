import Synchronization

/// One suspended reader. Waking it is synchronous, so once `cancel()` returns the
/// Session already sees that reader as gone.
final class Waiter: Sendable {
    private let state = Mutex<(fired: Bool, continuation: CheckedContinuation<Void, Never>?)>((false, nil))
    var fired: Bool { state.withLock { $0.fired } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state in
                if !state.fired { state.continuation = continuation }
                return state.fired
            }
            if ready { continuation.resume() }
        }
    }

    func wake() {
        let waiting = state.withLock { state in
            let waiting = state.continuation
            state = (true, nil)
            return waiting
        }
        waiting?.resume()
    }
}
