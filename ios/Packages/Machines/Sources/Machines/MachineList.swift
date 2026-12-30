import Directory
import Foundation

public enum SeedQueryFailure: Error { case vpnOff }

/// Create once in the app composition root. Each window subscribes to this same actor.
public actor MachineList {
    private let queue = DiskQueue("tailterm.machines")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public typealias Query = @Sendable (Seed) async throws -> String?
    private typealias Observer = AsyncStream<MachineListState>.Continuation

    private let stores: MachineStores
    private let clock: @Sendable () -> Date
    private let query: Query
    /// Read from the disk in the first turn of the actor. Whoever creates the list does not wait for it.
    private lazy var cacheRevision = stores.cache.revision
    private lazy var rows = stores.cache.read(cacheRevision)
    private var cache: MachineCache? {
        get { cacheRevision == stores.cache.revision ? rows : nil }
        set { rows = newValue }
    }
    private let beforeCache: @Sendable () async -> Void
    private var phase = MachineListState.Phase.loading
    private var seedIssues: [MachineListState.SeedIssue] = []
    private var request: Task<Void, Never>?
    private var observers: [UUID: Observer] = [:]
    private var timer: Task<Void, Never>?

    private static let process = ProcessOwner()

    /// The first call supplies the process dependencies. Opening another scene only joins it.
    public static func shared(
        stores: MachineStores, clock: @escaping @Sendable () -> Date = Date.init, query: @escaping Query
    ) async -> MachineList {
        await process.list(stores: stores, clock: clock, query: query)
    }

    // Package tests can model a fresh process over the same in-memory stores.
    package init(stores: MachineStores, clock: @escaping @Sendable () -> Date, query: @escaping Query,
                 beforeCache: @escaping @Sendable () async -> Void = {}) {
        self.stores = stores
        self.clock = clock
        self.query = query
        self.beforeCache = beforeCache
    }

    deinit {
        request?.cancel()
        timer?.cancel()
        for observer in observers.values { observer.finish() }
    }

    public var state: MachineListState {
        let reported = cache?.machines ?? []
        let manual = try? (stores.manual.load() ?? [])
        let options = (try? stores.options.load()) ?? [:]
        let recent = (try? stores.recent.load()) ?? []
        var rows = reported
        for name in manual ?? [] where !reported.contains(where: { $0.isKnown(as: name) }) {
            rows.append(Machine(manual: name))
        }
        rows.sort { lhs, rhs in
            let leftOffline = lhs.status == .offline
            let rightOffline = rhs.status == .offline
            return leftOffline == rightOffline ? lhs.name < rhs.name : !leftOffline
        }
        for index in rows.indices {
            rows[index].options = options[rows[index].name] ?? MachineOptions()
        }
        let visible = recent.compactMap { name in rows.first { $0.name == name } }.prefix(3)
        let empty = phase == .ready && rows.isEmpty && manual != nil
        return MachineListState(
            phase: empty ? .empty : phase, seedIssues: seedIssues,
            source: cache?.source, age: cache?.source?.age(at: clock()),
            machines: rows, recent: Array(visible), manualReadFailed: manual == nil
        )
    }

    /// The first subscriber starts discovery. Slow observers keep the newest complete snapshot.
    public func states() -> AsyncStream<MachineListState> {
        if request == nil && phase == .loading { _ = beginRefresh() }
        let id = UUID()
        let (stream, observer) = AsyncStream<MachineListState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observer.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        observers[id] = observer
        observer.yield(state)
        scheduleAgeUpdate()
        return stream
    }

    private func unsubscribe(_ id: UUID) {
        observers[id] = nil
        if observers.isEmpty { timer?.cancel() }
    }

    private func publish() {
        guard !observers.isEmpty else { return }
        let current = state
        for observer in observers.values { observer.yield(current) }
        scheduleAgeUpdate()
    }

    private func scheduleAgeUpdate() {
        timer?.cancel()
        guard let source = cache?.source else { return }
        let delay = source.untilNextMinute(at: clock())
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.publish()
        }
    }

    /// Pull-to-refresh and retry share a running discovery.
    public func refreshIfIdle() async {
        guard request == nil else { return }
        await refresh()
    }

    /// A replacement request supersedes every earlier request, including its cache write.
    public func refresh() async {
        await beginRefresh().value
    }

    private func recoverCacheIfNeeded() {
        // A previous write may have failed. Never replace a live answer with an older one.
        if cache == nil {
            cacheRevision = stores.cache.revision
            rows = stores.cache.read(cacheRevision)
        }
    }

    private func beginRefresh(savedSeeds: [String]? = nil) -> Task<Void, Never> {
        request?.cancel()
        recoverCacheIfNeeded()
        phase = .loading
        seedIssues = []
        publish()
        let seeds = savedSeeds ?? (try? editSeeds().names)
        let revision = cacheRevision
        let task = Task {
            let lookup = SeedLookup(query: query)
            let directory = MachineDirectory(clock: clock, query: lookup.ask)
            let result = try? await directory.discover(seeds: seeds ?? [])
            let vpnOff = await lookup.vpnOff
            let issues = await lookup.seedIssues
            let stop = await lookup.stop
            if result?.refreshed == true { await beforeCache() }
            // No suspension between checking ownership and publishing rows with their source.
            guard !Task.isCancelled else { return }
            defer { request = nil }
            guard stores.cache.revision == revision else {
                phase = .ready
                publish()
                return
            }
            seedIssues = issues
            if let stop {
                if stop == .corrupt || stop == .unavailableNow { cache = nil }
                phase = .failed(.trust(stop), hasCache: cache != nil)
            } else if let result, result.refreshed, let source = result.source {
                let answer = MachineCache(
                    machines: result.machines.map(Machine.init),
                    source: MachineSource(seed: source.seed, answeredAt: source.answeredAt)
                )
                guard stores.cache.save(answer, revision: revision) else {
                    phase = .ready
                    publish()
                    return
                }
                cache = answer
                phase = .ready
            } else {
                recoverCacheIfNeeded()
                let tried = result?.seedsTried ?? []
                let failure: MachineListState.Failure
                if seeds == nil { failure = .seedsUnreadable }
                else if seeds?.isEmpty == true { failure = .noSeeds }
                else if vpnOff { failure = .vpnOff(tried) }
                else if issues.contains(where: { $0.cause == .refreshRequired }) {
                    failure = .trust(.refreshRequired)
                } else { failure = .noAnswer(tried) }
                phase = .failed(failure, hasCache: cache != nil)
            }
            publish()
        }
        request = task
        return task
    }

    public func addManual(_ entry: String) throws {
        let name = try ManualAddress(entry).name
        var names = try stores.manual.read() ?? []
        guard !names.contains(name) else { return }
        guard let id = MachineID(name) else { throw ManualAddress.Failure.invalidLabel }
        try stores.registrations.register([id])
        names.append(name)
        try stores.manual.write(names)
        publish()
    }

    public func opened(_ name: String) {
        guard state.machines.contains(where: { $0.name == name }) else { return }
        do {
            let recent = try stores.recent.read() ?? []
            try stores.recent.write([name] + recent.filter { $0 != name }.prefix(3))
            publish()
        } catch {
            // The Session opens even if the recent list cannot be updated.
        }
    }

    public func editOptions(for name: String) throws(StorageFailure) -> OptionsDraft {
        let options = try stores.options.read()?[name] ?? MachineOptions()
        return OptionsDraft(name: name, original: options)
    }

    public func save(_ draft: OptionsDraft) throws(StorageFailure) {
        var options = try stores.options.read() ?? [:]
        options[draft.name] = draft.choice == MachineOptions() ? nil : draft.choice
        try stores.options.write(options)
        publish()
    }

    public func editSeeds() throws(StorageFailure) -> SeedDraft {
        SeedDraft(names: try stores.seeds.read() ?? SeedDraft.defaults)
    }

    public func save(_ draft: SeedDraft) async throws(StorageFailure) {
        try stores.seeds.write(draft.names)
        // The sheet can close immediately. The list owns the replacement request.
        _ = beginRefresh(savedSeeds: draft.names)
    }
}

private actor ProcessOwner {
    private var current: MachineList?

    func list(
        stores: MachineStores, clock: @escaping @Sendable () -> Date, query: @escaping MachineList.Query
    ) -> MachineList {
        if let current { return current }
        let list = MachineList(stores: stores, clock: clock, query: query)
        current = list
        return list
    }
}

/// Directory skips query errors. Keep warnings for this request, and stop
/// before contacting another Seed on a refusal or a local trust failure.
private actor SeedLookup {
    let query: MachineList.Query
    private(set) var vpnOff = false
    private(set) var stop: TrustError?
    private(set) var seedIssues: [MachineListState.SeedIssue] = []

    init(query: @escaping MachineList.Query) { self.query = query }

    func ask(_ seed: Seed) async throws -> String? {
        guard stop == nil else { throw CancellationError() }
        do { return try await query(seed) }
        catch let failure as TrustError {
            seedIssues.append(.init(name: seed.name, cause: failure))
            switch failure {
            case .mismatch, .blocked, .invalidAnswer, .refreshRequired: break
            default:
                stop = failure
                throw CancellationError()
            }
            return nil
        } catch SeedQueryFailure.vpnOff {
            vpnOff = true
            return nil
        } catch is CancellationError where !Task.isCancelled {
            // The individual query was cancelled, but discovery can still try the next Seed.
            return nil
        }
    }
}
