import Foundation

/// What the sheet that removes a Machine states, except its drafts, which Drafts counts. Showing it
/// changes nothing. If any of it is different at the last touch, nothing is erased.
public struct Removal: Sendable, Equatable {
    public enum Presence: Sendable, Equatable {
        /// Only typed here. No search ever named it.
        case neverReported
        /// The last whole answer of a confirmed Seed left it out. It may still exist.
        case omitted
        /// That answer named it without an SSH key, so nothing says who it is now. Never "left out".
        case withoutIdentity
        /// A search brought a key for it since then, or the list still shows it: it stays, and only
        /// the Manual mark can go.
        case reported
        /// No whole answer of a confirmed Seed to tell.
        case unknown
    }

    public struct SeedRole: Sendable, Equatable {
        /// Every name of this Machine in the list of Seeds, as written there.
        public let names: [String]
        /// Removing them from the Seeds would leave the list of Machines without a source.
        public let isOnlySeed: Bool
    }

    public let machine: MachineID
    public let presence: Presence
    /// The last whole answer of a confirmed Seed: who gave it and when.
    public let answer: MachineSource?
    /// It leaves the Seeds first, whether the person typed this name there or another of its names.
    public let seed: SeedRole?
    public let isManual: Bool
    /// Which of the times that this name was added by hand.
    let addition: Int
    let mark: IdentityMark
    let options: MachineOptions?
    let keys: [HostKeyBlob: TrustOrigin]?
    /// It came back or left again since, even if now everything looks the same.
    let sighting: UUID?
    /// A search brought an SSH key for it. `.reported` alone may be just a row without one.
    public let isInformed: Bool

    /// The identity that all this is about. nil when an interrupted removal already ended it.
    public var epoch: MachineEpoch? { mark.epoch }
    public var hasOptions: Bool { options != nil }
    public var hasIdentity: Bool { keys != nil }

    public var isAllowed: Bool {
        guard seed == nil else { return false }
        return switch presence {
        case .neverReported, .omitted, .withoutIdentity: true
        case .reported, .unknown: false
        }
    }

    /// A newer answer that says the same is not a change.
    public func states(_ other: Removal) -> Bool {
        machine == other.machine && presence == other.presence && seed == other.seed && isManual == other.isManual
            && addition == other.addition && mark == other.mark && options == other.options && keys == other.keys && sighting == other.sighting
    }

    /// For a removal that began: part of `other` is gone, and nothing came after it.
    public func isWhatIsLeft(of other: Removal) -> Bool { other.mark.holds(now: mark) && isPart(of: other) }

    /// Nothing here that `other` did not show. The removal itself changes whose the name is, so
    /// right after it stops the mark does not count.
    public func isPart(of other: Removal) -> Bool {
        machine == other.machine && (!isManual || other.isManual && other.addition == addition)
            && (options == nil || other.options == options) && (keys == nil || other.keys == keys)
    }
}

extension TrustSnapshot {
    /// `known`: the registrations say that some search named it.
    func presence(of id: MachineID, known: Bool) -> Removal.Presence {
        if machines.contains(where: { $0.id == id }) || confirmed?.informed.contains(id) == true { return .reported }
        guard known || cited.contains(id) || confirmed?.reported.contains(id) == true else { return .neverReported }
        guard let confirmed else { return .unknown }
        return confirmed.reported.contains(id) ? .withoutIdentity : .omitted
    }
}

extension TrustStore {
    public func removal(of id: MachineID) throws(TrustError) -> Removal {
        try settlement.finish()
        do {
            let (options, seeds) = try settlement.with { stores throws(StorageFailure) in
                try (stores.options.read()?[id], stores.seeds.read())
            }
            return try typed.change { try removal(of: id, options: options, seeds: seeds, $0) }
        } catch let error as TrustError { throw error }
        catch { throw .unavailableNow }
    }

    private func removal(of id: MachineID, options: MachineOptions?, seeds: [String]?, _ turn: TypedNames.Turn) throws -> Removal {
        let record = try read(), ledger = try registrations.read(), seeds = seeds ?? SeedDraft.defaults
        let own = seeds.filter {
            guard let seed = MachineID($0) else { return false }
            return seed == id || record.links[seed] == id || record.links[id] == seed
        }
        return try Removal(
            machine: id, presence: record.presence(of: id, known: ledger.machines[id.name]?.reported == true),
            answer: record.confirmed?.source,
            seed: own.isEmpty ? nil : Removal.SeedRole(names: own, isOnlySeed: own.count == seeds.count),
            isManual: manual.read()?.contains(id.name) == true, addition: turn.additions[id.name] ?? 0,
            mark: registrations.mark(of: id),
            options: options, keys: record.pins[id], sighting: sightings[id],
            isInformed: record.confirmed?.informed.contains(id) == true)
    }

    /// Before the answer is written. One that then fails only makes the person read the sheet again.
    func noteSightings(from old: TrustSnapshot, to new: TrustSnapshot) {
        func names(_ record: TrustSnapshot) -> Set<MachineID> {
            Set(record.machines.compactMap(\.id)).union(record.cited).union(record.confirmed?.informed ?? [])
        }
        for id in names(old).union(names(new)) where old.presence(of: id, known: false) != new.presence(of: id, known: false) {
            sightings[id] = UUID()
        }
    }

    /// The whole removal, after the last touch. The manual list is the last to change: until then
    /// the Machine is in sight, and removing again finishes an interruption.
    ///
    /// `drafts` erases exactly the drafts that were shown, or throws and leaves everything. It is the
    /// only wait. After it everything is compared again and erased in one turn, without another
    /// window in between. `TrustError.stale` always says that nothing but the drafts was erased: with
    /// `drafts` never called, nothing at all. `beginning` runs before the first change of all the rest, with
    /// every lock held: it only takes note, and asking the trust or the list from there ends the process.
    func remove(_ shown: Removal, drafts: @Sendable (MachineID, MachineEpoch?) async throws -> Void,
                beginning: @Sendable () -> Void = {}) async throws {
        let id = shown.machine
        try confirm(removal(of: id), shown)
        try await drafts(id, shown.epoch)
        // No suspension from here on.
        try typed.change { turn in
            try settlement.exclusively { stores in
                try confirm(removal(of: id, options: stores.options.read()?[id], seeds: stores.seeds.read(), turn), shown)
                try erase(id, stores, beginning: beginning)
            }
            try typed.drop(id, &turn)
        }
    }

    private func confirm(_ now: Removal, _ shown: Removal) throws(TrustError) {
        guard now.isAllowed, now.states(shown) else { throw .stale }
    }

    private func erase(_ id: MachineID, _ stores: Settlement.Preferences, beginning: () -> Void) throws {
        let options = try stores.options.read() ?? [:]
        beginning()
        if options[id] != nil { try stores.options.write(options.filter { $0.key != id }) }
        // As on Android, the recents never hold back a removal. An entry that stays there is taken
        // out by the list, which reads the removal that the mark below records.
        if let recent = try? stores.recent.read(), recent.contains(where: { $0.id == id }) {
            try? stores.recent.write(recent.filter { $0.id != id })
        }
        // The mark, the key and only then the epoch: a new epoch never meets the old key, and no key
        // comes back by itself in between.
        try recording { () throws(TrustError) in try registrations.mark(id) }
        dropOpenings(of: id)
        try cache.renew(without: id)
        var record = try read()
        record.pins[id] = nil
        record.alerts[id] = nil
        record.malformed.remove(id)
        record.cited.remove(id)
        record.links = record.links.filter { $0.key != id && $0.value != id }
        // Finished on the way in here, where asking again would wait for itself.
        record.successions = [:]
        try save(record, without: id)
        needsRefresh.remove(id)
        failedAutomatic[id] = nil
        try recording { () throws(TrustError) in try registrations.forget(id) }
        versions[id] = UUID()
    }

    /// Something was already erased, and `stale` would say that nothing was.
    private func save(_ record: TrustSnapshot, without id: MachineID) throws(TrustError) {
        do { try save(record, changed: [id], release: [id]) }
        catch { throw error == .stale ? .writeFailed : error }
    }

    private func recording(_ change: () throws(TrustError) -> Void) throws(TrustError) {
        do { try change() }
        catch {
            if error == .published { invalidateOpenings() }
            throw error
        }
    }

    /// The mark that was shown, never one that another window made after removing that Machine.
    func removeManualMark(_ shown: Removal) throws {
        let id = shown.machine
        let presence = try removal(of: id).presence
        try typed.change { turn in
            guard shown.isManual, presence != .neverReported, turn.additions[id.name] ?? 0 == shown.addition,
                  try shown.mark.holds(now: registrations.mark(of: id)) else { throw TrustError.stale }
            try typed.drop(id, &turn)
        }
    }
}

extension MachineList {
    public func removal(of id: MachineID) async throws(TrustError) -> Removal { try await stores.trust.removal(of: id) }

    /// Only the mark of a Machine that a search already named. Its Options, identity and drafts
    /// stay, even while the searches leave it out.
    public func removeManualMark(_ shown: Removal) async throws {
        defer { reread() }
        try await stores.trust.removeManualMark(shown)
    }

    /// Only `DurableFile.Failure.published` says that all was erased and just the exit from the list
    /// waits for the disk. Removing again finishes it. See `TrustStore.remove` for `stale`.
    public func remove(_ shown: Removal, drafts: @Sendable (MachineID, MachineEpoch?) async throws -> Void,
                       beginning: @Sendable () -> Void = {}) async throws {
        // Even when it stops midway, the windows show what is left.
        defer { reread() }
        try await stores.trust.remove(shown, drafts: drafts, beginning: beginning)
    }
}
