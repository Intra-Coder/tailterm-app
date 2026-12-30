import Directory
import Foundation

public enum SeedQueryFailure: Error { case vpnOff }

/// Create once in the app composition root. Each window subscribes to this same actor.
public actor MachineList {
    private let queue: DiskQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public typealias Query = @Sendable (SeedRequest) async throws -> String?
    private typealias Observer = AsyncStream<MachineListState>.Continuation

    let stores: MachineStores
    private let clock: @Sendable () -> Date
    private let query: Query
    public typealias Window = @Sendable () async -> any SearchWindow
    private let window: Window?
    private var context: SearchContext?
    private var progress: SearchProgress?
    private var stopped: SearchStop?
    private var needsTouch = false
    /// Read from the disk in the first turn of the actor. Whoever creates the list does not wait for it.
    private lazy var cacheRevision = stores.cache.revision
    private lazy var rows = loadCache()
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
    private var replacements: Task<Void, Never>?

    private static let process = ProcessOwner()

    /// The first call supplies the process dependencies. Opening another scene only joins it.
    public static func shared(
        stores: MachineStores, clock: @escaping @Sendable () -> Date = Date.init, window: Window? = nil, query: @escaping Query
    ) async -> MachineList {
        await process.list(stores: stores, clock: clock, window: window, query: query)
    }

    // Package tests can model a fresh process over the same in-memory stores.
    package init(stores: MachineStores, clock: @escaping @Sendable () -> Date, window: Window? = nil, query: @escaping Query,
                 queue: DiskQueue = DiskQueue("tailterm.machines"), beforeCache: @escaping @Sendable () async -> Void = {}) {
        self.queue = queue
        self.stores = stores
        self.clock = clock
        self.window = window
        self.query = query
        self.beforeCache = beforeCache
    }

    deinit {
        request?.cancel()
        timer?.cancel()
        replacements?.cancel()
        for observer in observers.values { observer.finish() }
    }

    /// The trust forgets the list from its own actor. Rows read across that moment are not told.
    public var state: MachineListState {
        while true {
            let revision = stores.cache.revision
            let answer = snapshot
            if stores.cache.revision == revision { return answer }
        }
    }

    private var snapshot: MachineListState {
        let reported = cache?.machines ?? []
        let unfinished = stores.typed.unfinished
        let manual: [MachineID]?
        let condition: RecordCondition
        do { manual = try (stores.manual.load() ?? []).compactMap(MachineID.init); condition = .intact }
        catch is ManualDamage { manual = nil; condition = .damaged }
        catch { manual = nil; condition = .unavailableNow }
        // One turn: the options of a row and the machine that they were chosen for. Each may be
        // unreadable alone, and the other still counts.
        let known = Array(Set(reported.compactMap(\.id) + (manual ?? [])))
        let (options, marks) = (try? stores.preferences { [registrations = stores.registrations] stores throws(StorageFailure) in
            (Result { try stores.options.read() ?? [:] }, (try? registrations.marks(known)) ?? [:])
        }) ?? (.failure(StorageFailure.load), [:])
        func complete(_ row: inout Machine) {
            row.login = login
            guard let id = row.id else { return }
            row.mark = marks[id]
            guard let choices = try? options.get() else { return row.knowsOptions = false }
            row.options = choices[id] ?? MachineOptions()
        }
        let recent = (try? stores.recent.load()) ?? []
        // A list that cannot be read gives no account: the saved user may be another one.
        let login = (try? stores.readSeeds())?.login ?? LoginDefaults()
        var rows = reported
        // The same full name is one row, even when the answer repeated it and it cannot connect.
        // A short name or an address stays apart: nothing proves that it is the same Machine.
        let named = Set(reported.filter { $0.problem != .invalidName }.compactMap(\.magicDNSName))
        for id in manual ?? [] where !named.contains(id.name) { rows.append(Machine(manual: id)) }
        rows.sort(by: Machine.precedes)
        for index in rows.indices { complete(&rows[index]) }
        let added = (manual ?? []).sorted { $0.name < $1.name }.map { id in
            var machine = Machine(manual: id)
            complete(&machine)
            return machine
        }
        let visible = recent.compactMap { id in rows.first { $0.id == id } }.prefix(3)
        let empty = phase == .ready && cache?.source != nil && rows.isEmpty && manual != nil && cache?.nameless == 0
        return MachineListState(
            search: context, waiting: progress?.value.wait, stopped: stopped,
            phase: empty ? .empty : phase, seedIssues: seedIssues,
            source: cache?.source, age: cache?.source?.age(at: clock()),
            machines: rows, added: added, recent: Array(visible), nameless: cache?.nameless ?? 0, manualCondition: condition,
            unfinished: manual.map { unfinished.intersection($0.map(\.name)) } ?? unfinished,
            login: login
        )
    }

    /// The first subscriber starts discovery. Slow observers keep the newest complete snapshot.
    public func states() -> AsyncStream<MachineListState> {
        if request == nil && (phase == .loading || (phase == .ready && cache == nil)) { _ = beginRefresh() }
        let id = UUID()
        let (stream, observer) = AsyncStream<MachineListState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observer.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        observers[id] = observer
        let shown = state
        observer.yield(shown)
        scheduleAgeUpdate()
        if replacements == nil { follow(since: shown) }
        return stream
    }

    /// A confirmed identity makes the rows on the screen stale, whichever window confirmed it.
    private func follow(since shown: MachineListState) {
        replacements = Task { [weak self, trust = stores.trust] in
            let events = await trust.events()
            // One may have come before the first event could.
            await self?.publish(unless: shown)
            for await event in events {
                switch event {
                case .replaced: await self?.publish()
                case .reset:
                    // The notice precedes the cache swap. Wait for the trust actor to finish.
                    let revision = await trust.settledCacheRevision
                    await self?.publish(afterReset: revision)
                case .removed: break
                }
            }
        }
    }

    #if DEBUG
    // Once the test store finishes its stream, all pending events must reach the windows.
    func finishFollowingTrustEvents() async { await replacements?.value }
    #endif

    private func publish(afterReset revision: UUID) { if revision != cacheRevision { publish() } }

    private func publish(unless shown: MachineListState) { if state != shown { publish() } }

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

    /// The storage may have changed. Tell the windows what it says now, and ask
    /// again when a reset took away the list they had.
    public func reread() {
        if request == nil && stores.cache.revision != cacheRevision { _ = beginRefresh() }
        else { publish() }
    }

    /// Pull-to-refresh and retry share a running discovery.
    public func refreshIfIdle() async {
        guard request == nil else { return }
        await refresh()
    }

    /// Automatic searches can replace only other automatic network work.
    public func refresh() async {
        await beginRefresh().value
    }

    private func loadCache() -> MachineCache? {
        guard let answer = stores.cache.read(cacheRevision) else { return nil }
        // A removal can have marked the name before the old archive could be replaced or invalidated.
        guard !answer.machines.isEmpty, let ledger = try? stores.registrations.read(),
              !ledger.removed.isEmpty else { return answer }
        let machines = answer.machines.filter { row in
            row.id.map { !ledger.removed.contains($0.name) } ?? true
        }
        return MachineCache(machines: machines, source: answer.source, nameless: answer.nameless)
    }

    private func recoverCacheIfNeeded() {
        // A previous write may have failed. Never replace a live answer with an older one.
        if cache == nil {
            cacheRevision = stores.cache.revision
            rows = loadCache()
        }
    }

    @discardableResult
    public func touch(in owner: any SearchWindow) -> UUID? {
        guard request == nil || progress?.value.wait == .deferred else { return nil }
        let deferred = progress?.value.wait == .deferred ? context : nil
        _ = beginRefresh(savedSeeds: deferred?.seeds, owner: owner, deferred: deferred)
        return context?.id
    }

    public func cancel(_ id: UUID, scene: UUID? = nil) {
        guard let context, context.id == id, let progress,
              scene == nil || scene == context.scene else { return }
        cancel(context, progress: progress)
    }

    private func cancel(_ context: SearchContext, progress: SearchProgress, removed: String? = nil) {
        let last = progress.state.withLock { state in
            state.cancelled = true
            if removed != nil { state.seedsChanged = true }
            return state
        }
        request?.cancel()
        // Once the store owns the write, only its result can say whether the key was saved.
        if last.writing { return }
        request = nil
        self.progress = nil
        if case .approval = last.wait { needsTouch = true }
        if let removed, context.origin == .touch {
            stopped = SearchStop(context: context, waitingAtEnd: last.wait, name: removed,
                                 reason: .seedsChanged, next: nil)
        } else if let name = last.current {
            let reason: SearchFailure
            switch last.wait {
            case .asking: reason = .interrupted
            case .approval: reason = removed == nil ? .cancelled : .seedsChanged
            case nil where removed != nil: reason = .seedsChanged
            default: reason = last.confirmed ? .confirmedWithoutList : .cancelled
            }
            stopped = context.stop(name, reason, last.wait)
        } else if let name = removed ?? context.initial {
            // No name was attempted, so there is no successor to resume from.
            stopped = SearchStop(context: context, waitingAtEnd: last.wait, name: name,
                                 reason: removed == nil ? .cancelled : .seedsChanged, next: nil)
        }
        phase = .failed(.trust(.cancelled), hasCache: cache != nil)
        publish()
    }

    private func changed(_ id: UUID) {
        if context?.id == id { publish() }
    }

    private func beginRefresh(savedSeeds: [String]? = nil, owner: (any SearchWindow)? = nil,
                              deferred: SearchContext? = nil) -> Task<Void, Never> {
        if owner == nil && (needsTouch || (request != nil && context?.origin == .touch)) {
            publish()
            return Task {}
        }
        if let progress {
            let replaced = progress.state.withLock { state in
                guard owner != nil || (state.wait == nil && !state.approvalRequested && !state.cancelled) else { return false }
                state.cancelled = true
                return true
            }
            guard replaced else { return Task {} }
        }
        request?.cancel()
        recoverCacheIfNeeded()
        // What cannot be read asks nobody, even in a search that already has its names.
        let saved = try? stores.readSeeds()
        let seeds = saved.map { savedSeeds ?? $0.names }
        let names = seeds ?? []
        let initial = deferred?.initial ?? (owner == nil ? nil : stopped?.next) ?? names.first
        let id = deferred?.id ?? UUID()
        let origin: SearchContext.Origin = owner == nil ? .automatic : .touch
        let starting = SearchContext(id: id, origin: origin, scene: owner?.scene, seeds: names, initial: initial)
        context = starting
        if let initial, !names.contains(initial) {
            stopped = SearchStop(context: starting, waitingAtEnd: nil, name: initial, reason: .seedsChanged, next: nil)
            phase = .failed(.trust(.stale), hasCache: cache != nil)
            publish()
            return Task {}
        }
        needsTouch = false
        let tracking = SearchProgress { [weak self] in Task { await self?.changed(id) } }
        if owner == nil && window != nil && !names.isEmpty { tracking.state.withLock { $0.wait = .deferred } }
        progress = tracking
        stopped = nil
        phase = .loading
        seedIssues = []
        publish()
        let revision = cacheRevision
        let task = Task {
            guard !Task.isCancelled else { return }
            var selected = owner
            if tracking.value.wait == .deferred, let window {
                // A composition waiting for an active scene may ignore task cancellation.
                let (stream, arrival) = AsyncStream<any SearchWindow>.makeStream()
                let pending = Task {
                    arrival.yield(await window())
                    arrival.finish()
                }
                var iterator = stream.makeAsyncIterator()
                selected = await iterator.next()
                pending.cancel()
            }
            guard !Task.isCancelled, progress === tracking else { return }
            let search = SearchContext(id: id, origin: origin, scene: selected?.scene, seeds: names, initial: initial)
            context = search
            tracking.state.withLock { $0.wait = nil }
            publish()
            let lookup = SeedLookup(query: query, context: search, window: selected, progress: tracking,
                                    loginUser: { [weak self] in await self?.seedUser() })
            let directory = MachineDirectory(clock: clock, query: lookup.ask)
            // The account is not fixed here: it is read as each Seed is asked.
            let result = try? await directory.discover(seeds: Array(names.drop(while: { $0 != initial })), loginUser: "")
            let vpnOff = await lookup.vpnOff
            let issues = await lookup.seedIssues
            let stop = await lookup.stop
            let failureDetail = await lookup.failure
            let unreadable = await lookup.unreadable
            if result?.refreshed == true { await beforeCache() }
            // A cancellation during a write retains its generation until the store returns.
            guard progress === tracking else { return }
            if Task.isCancelled {
                let last = tracking.value
                if let name = last.current {
                    let reason: SearchFailure = last.confirmed ? .confirmedWithoutList : .trust(.writeFailed)
                    stopped = last.seedsChanged
                        ? SearchStop(context: search, waitingAtEnd: nil, name: name, reason: reason, next: nil)
                        : search.stop(name, reason)
                }
                progress = nil
                request = nil
                phase = .failed(.trust(last.confirmed ? .cancelled : .writeFailed), hasCache: cache != nil)
                publish()
                return
            }
            defer {
                request = nil
                progress = nil
                if stores.cache.revision != revision && !observers.isEmpty { _ = beginRefresh() }
            }
            let last = tracking.value
            if case .approval = last.wait { needsTouch = true }
            if failureDetail?.reason == .approvalDenied || failureDetail?.reason == .approvalExpired
                || failureDetail?.reason == .approvalDropped { needsTouch = true }
            progress = nil
            if result?.refreshed != true { stopped = failureDetail }
            guard stores.cache.revision == revision else {
                if needsTouch {
                    phase = .failed(.trust(.cancelled), hasCache: false)
                    publish()
                } else if observers.isEmpty { phase = .ready }
                return
            }
            seedIssues = issues
            if let stop {
                if stop == .corrupt || stop == .unavailableNow { cache = nil }
                phase = .failed(.trust(stop), hasCache: cache != nil)
            } else if let result, result.refreshed, let source = result.source {
                let answer = MachineCache(
                    machines: result.machines.map(Machine.init),
                    source: MachineSource(seed: source.seed, answeredAt: source.answeredAt),
                    nameless: result.nameless
                )
                guard stores.cache.save(answer, revision: revision) else {
                    if observers.isEmpty { phase = .ready }
                    return
                }
                cache = answer
                phase = .ready
            } else {
                recoverCacheIfNeeded()
                let tried = result?.seedsTried ?? []
                let failure: MachineListState.Failure
                if seeds == nil || unreadable { failure = .seedsUnreadable }
                else if seeds?.isEmpty == true { failure = .noSeeds }
                else if stopped?.reason == .confirmedWithoutList { failure = .trust(.cancelled) }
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

    /// The account for a query that has not gone out. A search may wait for a window, or for the Seed
    /// before, while another one is saved. nil when it cannot be read, and then nobody is asked.
    private func seedUser() -> String? { (try? stores.readSeeds())?.login.seedUser }

    #if DEBUG
    /// Waits for the search under way, without starting one.
    func finishSearching() async { await request?.value }
    #endif

    /// The window refuses these names. One whose write did not finish may be repeated, by any window.
    public func isListed(_ name: String) -> Bool {
        !stores.typed.unfinished.contains(name) && state.isListed(name)
    }

    public func addManual(_ entry: String) throws {
        let name = try ManualAddress(entry).name
        do { try stores.typed.change { try add(name, &$0) } }
        catch DurableFile.Failure.published {
            publish()
            throw DurableFile.Failure.published
        }
        publish()
    }

    private func add(_ name: String, _ turn: inout TypedNames.Turn) throws {
        var names = try stores.manual.read() ?? []
        if names.contains(name) {
            do { try (stores.manual as? any RecoverableNames)?.synchronizeManual() }
            catch { turn.unfinished.insert(name); throw DurableFile.Failure.published }
            turn.unfinished = []
            return
        }
        guard let id = MachineID(name) else { throw ManualAddress.Failure.invalidLabel }
        do { try stores.registrations.register([id]) }
        catch {
            if error == .published { throw StorageFailure.save }
            throw error
        }
        names.append(name)
        turn.additions[name, default: 0] += 1
        do { try stores.manual.save(names) }
        catch DurableFile.Failure.published {
            // It is in the list, and the sheet still has to say that the write did not finish.
            turn.unfinished.insert(name)
            throw DurableFile.Failure.published
        }
        catch { throw StorageFailure.save }
        turn.unfinished = []
    }

    /// The confirmation belongs to this one normalized name and this original.
    public func addManual(_ entry: String, requireReplacement: Bool = false,
                          confirm: @Sendable (String) async -> Bool) async throws {
        let name = try ManualAddress(entry).name
        guard let id = MachineID(name) else { throw ManualAddress.Failure.invalidLabel }
        do { _ = try stores.manual.load() }
        catch let evidence as ManualDamage {
            try await stores.trust.checkManualReplacement()
            guard await confirm(name) else { throw TrustError.declined }
            defer { publish() }
            try await stores.trust.replaceManual(evidence, name: name, id: id)
            return
        }
        // The confirmation to replace a damaged list cannot authorize an ordinary addition.
        guard !requireReplacement else { throw TrustError.stale }
        try addManual(name)
    }

    /// `row` is the one that the person touched: the login takes a while, and another machine may have
    /// taken the name since.
    public func opened(_ row: Machine) {
        guard let id = row.id, let mark = row.mark, state.machines.contains(where: { $0.id == id }) else { return }
        do {
            try stores.preferences { [registrations = stores.registrations] stores throws(StorageFailure) in
                // Removed or replaced since that touch.
                guard try mark.holds(now: registrations.mark(of: id)) else { return }
                let recent = try stores.recent.read() ?? []
                try stores.recent.write([id] + recent.filter { $0 != id }.prefix(3))
            }
            publish()
        } catch {
            // The Session opens even if the recent list cannot be updated.
        }
    }

    /// nil when they cannot be read, which is not the same as having none.
    func savedOptions() -> [MachineID: MachineOptions]? {
        try? stores.preferences { stores throws(StorageFailure) in try stores.options.read() ?? [:] }
    }

    /// `removed`: nothing is chosen for a Machine that left. Taking just the manual entry out is not leaving.
    public func editOptions(for id: MachineID) throws(StorageFailure) -> OptionsDraft {
        try stores.preferences { [registrations = stores.registrations] stores throws(StorageFailure) in
            guard !registrations.hasRemoved(id) else { throw .removed }
            return try OptionsDraft(machine: id, mark: registrations.mark(of: id),
                             original: stores.options.read()?[id] ?? MachineOptions())
        }
    }

    public func save(_ draft: OptionsDraft) async throws(StorageFailure) {
        await stores.trust.forgetSuccessions()
        try stores.preferences { [registrations = stores.registrations] stores throws(StorageFailure) in
            guard !registrations.hasRemoved(draft.machine) else { throw .removed }
            // These choices were made for the machine that had this name when the sheet opened.
            guard try draft.mark.holds(now: registrations.mark(of: draft.machine)) else { throw .stale }
            var options = try stores.options.read() ?? [:]
            // Another window saved others. The same ones are this very save, repeated.
            let saved = options[draft.machine] ?? MachineOptions()
            guard saved == draft.original || saved == draft.choice else { throw .stale }
            options[draft.machine] = draft.choice == MachineOptions() ? nil : draft.choice
            try stores.options.write(options)
        }
        publish()
    }

    public func editSeeds() throws(StorageFailure) -> SeedDraft {
        SeedDraft(try stores.readSeeds())
    }

    public func save(_ draft: SeedDraft) async throws(StorageFailure) {
        try saveSeeds(draft)
    }

    func saveSeeds(_ draft: SeedDraft) throws(StorageFailure) {
        try stores.trust.settlement.savingSeeds { [stores] () throws(StorageFailure) in
            // What cannot be read may be what another window saved. A list whose replacement was
            // confirmed reads as empty.
            let saved = try stores.readSeeds()
            guard saved == draft.original || saved == draft.settings else { throw .stale }
            try stores.writeSeeds(draft.settings)
        }
        // The account of the rows may have changed, whatever happens to the searches.
        defer { publish() }
        if draft.names.isEmpty {
            // Nobody is left to ask: that takes the place of whatever the last search said.
            if let progress, let context { cancel(context, progress: progress) }
            // A key being written keeps its search until the store returns.
            guard progress == nil else { return }
            needsTouch = false
            stopped = nil
            _ = beginRefresh(savedSeeds: [])
            return
        }
        if let progress, let context {
            let last = progress.value
            if context.origin == .touch || last.wait == .deferred {
                // A fixed search cannot skip a withdrawn name or resume from its old order.
                if let removed = context.seeds.first(where: { !draft.names.contains($0) }) {
                    cancel(context, progress: progress, removed: removed)
                }
                return
            }
            if last.wait != nil || last.approvalRequested {
                if let name = last.current, !draft.names.contains(name) {
                    cancel(context, progress: progress, removed: name)
                }
                return
            }
        }
        if stopped?.next == nil { _ = beginRefresh(savedSeeds: draft.names) }
    }
}

private extension TrustStore {
    /// Serialized with the entire reset, including invalidation of the old rows.
    var settledCacheRevision: UUID { cache.revision }
}

private actor ProcessOwner {
    private var current: MachineList?

    func list(
        stores: MachineStores, clock: @escaping @Sendable () -> Date, window: MachineList.Window?, query: @escaping MachineList.Query
    ) -> MachineList {
        if let current { return current }
        let list = MachineList(stores: stores, clock: clock, window: window, query: query)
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

    let context: SearchContext
    let window: (any SearchWindow)?
    let progress: SearchProgress
    private(set) var failure: SearchStop?
    /// The saved account could not be read when a Seed was about to be asked.
    private(set) var unreadable = false
    private let loginUser: @Sendable () async -> String?

    init(query: @escaping MachineList.Query, context: SearchContext, window: (any SearchWindow)?, progress: SearchProgress,
         loginUser: @escaping @Sendable () async -> String?) {
        self.loginUser = loginUser
        self.query = query
        self.context = context
        self.window = window
        self.progress = progress
    }

    func ask(_ seed: Seed) async throws -> String? {
        try Task.checkCancellation()
        guard let user = await loginUser() else {
            unreadable = true
            throw CancellationError()
        }
        let seed = Seed(name: seed.name, loginUser: user)
        try progress.state.withLock { state in
            guard !state.cancelled else { throw CancellationError() }
            state.current = seed.name
            state.resolution = nil
        }
        let request = SeedRequest(seed: seed, context: context, window: window, progress: progress)
        do {
            let answer = try await query(request)
            failure = context.stop(seed.name, answer == nil ? .noAnswer : .trust(.invalidAnswer))
            return answer
        } catch {
            let reason: SearchFailure
            switch error {
            case let cause as TrustError: reason = .trust(cause)
            case let cause as SearchFailure: reason = cause
            case SeedQueryFailure.vpnOff: reason = .vpnOff
            case is CancellationError: reason = .cancelled
            default: reason = .noAnswer
            }
            failure = context.stop(seed.name, reason, request.waiting)
            switch reason {
            case .trust(let cause):
                seedIssues.append(.init(name: seed.name, cause: cause))
                switch cause {
                case .mismatch, .blocked, .invalidAnswer, .refreshRequired: break
                default: stop = cause
                }
            case .vpnOff: vpnOff = true
            case .noAnswer, .unresolved, .resolutionFailed, .outsideTailnet: break
            default: throw CancellationError()
            }
            if stop != nil || progress.value.approvalRequested || progress.value.delivered { throw CancellationError() }
            return nil
        }
    }
}

private extension SearchContext {
    func stop(_ name: String, _ reason: SearchFailure, _ wait: SearchWait? = nil) -> SearchStop {
        SearchStop(context: self, waitingAtEnd: wait, name: name, reason: reason, next: seeds.drop(while: { $0 != name }).dropFirst().first)
    }
}
