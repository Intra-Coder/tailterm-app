@testable import Access
import AccessTesting
@testable import Directory
import Foundation
@testable import Machines
import Synchronization
import Testing

/// A phone with its records, a tailnet with three Machines and a clock, all in memory.
final class World: Sendable {
    static let desk = MachineID(full("desk"))!, seed = MachineID(full("seed"))!, other = MachineID(full("other"))!
    static let deskAddress = "100.64.0.1", seedAddress = "100.64.0.2", otherAddress = "100.64.0.3"

    let storage: TrustMemory
    let trust: TrustStore
    let transport = FakeTransport()
    let clock = TestNetworkClock()
    let resolver = Resolver()
    let networks = Shared<[ObservedNetwork]?>(nil)
    /// What each address presents. Unlisted ones present `FakeKey.a`.
    let keys = Shared([World.seedAddress: FakeKey.b, World.otherAddress: FakeKey.c])
    let access: SSHAccess
    let checks = Checks()

    /// The same storage in a second World is the same phone after the app starts again.
    init(_ storage: TrustMemory = TrustMemory()) {
        self.storage = storage
        trust = makeTrust(storage)
        let keys = self.keys, networks = self.networks
        access = SSHAccess(trust: trust, resolver: resolver,
                           adapter: Watched(login: TransportLogin(dialer: transport, clock: clock.access), checks: checks),
                           networks: { networks.withLock { $0 } }, clock: clock.access)
        transport.script.login = { connection in
            connection.present(keys.withLock { $0[connection.address] } ?? FakeKey.a)
        }
    }

    func connect(_ machine: MachineID = World.desk, _ purpose: LoginPurpose = .session, _ ui: TestUI = TestUI())
        async throws(AccessError) -> AuthenticatedLink {
        try await access.connect(row(machine), purpose: purpose, ui: ui)
    }

    /// The row of the list, as the person touches it now.
    func row(_ machine: MachineID = World.desk) -> Target {
        Target(machine: machine, loginUser: "demo", mark: try? storage.registrations.mark(of: machine))
    }

    /// A failure's cause, or nil when it logged in.
    func cause(_ machine: MachineID = World.desk, _ purpose: LoginPurpose = .session, _ ui: TestUI = TestUI()) async -> AccessError? {
        do throws(AccessError) { await (try connect(machine, purpose, ui)).close() } catch { return error }
        return nil
    }

    func start(_ machine: MachineID = World.desk, _ purpose: LoginPurpose = .session, _ ui: TestUI = TestUI()) -> Task<AccessError?, Never> {
        Task { await self.cause(machine, purpose, ui) }
    }

    func pins(_ machine: MachineID = World.desk) async -> [HostKeyBlob: TrustOrigin]? {
        guard case .present(let snapshot) = await trust.state() else { return nil }
        return snapshot.pins[machine]
    }

    var last: FakeConnection { transport.connections.last! }

    /// The queue of Machines holds a turn that somebody asked for, or that many checks of the key ended
    /// without one. Only useful while it is busy.
    func untilSomethingWaitsForMachines(orChecked count: Int = .max) async {
        await until { self.trust.queue.waiting > 0 || self.checks.finished >= count }
    }

    // MARK: Seeds

    /// The answer of every Seed from now on.
    func answers(_ peers: [String: [HostKeyBlob]], from name: String = "seed") {
        let json = status(peers, from: name)
        transport.script.command = { _, channel in
            channel.send(json)
            channel.finish(.exited(0))
        }
    }

    @discardableResult
    func ask(_ name: String = "seed", retry: Bool = false, _ ui: TestUI = TestUI()) async throws(AccessError) -> TrustSnapshot {
        try await access.status(Seed(name: full(name), loginUser: "alex"), retry: retry, ui: ui)
    }

    // MARK: What the owner does elsewhere

    func remove(_ machine: MachineID) async throws {
        try await trust.invalidateForRemoval(try await trust.begin(for: machine, scene: UUID()))
    }

    func reset() async throws {
        storage.fault = .authentication
        let consent = try await trust.requestReset(scene: UUID()) { _ in true }
        try await trust.reset(consent)
    }

    func confirmReplacement(_ machine: MachineID) async throws {
        let consent = try await trust.requestReplacement(try await trust.begin(for: machine, scene: UUID()), drafts: { _, _ in false }) { _ in true }
        try await trust.replaceIdentity(consent) { _, _ in false }
    }
}

/// The tailnet of these tests, for a name without one.
func full(_ name: String) -> String { name.contains(".") ? name : name + ".lab.ts.net" }

func status(_ peers: [String: [HostKeyBlob]], from name: String) -> String {
    let rows = peers.map { peer, keys in
        let lines = keys.map { "\"ssh-ed25519 \(Data($0.bytes).base64EncodedString())\"" }.joined(separator: ",")
        return "\"\(peer)\":{\"DNSName\":\"\(full(peer)).\",\"OS\":\"linux\",\"TailscaleIPs\":[\"100.64.0.1\"],\"sshHostKeys\":[\(lines)]}"
    }
    return "{\"Self\":{\"DNSName\":\"\(full(name)).\",\"OS\":\"linux\",\"TailscaleIPs\":[\"100.64.0.2\"]},\"Peer\":{\(rows.joined(separator: ","))}}"
}

/// A value that a script reads while the test changes it.
final class Shared<Value: Sendable>: Sendable {
    private let value: Mutex<Value>
    init(_ value: Value) { self.value = Mutex(value) }
    func withLock<Result: Sendable>(_ work: (inout Value) -> Result) -> Result { value.withLock { work(&$0) } }
}

/// The checks of the key in one World. What must not happen has a moment after which it cannot: the
/// check is over, or the window has heard everything that was on its way.
final class Checks: Sendable {
    private let state = Mutex((finished: 0, cancelled: 0, notes: [DispatchQueue]()))
    var finished: Int { state.withLock { $0.finished } }
    /// The end of the connection reached a check under way.
    var cancelled: Int { state.withLock { $0.cancelled } }

    func delivered() async {
        for queue in state.withLock({ $0.notes }) { await withCheckedContinuation { turn in queue.async { turn.resume() } } }
    }

    fileprivate func began(_ checks: any LoginChecks) {
        if let attempt = checks as? LoginAttempt { state.withLock { $0.notes.append(attempt.notes) } }
    }
    fileprivate func finish() { state.withLock { $0.finished += 1 } }
    fileprivate func cancel() { state.withLock { $0.cancelled += 1 } }
}

private struct Watched: SSHAdapter {
    let login: TransportLogin, checks: Checks

    func login(_ peer: TailnetPeer, user: String, purpose: LoginPurpose, algorithms: HostAlgorithms,
               checks attempt: any LoginChecks) async throws(AccessError) -> AuthenticatedLink {
        checks.began(attempt)
        return try await login.login(peer, user: user, purpose: purpose, algorithms: algorithms,
                                     checks: Watch(attempt: attempt, checks: checks))
    }

    private struct Watch: LoginChecks {
        let attempt: any LoginChecks, checks: Checks

        func banner(_ raw: [UInt8]) { attempt.banner(raw) }
        func verify(_ presented: HostKeyBlob, over: @escaping @Sendable () -> AccessError?) async throws(AccessError) {
            defer { checks.finish() }
            let failure = await withTaskCancellationHandler { () async -> AccessError? in
                do throws(AccessError) { try await attempt.verify(presented, over: over) } catch { return error }
                return nil
            } onCancel: { checks.cancel() }
            if let failure { throw failure }
        }
    }
}

/// Turns the executor until it holds. Nothing here waits for time to pass.
func until(_ condition: @Sendable () async -> Bool) async {
    while !(await condition()) { await Task.yield() }
}

extension FakeConnection {
    var released: Bool { closeCalls > 0 && blockedCalls == 0 }
}

final class Resolver: AddressResolver {
    private let state = Mutex((calls: [String](), hangs: false, answers: [
        World.desk.name: [World.deskAddress], World.seed.name: [World.seedAddress], World.other.name: [World.otherAddress],
    ]))
    var calls: [String] { state.withLock { $0.calls } }
    var hangs: Bool {
        get { state.withLock { $0.hangs } }
        set { state.withLock { $0.hangs = newValue } }
    }
    subscript(name: String) -> [String] {
        get { state.withLock { $0.answers[full(name)] ?? [] } }
        set { state.withLock { $0.answers[full(name)] = newValue } }
    }
    /// How the device completes a name without a tailnet.
    func short(_ name: String, _ found: [String]) { state.withLock { $0.answers[name] = found } }
    func addresses(for name: String) async throws -> [IPAddress] {
        state.withLock { $0.calls.append(name) }
        // Never answers, not even to cancellation.
        if hangs { await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in } }
        return state.withLock { $0.answers[name] ?? [] }.map { IPAddress(literal: $0)! }
    }
}

/// A question that stays open until the test taps.
final class Tap: Sendable {
    let answer = Promise<Bool>()
    var ui: TestUI { TestUI { [answer] in await answer.value() ?? false } }
}

/// A window whose `progress` does not return until released.
final class SlowUI: AccessUI, @unchecked Sendable {
    let scene = UUID()
    private let lock = NSCondition()
    private var held = false, released = false
    private let accepts: Bool
    private let pages = Mutex(0)
    /// How many pages of Approval reached it.
    var approvals: Int { pages.withLock { $0 } }

    init(accepts: Bool = false) { self.accepts = accepts }

    var isHeld: Bool {
        lock.lock()
        defer { lock.unlock() }
        return held
    }
    func release() {
        lock.lock()
        defer { lock.unlock() }
        released = true
        lock.broadcast()
    }
    func progress(_ stage: AccessStage, attempt: AttemptID) {
        lock.lock()
        defer { lock.unlock() }
        held = true
        while !released { lock.wait() }
    }
    func approval(_ url: ApprovalURL, attempt: AttemptID) { pages.withLock { $0 += 1 } }
    func confirm(_ key: HostKey, for machine: MachineID, attempt: AttemptID) async -> Bool { accepts }
    func confirmSeed(_ prompt: SeedPrompt, attempt: AttemptID) async -> Bool { false }
}

// MARK: Machines in memory. The only place that builds a TrustStore.

func makeTrust(_ storage: TrustMemory) -> TrustStore {
    let store = TrustStore(testing: storage, registrations: storage.registrations, manual: Memory())
    return MachineStores(trust: store, recent: Memory(), options: Memory(), seeds: Memory()).trust
}

final class Memory<Value: Sendable>: MachineStore {
    private let value = Mutex<Value?>(nil)
    func load() -> Value? { value.withLock { $0 } }
    func save(_ newValue: Value) { value.withLock { $0 = newValue } }
}

final class TrustMemory: TrustStorage {
    enum Fault { case locked, authentication }
    private let state = Mutex((record: Data?.none, fault: Fault?.none, failWrites: false))
    let registrations = MachineRegistrations(store: Memory<Data>())
    func synchronize() {}
    /// Runs inside each write.
    let reading = Shared<@Sendable () -> Void>({})
    let writing = Shared<@Sendable () -> Void>({})

    var fault: Fault? {
        get { state.withLock { $0.fault } }
        set { state.withLock { $0.fault = newValue } }
    }
    var failWrites: Bool {
        get { state.withLock { $0.failWrites } }
        set { state.withLock { $0.failWrites = newValue } }
    }
    var now: Date { Date(timeIntervalSince1970: 0) }
    var instant: ContinuousClock.Instant { .now }

    func read() throws -> TrustContainer {
        reading.withLock { $0 }()
        let (record, fault, _) = state.withLock { $0 }
        if fault == .locked { throw StorageFailure.load }
        return TrustContainer(
            marker: record != nil,
            record: fault == .authentication ? .damaged : record.map(TrustContainer.Record.verified) ?? .missing,
            integrityKey: record != nil, matchesInstallation: true, contentIdentity: Data())
    }
    func discardOrphan() {}
    func replace(_ value: Data) throws {
        if failWrites { throw StorageFailure.save }
        writing.withLock { $0 }()
        state.withLock {
            $0.record = value
            $0.fault = nil
        }
    }
}
