import Foundation
import Synchronization

/// One lock for registration, removal and the final recovery check and swap.
/// No synchronous evidence provider may call back into this ledger.
package final class MachineRegistrations: Sendable {
    enum Damage: Equatable {
        case unreadable(Data), bytes(Data), missingFile, missingFolder(trust: Bool, manual: Bool, drafts: Bool)
    }
    enum Reading {
        case valid(Ledger), damaged(Damage)
        var damage: Damage? {
            if case .damaged(let reason) = self { reason } else { nil }
        }
    }

    /// How many times each name passed to another machine, or lost the one it had, in this process.
    private struct Turns {
        var all = 0
        var own: [MachineID: Int] = [:]
    }
    private let turns = Mutex(Turns())
    private let file: Mutex<any MachineStore<Data>>
    private let traces: @Sendable () throws -> Damage?

    package init(store: any MachineStore<Data>) {
        unlocked = { false }
        file = Mutex(store)
        traces = { nil }
    }

    package init(directory: URL?, storage: any TrustStorage, manual: any MachineStore<[String]>,
         unlocked: @escaping @Sendable () -> Bool = { false },
         beforeSync: @escaping @Sendable () throws -> Void = {}, hasDrafts: @escaping @Sendable () throws -> Bool) {
        self.unlocked = unlocked
        file = Mutex(RegistrationFolder(directory: directory, protection: storage as? any RegistrationProtection, beforeSync: beforeSync))
        traces = {
            let trust: Bool
            do { trust = try storage.read().hasTrace }
            catch TrustError.orphanKey { throw TrustError.orphanKey }
            catch { throw TrustReadFailure() }
            let manualRead: Bool?
            do { manualRead = try !(manual.load() ?? []).isEmpty }
            catch is ManualDamage { manualRead = true }
            catch { manualRead = nil }
            let draftRead = try? hasDrafts()
            guard let manual = manualRead, let drafts = draftRead else {
                return .unreadable(Data([1, manualRead.map { $0 ? 1 : 0 } ?? 2, draftRead.map { $0 ? 1 : 0 } ?? 2]))
            }
            guard trust || manual || drafts else { return nil }
            return .missingFolder(trust: trust, manual: manual, drafts: drafts)
        }
    }

    private struct TrustReadFailure: Error {}
    private struct Observations {
        var opened = false
        var first: Data?
        var confirmed: Data?
    }
    private let observations = Mutex(Observations())
    private let unlocked: @Sendable () -> Bool

    /// A retry must come from an explicit later action or the first inspection
    /// after reopening. Polling, the confirmation and the commit cannot escalate.
    private func inspect(_ store: any MachineStore<Data>, retry: Bool) throws(TrustError) -> Reading {
        let before = unlocked()
        let result: Reading
        do {
            if let bytes = try store.load() {
                if let folder = store as? RegistrationFolder {
                    if let clear = try folder.open(bytes), case .valid(let ledger) = decode(clear) {
                        result = .valid(ledger)
                    } else { result = .damaged(.bytes(bytes)) }
                } else { result = decode(bytes) }
            }
            else if let damage = try traces() { result = .damaged(damage) }
            else { result = .valid(Ledger()) }
        } catch is RegistrationFolder.MissingFile { result = .damaged(.missingFile) }
        catch is RegistrationFolder.KeyUnavailable {
            // The file itself was read. A busy Keychain must break the
            // sequence of failures, including on the next cold opening.
            observations.withLock { $0 = Observations(opened: true) }
            if before && unlocked() { try? (store as? RegistrationFolder)?.remember(nil) }
            throw .unavailableNow
        }
        catch TrustError.orphanKey { throw .orphanKey }
        catch TrustError.published { throw .published }
        catch is TrustReadFailure { throw .unavailableNow }
        catch {
            let folder = store as? RegistrationFolder
            result = .damaged(.unreadable(folder?.identity() ?? Data([0])))
        }
        let after = unlocked()
        let folder = store as? RegistrationFolder
        return try observations.withLock { state throws(TrustError) in
            let opening = !state.opened
            state.opened = true
            if opening && before && after { state.first = try? folder?.previousFailure() }
            guard case .damaged(.unreadable(let identity)) = result, before && after else {
                if before && after {
                    do { try folder?.remember(nil) }
                    catch { throw .unavailableNow }
                }
                state.first = nil
                state.confirmed = nil
                if case .damaged(.unreadable) = result { throw .unavailableNow }
                return result
            }
            if state.first != identity {
                state.first = identity
                state.confirmed = nil
                try? folder?.remember(identity)
            } else if retry || opening { state.confirmed = identity }
            guard state.confirmed == identity else { throw .unavailableNow }
            return result
        }
    }

    private func decode(_ data: Data) -> Reading {
        guard let ledger = try? JSONDecoder().decode(Ledger.self, from: data), ledger.valid else {
            return .damaged(.bytes(data))
        }
        return .valid(ledger)
    }

    func locked<Result: Sendable>(
        retry: Bool = false, _ body: (Reading, any MachineStore<Data>) throws(TrustError) -> Result
    ) throws(TrustError) -> Result {
        try file.withLock { file throws(TrustError) in
            try body(inspect(file, retry: retry), file)
        }
    }

    private func transaction<Result: Sendable>(
        _ change: (inout Ledger) throws(TrustError) -> Result
    ) throws(TrustError) -> Result {
        try locked { (reading, file) throws(TrustError) in
            guard case .valid(var ledger) = reading else { throw .corrupt }
            let original = ledger
            let result = try change(&ledger)
            if ledger != original {
                do { try file.save(JSONEncoder().encode(ledger)) }
                catch DurableFile.Failure.published { throw .published }
                catch { throw .writeFailed }
            }
            return result
        }
    }

    func read() throws(TrustError) -> Ledger { try transaction { $0 } }

    package func lookup(_ id: MachineID) throws(TrustError) -> MachineEpoch? {
        try read().epoch(of: id)
    }

    /// What was read for this name so far no longer describes it. Told before the write: a refusal
    /// too many is only asked again.
    func turn(_ id: MachineID?) { turns.withLock { if let id { $0.own[id, default: 0] += 1 } else { $0.all += 1 } } }

    /// A damaged ledger has no epochs, and still knows what changed since.
    func marks(_ ids: [MachineID]) throws(StorageFailure) -> [MachineID: IdentityMark] {
        let ledger: Ledger?
        do { ledger = try read() }
        catch .corrupt { ledger = nil }
        catch { throw .load }
        let turns = turns.withLock { $0 }
        return Dictionary(ids.map { id in
            (id, IdentityMark(epoch: ledger?.epoch(of: id), all: turns.all, own: turns.own[id] ?? 0))
        }) { first, _ in first }
    }

    /// Taken out by Remover and not added or reported again since. A ledger that cannot be read does not say so.
    func hasRemoved(_ id: MachineID) -> Bool {
        guard let ledger = try? read() else { return false }
        return ledger.removed.contains(id.name) && ledger.machines[id.name] == nil
    }

    func mark(of id: MachineID) throws(StorageFailure) -> IdentityMark { try marks([id])[id]! }

    func register(_ ids: [MachineID]) throws(TrustError) {
        try transaction { $0.register(ids) }
    }

    /// One write per answer, before the trust: the epochs and which Machines a query named. Of the
    /// nodes, only what takes evidence away. A new one waits for the key that it came with: see `accepted`.
    func record(_ answer: DiscoveryCandidate, witnesses: [MachineID: NodeWitness]) throws(TrustError) {
        try transaction { ledger in
            ledger.register(answer.machines.map(\.id) + witnesses.keys)
            for id in answer.reported { ledger.machines[id.name]?.reported = true }
            for (id, node) in witnesses where ledger.machines[id.name]?.node != nil { ledger.machines[id.name]?.saw(node) }
        }
    }

    /// The last half of a confirmed replacement. Does nothing when it was already done.
    func advance(_ id: MachineID, by change: Succession) throws(TrustError) {
        try transaction { ledger in
            guard let old = ledger.machines[id.name], old.epoch == change.from else { return }
            turn(id)
            ledger.machines[id.name] = Ledger.Entry(epoch: change.to, node: change.node, reported: old.reported)
        }
    }

    func remove(_ attempt: TrustAttempt) throws(TrustError) {
        try transaction { ledger throws(TrustError) in
            guard ledger.epoch(of: attempt.machine) == attempt.epoch else { throw .stale }
            turn(attempt.machine)
            ledger.machines[attempt.machine.name] = nil
        }
    }

    /// From here on a key of this name needs a touch or an established Seed.
    func mark(_ id: MachineID) throws(TrustError) {
        try transaction { ledger in
            ledger.removed.insert(id.name)
            ledger.removals = (ledger.removals ?? [:]).merging([id.name: UUID()]) { _, new in new }
            ledger.forgetNodes([id.name])
        }
    }

    /// Everything the ledger knew goes, except that mark.
    func forget(_ id: MachineID) throws(TrustError) {
        turn(id)
        try transaction { ledger in ledger.machines[id.name] = nil }
    }

    /// A person or an established Seed accepted a key again. Until this is written the mark only
    /// asks once more than needed, and without its node a later key is another machine, so a failure
    /// here never undoes what was accepted.
    func accepted(_ ids: Set<MachineID>, witnesses: [MachineID: NodeWitness] = [:]) {
        try? transaction { ledger in
            ledger.removed.subtract(ids.map(\.name))
            for (id, node) in witnesses { ledger.machines[id.name]?.saw(node) }
        }
    }
}
