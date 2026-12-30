import Foundation
import Synchronization

/// What may end a login under way or an open connection. Publications and damage are not here:
/// the next check of the trust finds them, and an open connection outlives them.
public enum TrustEvent: Sendable {
    /// Every attempt that began before is stale.
    case reset
    /// The owner removed the Machine.
    case removed(MachineID)
    /// The owner confirmed another identity. These are now all the keys of the Machine.
    case replaced(MachineID, confirmed: Set<HostKeyBlob>)
}

extension TrustEvent: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "<private>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension TrustStore {
    /// Every event from this call on, in order, each one after its change took effect.
    public func events() -> AsyncStream<TrustEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<TrustEvent>.makeStream()
        eventObservers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribeEvents(id) } }
        return stream
    }

    private func unsubscribeEvents(_ id: UUID) { eventObservers[id] = nil }

    /// Calls `record` with every event from this call on, in order, after its change took effect and
    /// before the operation that caused it returns.
    ///
    /// It runs inside the store, so it only records what it is told. It must not wait, call the
    /// store or do any I/O; whatever follows from the event belongs in a task of its own. The store
    /// keeps `record`, and the observation keeps the store, until `cancel`.
    public nonisolated func observe(_ record: @escaping @Sendable (TrustEvent) -> Void) -> TrustObservation {
        TrustObservation(self, record)
    }

    func emit(_ event: TrustEvent) {
        TrustObservation.tell(self, event)
        for observer in eventObservers.values { observer.yield(event) }
    }
}

/// Who asked to hear of events at once. Leaving needs no turn of the store, so it takes effect
/// immediately, from any thread. Again is harmless.
public final class TrustObservation: Sendable {
    private struct Entry {
        let id: Int
        // Holding the store keeps its address from naming another one.
        let store: TrustStore
        let record: @Sendable (TrustEvent) -> Void
    }
    private struct Entries {
        var next = 0
        var all: [Entry] = []
    }
    private static let entries = Mutex(Entries())

    private let id: Int

    fileprivate init(_ store: TrustStore, _ record: @escaping @Sendable (TrustEvent) -> Void) {
        id = Self.entries.withLock { entries in
            entries.next += 1
            entries.all.append(Entry(id: entries.next, store: store, record: record))
            return entries.next
        }
    }

    public func cancel() {
        // Whatever it held goes away outside the lock.
        _ = Self.entries.withLock { entries in
            entries.all.firstIndex { $0.id == id }.map { entries.all.remove(at: $0) }
        }
    }

    /// Nothing is called under the lock, so an observer may leave from inside its own call, and take
    /// others with it: who left before its turn is not called.
    fileprivate static func tell(_ store: TrustStore, _ event: TrustEvent) {
        for entry in entries.withLock({ $0.all }) where entry.store === store {
            guard entries.withLock({ $0.all.contains { $0.id == entry.id } }) else { continue }
            entry.record(event)
        }
    }

    static func count(for store: TrustStore) -> Int { entries.withLock { $0.all.count { $0.store === store } } }
}
