/// A missing preference returns nil. A corrupt or inaccessible one throws.
/// Reads and replacements run synchronously inside the list actor, never across a suspension.
public protocol MachineStore<Value>: Sendable {
    associatedtype Value: Sendable
    func load() throws -> Value?
    func save(_ value: Value) throws
}

/// `stale`: what was edited is no longer what is saved, and saving it again never helps. Read it again.
/// `removed`: the Machine left this device since, and nothing is kept for it.
public enum StorageFailure: Error { case load, save, stale, removed }

extension MachineStore {
    func read() throws(StorageFailure) -> Value? {
        do { return try load() } catch { throw .load }
    }

    func write(_ value: Value) throws(StorageFailure) {
        do { try save(value) } catch { throw .save }
    }
}

/// The store of the Seeds that also keeps their Login user, written together with the order. A store
/// without it holds a list saved before there was one.
public protocol SeedSettingsStore: MachineStore<[String]> {
    /// nil when nothing was ever saved.
    func loadSettings() throws -> SeedSettings?
    func save(_ settings: SeedSettings) throws
}

public struct MachineStores: Sendable {
    let trust: TrustStore
    package var registrations: MachineRegistrations
    let cache: DiscoveryCache
    let typed: TypedNames
    var manual: any MachineStore<[String]> { typed.store }
    let recent: any MachineStore<[MachineID]>
    let options: any MachineStore<[MachineID: MachineOptions]>
    let seeds: any MachineStore<[String]>

    /// Nothing saved is an empty list: no name is assumed.
    func readSeeds() throws(StorageFailure) -> SeedSettings {
        do {
            if let store = seeds as? any SeedSettingsStore { return try store.loadSettings() ?? SeedSettings(names: []) }
            return SeedSettings(names: try seeds.load() ?? [])
        } catch { throw .load }
    }

    func writeSeeds(_ settings: SeedSettings) throws(StorageFailure) {
        guard let store = seeds as? any SeedSettingsStore else { return try seeds.write(settings.names) }
        do { try store.save(settings) } catch { throw .save }
    }

    func preferences<Result: Sendable>(
        _ body: (Settlement.Preferences) throws(StorageFailure) -> Result
    ) throws(StorageFailure) -> Result { try trust.settlement.with(body) }

    public init(
        trust: TrustStore,
        recent: any MachineStore<[MachineID]>, options: any MachineStore<[MachineID: MachineOptions]>,
        seeds: any MachineStore<[String]>
    ) {
        self.trust = trust
        self.cache = trust.cache
        self.typed = trust.typed
        self.registrations = trust.registrations
        self.recent = recent
        self.options = options
        self.seeds = seeds
        trust.settlement.attach(.init(recent: recent, options: options, seeds: seeds))
    }
}
