import Foundation
import Machines
import Synchronization

let emptyAnswer = #"{"Self":{}}"#
let macAnswer = """
    {"Self":{"DNSName":"desk.lab.ts.net.","OS":"macOS","TailscaleIPs":["100.64.0.7","fd00::7"]}}
    """
let defaultSeeds = ["acorn", "pine", "elm"]
let fullSeeds = defaultSeeds.map { $0 + ".lab.ts.net" }

func androidFixture() throws -> String {
    let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let fixture = here.appendingPathComponent("../../../../../core/src/test/resources/tailscale-status.json")
    return try String(contentsOf: fixture, encoding: .utf8)
}

final class Memory<Value: Sendable>: MachineStore {
    private let contents = Mutex((value: Optional<Value>.none, invalidated: false))
    let failInvalidation = Mutex(false)
    let failReads = Mutex(false)
    let failWrites = Mutex(false)

    func load() throws -> Value? {
        if failReads.withLock({ $0 }) { throw StorageFailure.load }
        return contents.withLock { $0.invalidated ? nil : $0.value }
    }

    func save(_ newValue: Value) throws {
        if failWrites.withLock({ $0 }) { throw StorageFailure.save }
        contents.withLock { $0 = (newValue, false) }
    }

    func remove() throws {
        if failWrites.withLock({ $0 }) { throw StorageFailure.save }
        contents.withLock { $0 = (nil, false) }
    }

    func invalidate() throws {
        if failInvalidation.withLock({ $0 }) { throw StorageFailure.save }
        contents.withLock { $0.invalidated = true }
    }
}

extension Memory: MachineCacheStorage where Value == MachineCache {}

struct Stores: Sendable {
    let cache = Memory<MachineCache>()
    let manual = Memory<[String]>()
    let recent = Memory<[MachineID]>()
    let options = Memory<[MachineID: MachineOptions]>()
    /// Already saved, as in a device set up before there was a shared user. `Stores(seeds: nil)` saved nothing.
    let seeds = Memory<[String]>()
    let now = Memory<Date>()

    init(seeds names: [String]? = defaultSeeds) {
        if let names { try! seeds.save(names) }
    }

    /// Seeds by their full names, which another Seed can publish without a link.
    static func full() -> Stores {
        let stores = Stores()
        try! stores.seeds.save(fullSeeds)
        return stores
    }

    let registrations = MachineRegistrations(store: Memory<Data>())
    var storage: MachineStores {
        let trust = TrustStore(testing: TrustMemory(), registrations: registrations, manual: manual, cache: cache)
        return MachineStores(trust: trust, recent: recent, options: options, seeds: seeds)
    }

    func list(query: @escaping MachineList.Query = { _ in nil }) -> MachineList {
        MachineList(
            stores: storage,
            clock: { (try? now.load()) ?? Date(timeIntervalSince1970: 0) },
            query: query
        )
    }
}

actor Gate {
    private let signal = AsyncStream<Void>.makeStream()
    private var continuation: CheckedContinuation<String?, Never>?
    private(set) var requests = 0

    func query(_ seed: SeedRequest) async -> String? { await suspendFirst() }

    func suspendFirst() async -> String? {
        requests += 1
        if requests > 1 { return macAnswer }
        return await withCheckedContinuation {
            continuation = $0
            signal.continuation.yield()
        }
    }

    func waitForRequest() async {
        for await _ in signal.stream { return }
    }

    func answer(_ status: String?) {
        continuation?.resume(returning: status)
        continuation = nil
    }
}

/// Bound only the observation. A missing publication or a blocked save must fail, not hang the suite.
func firstWithinDeadline<Value: Sendable>(
    _ stream: AsyncStream<Value>, where matches: @escaping @Sendable (Value) -> Bool = { _ in true }
) async -> Value? {
    await withTaskGroup(of: Value?.self) { group in
        group.addTask {
            for await value in stream where matches(value) { return value }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(2))
            return nil
        }
        defer { group.cancelAll() }
        return await group.next() ?? nil
    }
}

func id(_ name: String) -> MachineID { MachineID(name)! }
