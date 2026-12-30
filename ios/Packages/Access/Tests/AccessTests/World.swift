@testable import Access
import AccessTesting
@testable import Directory
import Foundation
@testable import Machines
import Synchronization
import Testing

/// A phone with its records, a tailnet with three Machines and a clock, all in memory.
final class World: Sendable {
    static let desk = MachineID("desk")!, seed = MachineID("seed")!, other = MachineID("other")!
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

    /// The same storage in a second World is the same phone after the app starts again.
    init(_ storage: TrustMemory = TrustMemory()) {
        self.storage = storage
        trust = makeTrust(storage)
        let keys = self.keys, networks = self.networks
        access = SSHAccess(trust: trust, resolver: resolver, dialer: transport,
                           networks: { networks.withLock { $0 } }, clock: clock.access)
        transport.script.login = { connection in
            connection.present(keys.withLock { $0[connection.address] } ?? FakeKey.a)
        }
    }

    func connect(_ machine: MachineID = World.desk, _ purpose: LoginPurpose = .session, _ ui: TestUI = TestUI())
        async throws(AccessError) -> AuthenticatedLink {
        try await access.connect(Target(machine: machine, loginUser: "alex"), purpose: purpose, ui: ui)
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
        try await access.status(Seed(name: name), retry: retry, ui: ui)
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
        let consent = try await trust.requestReplacement(try await trust.begin(for: machine, scene: UUID())) { _ in true }
        try await trust.replaceIdentity(consent)
    }
}

func status(_ peers: [String: [HostKeyBlob]], from name: String) -> String {
    let rows = peers.map { peer, keys in
        let lines = keys.map { "\"ssh-ed25519 \(Data($0.bytes).base64EncodedString())\"" }.joined(separator: ",")
        return "\"\(peer)\":{\"DNSName\":\"\(peer).lab.ts.net.\",\"OS\":\"linux\",\"TailscaleIPs\":[\"100.64.0.1\"],\"sshHostKeys\":[\(lines)]}"
    }
    return "{\"Self\":{\"DNSName\":\"\(name).lab.ts.net.\",\"OS\":\"linux\",\"TailscaleIPs\":[\"100.64.0.2\"]},\"Peer\":{\(rows.joined(separator: ","))}}"
}

/// A value that a script reads while the test changes it.
final class Shared<Value: Sendable>: Sendable {
    private let value: Mutex<Value>
    init(_ value: Value) { self.value = Mutex(value) }
    func withLock<Result: Sendable>(_ work: (inout Value) -> Result) -> Result { value.withLock { work(&$0) } }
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
        "desk": [World.deskAddress], "seed": [World.seedAddress], "other": [World.otherAddress],
    ]))
    var calls: [String] { state.withLock { $0.calls } }
    var hangs: Bool {
        get { state.withLock { $0.hangs } }
        set { state.withLock { $0.hangs = newValue } }
    }
    subscript(name: String) -> [String] {
        get { state.withLock { $0.answers[name] ?? [] } }
        set { state.withLock { $0.answers[name] = newValue } }
    }
    func addresses(for name: String) async throws -> [IPAddress] {
        state.withLock { $0.calls.append(name) }
        // Never answers, not even to cancellation.
        if hangs { await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in } }
        return self[name].map { IPAddress(literal: $0)! }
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
    func approval(_ url: ApprovalURL, attempt: AttemptID) {}
    func confirm(_ key: HostKey, for machine: MachineID, attempt: AttemptID) async -> Bool { false }
    func confirmSeed(_ prompt: SeedPrompt, attempt: AttemptID) async -> Bool { false }
}

// MARK: Machines in memory. The only place that builds a TrustStore.

func makeTrust(_ storage: TrustMemory) -> TrustStore {
    TrustStore(testing: storage, registrations: storage.registrations, manual: Memory())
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
        state.withLock {
            $0.record = value
            $0.fault = nil
        }
    }
}
