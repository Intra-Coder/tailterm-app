/// A missing preference returns nil. A corrupt or inaccessible one throws.
/// Reads and replacements run synchronously inside the list actor, never across a suspension.
public protocol MachineStore<Value>: Sendable {
    associatedtype Value: Sendable
    func load() throws -> Value?
    func save(_ value: Value) throws
}

public enum StorageFailure: Error { case load, save }

extension MachineStore {
    func read() throws(StorageFailure) -> Value? {
        do { return try load() } catch { throw .load }
    }

    func write(_ value: Value) throws(StorageFailure) {
        do { try save(value) } catch { throw .save }
    }
}

public struct MachineStores: Sendable {
    package var registrations: MachineRegistrations
    let cache: DiscoveryCache
    let manual: any MachineStore<[String]>
    let recent: any MachineStore<[String]>
    let options: any MachineStore<[String: MachineOptions]>
    let seeds: any MachineStore<[String]>

    public init(
        trust: TrustStore,
        recent: any MachineStore<[String]>, options: any MachineStore<[String: MachineOptions]>,
        seeds: any MachineStore<[String]>
    ) {
        self.cache = trust.cache
        self.manual = trust.manual
        self.registrations = trust.registrations
        self.recent = recent
        self.options = options
        self.seeds = seeds
    }
}
