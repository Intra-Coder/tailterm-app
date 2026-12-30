import Foundation
import Synchronization

/// One lock for registration, removal and the final recovery check and swap.
/// No synchronous evidence provider may call back into this ledger.
package final class MachineRegistrations: Sendable {
    typealias Ledger = [String: UUID]
    enum Damage: Equatable {
        case unreadable(Data), bytes(Data), missingFile, missingFolder(trust: Bool, manual: Bool, drafts: Bool)
    }
    enum Reading {
        case valid(Ledger), damaged(Damage)
        var damage: Damage? {
            if case .damaged(let reason) = self { reason } else { nil }
        }
    }

    private let file: Mutex<any MachineStore<Data>>
    private let traces: @Sendable () throws -> Damage?

    package init(store: any MachineStore<Data>) {
        unlocked = { false }
        file = Mutex(store)
        traces = { nil }
    }

    package init(directory: URL?, storage: any TrustStorage, manual: any MachineStore<[String]>,
         unlocked: @escaping @Sendable () -> Bool = { false }, hasDrafts: @escaping @Sendable () throws -> Bool) {
        self.unlocked = unlocked
        file = Mutex(RegistrationFolder(directory: directory, protection: storage as? any RegistrationProtection))
        traces = {
            let trust: Bool
            do { trust = try storage.read().hasTrace }
            catch TrustError.orphanKey { throw TrustError.orphanKey }
            catch { throw TrustReadFailure() }
            let manualRead = try? !(manual.load() ?? []).isEmpty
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
            else { result = .valid([:]) }
        } catch is RegistrationFolder.MissingFile { result = .damaged(.missingFile) }
        catch is RegistrationFolder.KeyUnavailable { throw .unavailableNow }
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
        guard let entries = try? JSONDecoder().decode(Ledger.self, from: data),
              Set(entries.values).count == entries.count,
              entries.keys.allSatisfy({ MachineID($0)?.name == $0 }) else {
            return .damaged(.bytes(data))
        }
        return .valid(entries)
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
            guard case .valid(var entries) = reading else { throw .corrupt }
            let original = entries
            let result = try change(&entries)
            if entries != original {
                do { try file.save(JSONEncoder().encode(entries)) }
                catch DurableFile.Failure.published { throw .published }
                catch { throw .writeFailed }
            }
            return result
        }
    }

    func epochs() throws(TrustError) -> [MachineID: MachineEpoch] {
        try transaction { entries in
            var result: [MachineID: MachineEpoch] = [:]
            for (name, uuid) in entries {
                if let id = MachineID(name) { result[id] = MachineEpoch(persistentID: uuid) }
            }
            return result
        }
    }

    package func lookup(_ id: MachineID) throws(TrustError) -> MachineEpoch? {
        try transaction { $0[id.name].map(MachineEpoch.init) }
    }

    func register(_ ids: [MachineID]) throws(TrustError) {
        try transaction { entries in
            for id in ids where entries[id.name] == nil { entries[id.name] = UUID() }
        }
    }

    func remove(_ attempt: TrustAttempt) throws(TrustError) {
        try transaction { entries throws(TrustError) in
            guard entries[attempt.machine.name] == attempt.epoch.persistentID else { throw .stale }
            entries[attempt.machine.name] = nil
        }
    }
}
