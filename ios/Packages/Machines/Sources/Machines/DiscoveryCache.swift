import Foundation
import Synchronization

public protocol MachineCacheStorage: MachineStore<MachineCache> {
    func remove() throws
}

/// The list and the trust actor share this lock. The generation guards both
/// the on-disk write and rows retained in memory after a failed cache write.
final class DiscoveryCache: Sendable {
    private let generation = Mutex(UUID())
    private let storage: (any MachineCacheStorage)?

    init(_ storage: (any MachineCacheStorage)?) { self.storage = storage }

    var revision: UUID { generation.withLock { $0 } }

    func read(_ revision: UUID) -> MachineCache? {
        generation.withLock { $0 == revision ? try? storage?.load() : nil }
    }

    func save(_ answer: MachineCache, revision: UUID) -> Bool {
        generation.withLock {
            guard $0 == revision else { return false }
            try? storage?.save(answer)
            return true
        }
    }

    func clear() throws {
        try generation.withLock {
            try storage?.remove()
            $0 = UUID()
        }
    }
}
