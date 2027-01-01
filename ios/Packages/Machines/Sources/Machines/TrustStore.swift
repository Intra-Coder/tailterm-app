import Foundation
import Synchronization

/// One writer per process. No suspension between rereading the installation,
/// checking a binding and replacing the complete record.
public actor TrustStore {
    nonisolated let queue = DiskQueue("tailterm.trust")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private static let process = Mutex<TrustStore?>(nil)

    public static func shared(
        storage: any TrustStorage, directory: URL? = nil, manual: any MachineStore<[String]>, cache: any MachineCacheStorage,
        unlocked: @escaping @Sendable () -> Bool, hasDrafts: @escaping @Sendable () throws -> Bool
    ) -> TrustStore {
        process.withLock { owner in
            if let owner { return owner }
            let store = TrustStore(adapter: storage, directory: directory, manual: manual, cache: cache, unlocked: unlocked, hasDrafts: hasDrafts)
            owner = store
            return store
        }
    }

    let cache: DiscoveryCache
    let typed: TypedNames
    var manual: any MachineStore<[String]> { typed.store }
    let checkpoint: @Sendable (ResetCheckpoint) throws -> Void
    var registrationRevision = UUID()
    var lastStatus: RecoveryStatus?
    var recoveryObservers: [UUID: AsyncStream<RecoveryStatus>.Continuation] = [:]
    var eventObservers: [UUID: AsyncStream<TrustEvent>.Continuation] = [:]

    let storage: any TrustStorage
    let registrations: MachineRegistrations
    nonisolated let settlement: Settlement
    var generation = UUID()
    /// Changes with whatever ends a search in progress: a link of a Seed or a removal.
    var searches = UUID()
    /// Changes with what the answers say about a Machine, so that coming and going is not the same.
    var sightings: [MachineID: UUID] = [:]
    var versions: [MachineID: UUID] = [:]
    private nonisolated let closed = Mutex<Set<UUID>>([])
    struct PendingWrite {
        let expected: Data
        let changed: Set<MachineID>
        let release: Set<MachineID>
        let clearAutomatic: Set<MachineID>
    }
    var pendingWrite: PendingWrite?
    var orphanFailure = false
    var registrationBarrier = false
    var needsRefresh: Set<MachineID> = []
    // A replacement may be published by another Seed while this query is suspended.
    var nextQuery: UInt64 = 0
    var latestAnswer: UInt64 = 0
    var publication: Publication?
    var failedAutomatic: [MachineID: AutomaticFailure] = [:]
    var firstQuestion: TrustAttempt?
    public var pendingSeed: (machine: MachineID, scene: UUID)? {
        firstQuestion.map { ($0.machine, $0.scene) }
    }

    var retryRequired = false
    var questions: [QuestionKey: Question] = [:]

    struct Binding: Equatable {
        let attempt: TrustAttempt
        let version: UUID?
        let key: HostKeyBlob
    }

    enum Action {
        case seed(Binding), identity(Binding), query(Binding, UInt64)
        case replace(TrustAttempt, UUID, UUID?, ReplacementPrompt)
        case reset(UUID, Inspection)
    }

    struct Grant {
        let scene: UUID
        let expires: ContinuousClock.Instant
        let action: Action
    }
    private var grants: [UUID: Grant] = [:]

    package init(
        adapter: any TrustStorage, directory: URL?, manual: any MachineStore<[String]>,
        cache: (any MachineCacheStorage)? = nil, unlocked: @escaping @Sendable () -> Bool = { false },
        hasDrafts: @escaping @Sendable () throws -> Bool,
        checkpoint: @escaping @Sendable (ResetCheckpoint) throws -> Void = { _ in }
    ) {
        self.storage = adapter
        typed = TypedNames(manual)
        self.cache = DiscoveryCache(cache)
        self.checkpoint = checkpoint
        registrations = MachineRegistrations(directory: directory, storage: adapter, manual: manual, unlocked: unlocked, hasDrafts: hasDrafts)
        settlement = Settlement(storage: adapter, registrations: registrations)
    }

    package init(testing adapter: any TrustStorage, registrations: MachineRegistrations,
                 manual: any MachineStore<[String]>, cache: (any MachineCacheStorage)? = nil) {
        storage = adapter
        typed = TypedNames(manual)
        self.cache = DiscoveryCache(cache)
        self.registrations = registrations
        settlement = Settlement(storage: adapter, registrations: registrations)
        checkpoint = { _ in }
    }

    func read() throws(TrustError) -> TrustSnapshot {
        switch state() {
        case .unavailableNow: throw pendingWrite == nil && !registrationBarrier ? .unavailableNow : .published
        case .corrupt: throw .corrupt
        case .absent: return TrustSnapshot()
        case .present(let snapshot): return snapshot
        }
    }

    private func reconcile(_ write: PendingWrite, with actual: TrustContainer?) {
        // An unavailable reread is inconclusive. The pending barrier already
        // blocks use, so wait for the next successful read before reconciling.
        guard let actual else { return }
        guard actual.record == .verified(write.expected) else {
            // Do not infer publication from an error code alone.
            needsRefresh.formUnion(write.changed.union(write.release))
            return
        }
        needsRefresh.subtract(write.release)
        for id in write.clearAutomatic { failedAutomatic[id] = nil }
    }

    /// The actor holds the writer exclusion throughout replacement, reread
    /// and reconciliation. The disk version cannot authorize an opening
    /// until a later operation has completed its directory barrier.
    func save(_ value: TrustSnapshot, changed: Set<MachineID>, release: Set<MachineID> = [],
              clearAutomatic: Set<MachineID> = [],
              beforeWrite: () throws(TrustError) -> Void = {}) throws(TrustError) {
        var record = value
        record.needsRefresh = []
        // The reset already holds the registrations here, and `Settlement` asks for them after its own
        // lock. Its empty record never gets to ask.
        if !record.successions.isEmpty, !settlement.isOpen { record.successions = [:] }
        guard let bytes = try? record.encoded() else { throw .writeFailed }
        try beforeWrite()
        do { try storage.replace(bytes) }
        catch DurableFile.Failure.published {
            invalidateOpenings()
            let pending = PendingWrite(expected: bytes, changed: changed, release: release,
                                       clearAutomatic: clearAutomatic.union(release))
            pendingWrite = pending
            reconcile(pending, with: try? storage.read())
            _ = announce(.synchronizationPending)
            throw .published
        } catch TrustError.stale { throw .stale }
        catch { throw .writeFailed }
        for id in changed { versions[id] = UUID() }
    }

    /// A finished replacement leaves the record before new Options are chosen, or a later reset
    /// could not tell them from the old ones. The next write would do the same.
    func forgetSuccessions() {
        guard (try? settlement.finish()) != nil, !settlement.isOpen,
              let record = try? read(), !record.successions.isEmpty else { return }
        try? save(record, changed: [])
    }

    func readAfterBarrier() throws -> TrustContainer {
        guard let pending = pendingWrite else { return try storage.read() }
        try storage.synchronize()
        let current = try storage.read()
        reconcile(pending, with: current)
        pendingWrite = nil
        return current
    }

    /// For the row that the person touched: its login user was chosen for the machine that had the
    /// name then. A row without a mark cannot tell which one that was.
    public func begin(for machine: MachineID, scene: UUID, as mark: IdentityMark?) throws(TrustError) -> TrustAttempt {
        try active(scene)
        _ = try read()
        guard let mark else { throw .stale }
        // Before the name is registered: a late row leaves nothing behind.
        try settlement.finish()
        guard let now = try? registrations.mark(of: machine) else { throw .unavailableNow }
        guard mark.holds(now: now) else { throw .stale }
        return try begin(for: machine, scene: scene)
    }

    /// The keys saved for the Machine that a row showed. None when its name changed hands since, when
    /// the row has no mark, or when the record cannot be read.
    public func savedKeys(of machine: MachineID, as mark: IdentityMark?) -> [HostKeyBlob] {
        savedKeysIfCurrent(of: machine, as: mark) ?? []
    }

    /// Also distinguishes a registration with no readable keys from a row whose mark can no longer be confirmed.
    public func savedKeysIfCurrent(of machine: MachineID, as mark: IdentityMark?) -> [HostKeyBlob]? {
        guard let mark, (try? settlement.finish()) != nil else { return nil }
        let trust = state()
        guard let now = try? registrations.mark(of: machine), mark.holds(now: now) else { return nil }
        guard case .present(let record) = trust else { return [] }
        return record.pins[machine].map { Array($0.keys) } ?? []
    }

    /// For a name that no row showed, such as the one of a Seed.
    public func begin(for machine: MachineID, scene: UUID) throws(TrustError) -> TrustAttempt {
        try active(scene)
        _ = try read()
        do { try registrations.register([machine]) }
        catch .published { invalidateOpenings(); throw .published }
        guard let epoch = try epoch(of: machine) else { throw .unavailableNow }
        return TrustAttempt(machine: machine, epoch: epoch, scene: scene, generation: generation, search: searches)
    }

    /// For who erases or writes outside this actor and cannot wait for it in between. nil without a
    /// registration.
    public nonisolated func currentEpoch(of machine: MachineID) throws(TrustError) -> MachineEpoch? {
        try settlement.finish()
        return try registrations.lookup(machine)
    }

    /// Never the epoch of an identity that was already replaced in the trust record.
    func epoch(of machine: MachineID) throws(TrustError) -> MachineEpoch? {
        try settlement.finish()
        return try registrations.lookup(machine)
    }

    func active(_ scene: UUID) throws(TrustError) {
        guard !Task.isCancelled else { throw .cancelled }
        guard !closed.withLock({ $0.contains(scene) }) else { throw .stale }
    }

    func validate(_ attempt: TrustAttempt) throws(TrustError) {
        try active(attempt.scene)
        try validateRegistration(attempt)
    }

    func validateRegistration(_ attempt: TrustAttempt) throws(TrustError) {
        guard attempt.generation == generation, try epoch(of: attempt.machine) == attempt.epoch else {
            throw .stale
        }
    }

    func current(_ attempt: TrustAttempt) throws(TrustError) -> TrustSnapshot {
        try validate(attempt)
        let record = try read()
        guard !record.blocked(attempt.machine) else { throw .blocked }
        return record
    }

    func recheck(_ binding: Binding) throws(TrustError) -> TrustSnapshot {
        guard versions[binding.attempt.machine] == binding.version else { throw .stale }
        return try current(binding.attempt)
    }

    public func origin(of key: HostKeyBlob, for attempt: TrustAttempt) throws(TrustError) -> TrustOrigin? {
        let record = try current(attempt)
        guard let pins = record.pins[attempt.machine] else { return nil }
        guard let origin = pins[key] else { throw .mismatch(key.display) }
        return origin
    }

    func issue(_ action: Action, scene: UUID) -> UUID {
        let now = storage.instant
        grants = grants.filter { $0.value.expires > now }
        let id = UUID()
        grants[id] = Grant(scene: scene, expires: now + .seconds(300), action: action)
        return id
    }

    func consume(_ id: UUID) throws(TrustError) -> Action {
        guard let grant = grants.removeValue(forKey: id), grant.expires > storage.instant else { throw .stale }
        try active(grant.scene)
        return grant.action
    }

    public func invalidate(_ ticket: SeedTicket) { grants[ticket.id] = nil }

    public nonisolated func close(scene: UUID) async {
        markClosed(scene)
        await discardQuestions(in: scene)
    }

    // Closing a window can revoke a confirmation while the writer is reading.
    nonisolated func markClosed(_ scene: UUID) {
        closed.withLock { _ = $0.insert(scene) }
    }

    private func discardQuestions(in scene: UUID) {
        grants = grants.filter { $0.value.scene != scene }
        if firstQuestion?.scene == scene { firstQuestion = nil }
        cancelQuestions(scene: scene)
    }

    func invalidateOpenings() {
        generation = UUID()
        grants.removeAll()
        versions.removeAll()
        publication = nil
        firstQuestion = nil
        retryRequired = false
        cancelQuestions()
        emit(.reset)
    }

    /// The removal coordinator owns cleanup. Invalidate outstanding publications
    /// too, since an in-flight answer can contain this Machine as a peer.
    package func invalidateForRemoval(_ attempt: TrustAttempt) throws(TrustError) {
        try validate(attempt)
        do { try registrations.remove(attempt) }
        catch .published { invalidateOpenings(); throw .published }
        // Removing the epoch does not erase the old pins. Keep a failed
        // rotation blocked until a valid publication or atomic pin cleanup.
        dropOpenings(of: attempt.machine)
    }

    func dropOpenings(of machine: MachineID) {
        versions[machine] = UUID()
        supersedeQueries()
        publication = nil
        if firstQuestion?.machine == machine { firstQuestion = nil }
        cancelQuestions(machine: machine)
        emit(.removed(machine))
    }

    /// An answer asked for before this moment no longer has anywhere to go, nor does a search that
    /// has yet to show the key of its Seed.
    func supersedeQueries() {
        searches = UUID()
        grants = grants.filter { if case .query = $0.value.action { false } else { true } }
    }
}
