import Drafts
import Foundation
import Machines
import Synchronization

/// For disk work that belongs to no store. It holds its own thread, and none of those that the tasks share.
actor DiskDesk {
    private let queue = DiskQueue("tailterm.storage")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    func run<Value: Sendable>(_ work: @Sendable () throws -> Value) rethrows -> Value { try work() }
}

/// Order of exclusion: current actor, registry, installation. No lock is held
/// across suspension. Reopening joins the writer before touching its folder.
final class DraftOwners: Sendable {
    static let shared = DraftOwners()
    private struct Entry {
        let installation: UUID
        weak var store: DraftStore?
    }

    private let writers = Mutex<[String: Entry]>([:])
    private typealias Observer = AsyncStream<UUID>.Continuation
    private let observers = Mutex<[String: [UUID: Observer]]>([:])

    func changes(directory: URL) -> AsyncStream<UUID> {
        let key = directory.standardizedFileURL.path
        let id = UUID()
        let (stream, observer) = AsyncStream<UUID>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observers.withLock { $0[key, default: [:]][id] = observer }
        observer.onTermination = { [weak self] _ in self?.observers.withLock { $0[key]?[id] = nil } }
        return stream
    }

    func open(directory: URL, installation: @autoclosure () throws -> UUID,
              make: (UUID) throws -> DraftStore) throws -> DraftStore {
        let key = directory.standardizedFileURL.path
        var replaced: UUID?
        let store = try writers.withLock { entries in
            let id = try installation()
            if let entry = entries[key], entry.installation == id, let active = entry.store {
                return active
            }
            let store = try make(id)
            // Opening may finish a separation that stopped in the middle.
            if let entry = entries[key], entry.installation != id { replaced = id }
            entries[key] = Entry(installation: id, store: store)
            return store
        }
        if let replaced { tell(replaced, key) }
        return store
    }

    private func tell(_ id: UUID, _ key: String) {
        let listeners = observers.withLock { $0[key] ?? [:] }
        for listener in listeners.values { listener.yield(id) }
    }

    /// The change runs in the writer. `spare` has a thread of its own for when there is none.
    func separate(directory: URL, spare: DiskDesk = DiskDesk(), change: @Sendable () throws -> UUID) async throws {
        let key = directory.standardizedFileURL.path
        let writer = await spare.run { writers.withLock { $0[key]?.store } }
        let id = try await commit(writer, on: writer ?? spare, key: key, change: change)
        tell(id, key)
    }

    private func commit(_ writer: DraftStore?, on queue: isolated any Actor, key: String,
                        change: @Sendable () throws -> UUID) throws -> UUID {
        try writers.withLock { entries in
            guard entries[key]?.store === writer else { throw DraftError.stale }
            let id = try change()
            entries[key] = nil
            return id
        }
    }
}

extension DraftStore {
    /// An editor carries its unsaved text and any uncertainty it already
    /// knows about. Never overwrite another scene's newly attached draft.
    func resumeAfterSeparation(_ scope: DraftScope, path: Data, edit: Edit,
                               knownUncertain: Bool) throws -> (generation: DraftGeneration, saveBlocked: Bool) {
        // Opening takes the draft from the window that has it. Look first.
        guard try !hasDraft(scope, path: path) else { throw DraftError.stale }
        let visit = try load(scope, path: path)
        guard visit.draft == nil else { throw DraftError.stale }
        try store(edit, generation: visit.generation)
        return (visit.generation, knownUncertain)
    }
}
