import Foundation
import Synchronization

/// The preferences of the list, and the end of a replacement that the trust record already holds:
/// the Options start over, then the epoch changes. Interrupted at any point, it is finished before
/// anybody reads an epoch or the Options, so a person sees everything as before or as after.
final class Settlement: Sendable {
    struct Preferences: Sendable {
        let recent: any MachineStore<[RecentMachine]>
        let options: any MachineStore<[MachineID: MachineOptions]>
        let seeds: any MachineStore<[String]>
    }

    private struct State {
        var preferences: Preferences?
        var seedRevision = UUID()
        /// Whether the record may hold a replacement still to finish.
        var open = true
        /// Whether the record is being written with one right now. Whoever reads meanwhile still sees
        /// the old record, and that does not say that nothing is left to finish.
        var writing = false
    }

    private let state = Mutex(State())
    private let storage: any TrustStorage
    private let registrations: MachineRegistrations

    init(storage: any TrustStorage, registrations: MachineRegistrations) {
        self.storage = storage
        self.registrations = registrations
    }

    func attach(_ preferences: Preferences) { state.withLock { $0.preferences = preferences } }

    var isOpen: Bool { state.withLock { $0.open } }

    /// The record gains a replacement in `write`, which this never holds back: another window reads
    /// everything as before until it is there.
    func replacing(_ write: () throws(TrustError) -> Void) throws(TrustError) {
        state.withLock { $0.open = true; $0.writing = true }
        defer { state.withLock { $0.writing = false } }
        try write()
    }

    /// nil when a damaged record cannot say. Its reset ends the question.
    private func recorded() throws(TrustError) -> [MachineID: Succession]? {
        let container: TrustContainer
        do { container = try storage.read() } catch { throw .unavailableNow }
        return switch container.state {
        case .present(let record): record.successions
        case .absent: [:]
        case .corrupt, .unavailableNow: nil
        }
    }

    private func finish(_ state: inout State, epochs: Bool = true) throws(TrustError) {
        guard state.open else { return }
        guard let changes = try recorded() else { return }
        if !changes.isEmpty {
            // A record that is visible and not yet durable could still come back as it was.
            do { try storage.synchronize() } catch { throw .unavailableNow }
            let ledger = epochs ? try registrations.read() : nil
            let waiting = changes.filter { ledger == nil || ledger?.machines[$0.key.name]?.epoch == $0.value.from }
            if !waiting.isEmpty {
                guard let store = state.preferences?.options else { throw .unavailableNow }
                do {
                    if var options = try store.load(), waiting.keys.contains(where: { options[$0] != nil }) {
                        for id in waiting.keys { options[id] = nil }
                        try store.save(options)
                    }
                } catch { throw .unavailableNow }
                if epochs { for (id, change) in waiting { try registrations.advance(id, by: change) } }
            }
        }
        if epochs && !state.writing { state.open = false }
    }

    func finish() throws(TrustError) {
        try state.withLock { state throws(TrustError) in try finish(&state) }
    }

    /// The epochs are about to be replaced as a whole.
    func finishOptions() throws(TrustError) {
        try state.withLock { state throws(TrustError) in try finish(&state, epochs: false) }
    }

    /// The Options and the epochs, read and written without a replacement in between.
    func with<Result: Sendable>(
        _ body: (Preferences) throws(StorageFailure) -> Result
    ) throws(StorageFailure) -> Result {
        try state.withLock { state throws(StorageFailure) in
            do { try finish(&state) } catch { throw .load }
            guard let preferences = state.preferences else { throw .load }
            return try body(preferences)
        }
    }

    var seedRevision: UUID { state.withLock { $0.seedRevision } }

    var hasSeedStore: Bool { state.withLock { $0.preferences != nil } }

    func containsSeed(_ name: String) -> Bool {
        state.withLock { state in
            guard let preferences = state.preferences else { return false }
            do { return try (preferences.seeds.read() ?? SeedDraft.defaults).contains(name) }
            catch { return false }
        }
    }

    /// Only one window at a time. The Seeds can be saved while the trust cannot be read.
    func savingSeeds(_ body: () throws(StorageFailure) -> Void) throws(StorageFailure) {
        try state.withLock { state throws(StorageFailure) in
            try body()
            state.seedRevision = UUID()
        }
    }

    /// For what also leaves the trust and the epochs, without another window in between. `body` must
    /// not ask this again: it already runs inside.
    func exclusively(_ body: (Preferences) throws -> Void) throws {
        try state.withLock { state in
            try finish(&state)
            guard let preferences = state.preferences else { throw TrustError.unavailableNow }
            try body(preferences)
        }
    }
}
