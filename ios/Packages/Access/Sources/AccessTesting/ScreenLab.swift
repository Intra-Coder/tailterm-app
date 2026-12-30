import Access
import Foundation
@testable import Machines
import Synchronization

/// A visit through the real login and trust store with no disk or network.
public struct ScreenLab: Sendable {
    public enum Identity { case missing, automatic, touched, published, changed }
    public let machine: Machine
    public let transport = FakeTransport()
    public let ui = TestUI()
    public let access: SSHAccess
    public let resolver: ScreenResolver
    private let trust: TrustStore

    public init(_ identity: Identity = .touched, name: String = "desk", clock: AccessClock = .system,
                networks: [ObservedNetwork]? = nil, resolving: @escaping @Sendable () async -> Void = {}) {
        resolver = ScreenResolver(resolving: resolving)
        let id = MachineID(name)!
        var machine = Machine(manual: id)
        machine.options = MachineOptions(loginUser: "visitor")
        let registrations = MachineRegistrations(store: Memory<Data>())
        // The row of the list, as the person touches it now.
        machine.mark = try! registrations.mark(of: id)
        self.machine = machine
        var record = TrustSnapshot()
        let seed = MachineID("seed")!
        var origin = TrustOrigin()
        switch identity {
        case .missing: break
        case .automatic: origin.automaticSource = seed
        case .touched, .changed: origin.touched = true
        case .published: origin.publishedBy = seed
        }
        if identity != .missing {
            record.pins[id] = [identity == .changed ? FakeKey.b : FakeKey.a: origin]
        }
        let trust = TrustStore(testing: Record(try! JSONEncoder().encode(TrustWire(record))), registrations: registrations,
                               manual: Memory<[String]>())
        self.trust = trust
        access = SSHAccess(trust: trust, resolver: resolver, dialer: transport, networks: { networks }, clock: clock)
    }

    /// How many attempts and links still listen to the trust.
    public var listeners: Int { TrustObservation.count(for: trust) }

    /// Removes the Machine. On return, the logins and links under way have recorded it.
    public func withdrawTrust() async throws {
        try await trust.invalidateForRemoval(try await trust.begin(for: MachineID(machine.name)!, scene: UUID()))
    }
}

public final class ScreenResolver: AddressResolver {
    private let resolving: @Sendable () async -> Void
    init(resolving: @escaping @Sendable () async -> Void) { self.resolving = resolving }

    private let names = Mutex<[String]>([])
    private let answers = Mutex(["100.64.0.1"])
    public var calls: [String] { names.withLock { $0 } }
    public func set(_ addresses: [String]) { answers.withLock { $0 = addresses } }
    public func addresses(for name: String) async throws -> [IPAddress] {
        names.withLock { $0.append(name) }
        await resolving()
        return answers.withLock { $0.compactMap(IPAddress.init(literal:)) }
    }
}

private final class Memory<Value: Sendable>: MachineStore {
    private let value = Mutex<Value?>(nil)
    func load() -> Value? { value.withLock { $0 } }
    func save(_ newValue: Value) { value.withLock { $0 = newValue } }
}

private final class Record: TrustStorage {
    private let value: Mutex<Data>
    init(_ initial: Data) { value = Mutex(initial) }
    func read() throws -> TrustContainer {
        TrustContainer(marker: true, record: .verified(value.withLock { $0 }), integrityKey: true,
                       matchesInstallation: true, contentIdentity: Data())
    }
    func discardOrphan() {}
    func replace(_ newValue: Data) throws { value.withLock { $0 = newValue } }
}
