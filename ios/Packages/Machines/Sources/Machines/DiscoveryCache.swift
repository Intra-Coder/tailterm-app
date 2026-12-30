import Foundation
import Synchronization

public protocol MachineCacheStorage: MachineStore<MachineCache> {
    func remove() throws
    /// Durably prevent a subsequent process from reading the old cache.
    func invalidate() throws
}

extension MachineCacheStorage {
    public func invalidate() throws { throw StorageFailure.save }
}

public enum CacheRemovalFailure: Error { case invalidationPending }

/// The list and the trust actor share this lock. The generation guards both
/// the on-disk write and rows retained in memory after a failed cache write.
final class DiscoveryCache: Sendable {
    private struct State {
        var revision = UUID()
        /// The last answer, while the disk still has an older one.
        var unsaved: MachineCache?
    }
    private let state = Mutex(State())
    private let storage: (any MachineCacheStorage)?

    init(_ storage: (any MachineCacheStorage)?) { self.storage = storage }

    var revision: UUID { state.withLock { $0.revision } }

    func read(_ revision: UUID) -> MachineCache? {
        state.withLock { $0.revision == revision ? last($0) : nil }
    }

    private func last(_ state: State) -> MachineCache? { state.unsaved ?? (try? storage?.load()) }

    private func keep(_ answer: MachineCache, _ state: inout State) {
        state.unsaved = nil
        do { try storage?.save(answer) } catch { state.unsaved = answer }
    }

    func save(_ answer: MachineCache, revision: UUID) -> Bool {
        state.withLock {
            guard $0.revision == revision else { return false }
            keep(answer, &$0)
            return true
        }
    }

    /// Discard the search in progress and keep the last answer.
    func renew() { state.withLock { $0.revision = UUID() } }

    /// The same, without a Machine that was removed. The last answer left it out, but an older one
    /// may still be on the disk.
    func renew(without id: MachineID) throws {
        try state.withLock {
            $0.revision = UUID()
            let answer: MachineCache?
            do { answer = try $0.unsaved ?? storage?.load() }
            catch {
                // A cache that could not be read may still contain this Machine.
                try discardDiskAnswer()
                return
            }
            guard let answer else { return }
            let rows = answer.machines.filter { $0.id != id }
            guard $0.unsaved != nil || rows.count < answer.machines.count else { return }
            keep(MachineCache(machines: rows, source: answer.source, nameless: answer.nameless), &$0)
            if $0.unsaved != nil { try discardDiskAnswer() }
        }
    }

    private func discardDiskAnswer() throws {
        do { try storage?.remove() }
        catch {
            do { try storage?.invalidate() }
            catch { throw CacheRemovalFailure.invalidationPending }
        }
    }

    func clear() throws {
        try state.withLock {
            try storage?.remove()
            $0 = State()
        }
    }
}
