import Dispatch
import Synchronization

/// One value, once, for any number of waiters.
final class Promise<Value: Sendable>: Sendable {
    private struct State {
        var value: Value?
        var waiters: [Int: CheckedContinuation<Value?, Never>] = [:]
        var next = 0
    }
    private let state = Mutex(State())

    /// False if there was already a value.
    @discardableResult
    func resolve(_ value: Value) -> Bool {
        let waiters = state.withLock { state -> [CheckedContinuation<Value?, Never>]? in
            guard state.value == nil else { return nil }
            state.value = value
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        for waiter in waiters ?? [] { waiter.resume(returning: value) }
        return waiters != nil
    }

    var current: Value? { state.withLock { $0.value } }

    /// Not interrupted by cancellation.
    func wait() async -> Value {
        // Only a waiter that can leave is ever resumed without a value.
        await withCheckedContinuation { join($0) }!
    }

    /// nil if the waiting task is cancelled first. The others keep waiting.
    func value() async -> Value? {
        let id = state.withLock { state in
            state.next += 1
            return state.next
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                join(continuation, as: id)
                if Task.isCancelled { leave(id) }
            }
        } onCancel: { leave(id) }
    }

    private func join(_ continuation: CheckedContinuation<Value?, Never>, as id: Int? = nil) {
        let value = state.withLock { state -> Value? in
            if state.value == nil {
                state.next += 1
                state.waiters[id ?? state.next] = continuation
            }
            return state.value
        }
        if let value { continuation.resume(returning: value) }
    }

    private func leave(_ id: Int) {
        state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(returning: nil)
    }
}

#if DEBUG
// Test synchronization only. No handle or payload of the transport crosses this hook.
enum Submission {
    @TaskLocal static var beforeHandOver: (@Sendable () async -> Void)?
    @TaskLocal static var queued: (@Sendable (DispatchQueue) -> Void)?
}
#endif

/// Runs a call that blocks its thread. A new serial queue gets a thread outside the cooperative
/// pool even when many others are blocked.
func blocking<Value: Sendable>(
    on queue: DispatchQueue = DispatchQueue(label: "tailterm.ssh"), _ work: @escaping @Sendable () -> Value
) async -> Value {
    await withCheckedContinuation { continuation in
        queue.async { continuation.resume(returning: work()) }
        #if DEBUG
        Submission.queued?(queue)
        #endif
    }
}

/// Waits for work that may ignore cancellation, such as a person or a resolver. nil as soon as the
/// caller is cancelled. A value that comes later goes to `discard`.
func abandonable<Value: Sendable>(
    discard: @escaping @Sendable (Value) -> Void = { _ in }, _ work: @escaping @Sendable () async -> Value
) async -> Value? {
    let result = Promise<Value?>()
    let task = Task {
        let value = await work()
        if !result.resolve(value) { discard(value) }
    }
    return await withTaskCancellationHandler { await result.wait() } onCancel: {
        result.resolve(nil)
        task.cancel()
    }
}
