import Foundation

/// A missing preference returns nil. A corrupt or inaccessible one throws.
/// Reads and replacements run synchronously inside the list actor, never across a suspension.
public protocol MachineStore<Value>: Sendable {
    associatedtype Value: Sendable
    func load() throws -> Value?
    func save(_ value: Value) throws
}

/// A recent Machine and the removal of its name that preceded it, if any. A removal that could not
/// write the recents leaves its entry there, and this tells it apart from one written afterwards.
public struct RecentMachine: Sendable, Hashable {
    public let id: MachineID
    public let removal: UUID?

    public init(_ id: MachineID, removal: UUID? = nil) {
        self.id = id
        self.removal = removal
    }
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

public struct MachineStores: Sendable {
    let trust: TrustStore
    package var registrations: MachineRegistrations
    let cache: DiscoveryCache
    let typed: TypedNames
    var manual: any MachineStore<[String]> { typed.store }
    let recent: any MachineStore<[RecentMachine]>
    let options: any MachineStore<[MachineID: MachineOptions]>
    let seeds: any MachineStore<[String]>

    func preferences<Result: Sendable>(
        _ body: (Settlement.Preferences) throws(StorageFailure) -> Result
    ) throws(StorageFailure) -> Result { try trust.settlement.with(body) }

    public init(
        trust: TrustStore,
        recent: any MachineStore<[RecentMachine]>, options: any MachineStore<[MachineID: MachineOptions]>,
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
