import Foundation

enum PreparationState: Equatable, Sendable {
    enum Reason: Sendable { case space, other }
    case waiting, unavailable(Reason), ready
}

/// A lock notification never replaces a scene's last visible state.
@MainActor
final class ProtectedStartup<Value> {
    private(set) var value: Value?
    private(set) var state = PreparationState.waiting
    private var observers: [UUID: AsyncStream<PreparationState>.Continuation] = [:]

    func states() -> AsyncStream<PreparationState> {
        let id = UUID()
        let (stream, observer) = AsyncStream<PreparationState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observers[id] = observer
        observer.onTermination = { [weak self] _ in Task { @MainActor in self?.observers[id] = nil } }
        observer.yield(state)
        return stream
    }

    func prepare(active: Bool, unlocked: () -> Bool, make: () throws -> Value) {
        guard value == nil, active, unlocked() else { return }
        let next: PreparationState
        do {
            value = try make()
            next = .ready
        } catch {
            guard unlocked() else { return }
            let cause = error as NSError
            let full = (cause.domain == NSCocoaErrorDomain && cause.code == CocoaError.fileWriteOutOfSpace.rawValue)
                || (cause.domain == NSPOSIXErrorDomain && cause.code == Int(ENOSPC))
            next = .unavailable(full ? .space : .other)
        }
        guard next != state else { return }
        state = next
        for observer in observers.values { observer.yield(next) }
    }
}
