#if TAILTERMTEST && targetEnvironment(simulator)
import Access
import Foundation
import Machines
import Synchronization
import TransportBridge

/// The fictional Machines whose connections go to the test server that check.sh runs on this Mac.
/// This file exists only in the test build for the simulator.
enum TestServer {
    static let machines = [
        "aurora": "open", "brisa": "changing", "cedro": "refused", "duna": "policy", "eco": "approval", "fiorde": "down",
        "gaivota": "shell",
    ]

    static let ports: [String: Int32] = {
        let text = ProcessInfo.processInfo.environment["TAILTERM_TEST_PORTS"] ?? ""
        return (try? JSONDecoder().decode([String: Int32].self, from: Data(text.utf8))) ?? [:]
    }()

    /// 100.90.20.1 onwards, by name. Never an address of a real tailnet: nothing is sent there.
    static func address(_ machine: String) -> String? {
        // A test of the screen types the address of a Machine, and it has to be one of the example ones.
        if machine == "gaivota", ProcessInfo.processInfo.arguments.contains("-sample-shell-address") { return "100.64.0.1" }
        return machines.keys.sorted().firstIndex(of: machine).map { "100.90.20.\($0 + 1)" }
    }

    static var isOn: Bool { dialer != nil }

    static let dialer: TestDialer? = ports.isEmpty ? nil : TestDialer(ports: Dictionary(uniqueKeysWithValues:
        machines.compactMap { name, behaviour in
            let selected = ProcessInfo.processInfo.arguments.contains("-test-files-server") && name == "brisa"
                ? "files-changing" : behaviour
            guard let address = address(name), let port = ports[selected] else { return nil }
            return (address, port)
        }))

    /// With `-sample-homonym`, the list has the same names in another tailnet from the first login on.
    private static let moved = LockedFlag(false)
    private static let answered = LockedFlag(false)
    /// With `-sample-homonym-returns`, only the first answer after that login leaves the opened Machine
    /// out. The next ones have it beside its homonym.
    private static var tailnets: [String] {
        guard moved.value else { return ["exemplo"] }
        let returns = answered.value && ProcessInfo.processInfo.arguments.contains("-sample-homonym-returns")
        answered.value = true
        return returns ? ["exemplo", "outra"] : ["outra"]
    }
    /// With `-sample-late-damage`, the identities cannot be verified from the first search after a login on.
    private static let connected = LockedFlag(false)
    static func resolved() async {
        connected.value = true
        await move()
    }
    private static func move() async {
        guard ProcessInfo.processInfo.arguments.contains("-sample-homonym"), !moved.value else { return }
        moved.value = true
        await MachineServices.process.value.list.refresh()
    }

    /// The answer of an invented Seed. The list shows only Machines that publish some key, but this
    /// one goes to no trust, so each Machine is a first contact.
    static let list: MachineList.Query = { _ in
        if connected.value, !TestTrustStorage.isDamaged.value, ProcessInfo.processInfo.arguments.contains("-sample-late-damage") {
            TestTrustStorage.isDamaged.value = true
            // Once, and not waited for: it asks this same list.
            Task { @MainActor in DeviceEvents.shared.changed() }
        }
        var peers = [String: [String: Any]]()
        for tailnet in tailnets {
            for name in machines.keys {
                peers[name + "-" + tailnet] = ["DNSName": "\(name).\(tailnet).ts.net.", "OS": "linux", "Online": true,
                                               "TailscaleIPs": [address(name)!], "sshHostKeys": ["example"]]
            }
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["Self": [:], "Peer": peers]), as: UTF8.self)
    }
}

/// The production Access over the test server: only the network around it is invented.
enum TestComposition {
    private struct QueryResolver: AddressResolver {
        func addresses(for name: String) async throws -> [IPAddress] {
            await TestEvents.waitForSettings()
            let address = name == "birch.example.ts.net" ? "100.64.0.5" : "100.64.0.1"
            return [IPAddress(literal: address)!]
        }
    }

    static func queryAccess(trust: TrustStore) -> SSHAccess? {
        guard let port = TestServer.ports["shell"] else { return nil }
        let addresses = ["100.64.0.1", "100.64.0.2", "100.64.0.3", "100.64.0.5",
                         "100.64.0.7", "100.64.0.8", "100.64.0.9"]
        var ports = Dictionary(uniqueKeysWithValues: addresses.map { ($0, port) })
        if ProcessInfo.processInfo.arguments.contains("-sample-approvals") {
            ports["100.64.0.1"] = TestServer.ports["list-approval"]
            ports["100.64.0.5"] = TestServer.ports["approval"]
        }
        return SSHAccess(trust: trust, resolver: QueryResolver(), dialer: TestDialer(ports: ports), networks: { nil })
    }

    static func access(trust: TrustStore) -> (any Access)? {
        TestServer.dialer.map { dialer in
            SSHAccess(trust: trust, resolver: TestResolver(), dialer: dialer,
                      networks: { [ObservedNetwork(vpn: true, routes: [IPRoute("100.64.0.0", prefix: 10)!])] })
        }
    }

    private struct TestResolver: AddressResolver {
        func addresses(for name: String) async throws -> [IPAddress] {
            await TestServer.resolved()
            let short = String(name.prefix { $0 != "." })
            return TestServer.address(short).flatMap(IPAddress.init(literal:)).map { [$0] } ?? []
        }
    }
}

/// Keeps the trust in memory, for one run of the app. Every run starts with no known identity.
final class TestTrustStorage: TrustStorage, RegistrationProtection {
    static let isDamaged = LockedFlag(false)
    private let registrations: DeviceStorage?
    private let saved = Mutex<(record: Data?, revision: UInt8)>((nil, 0))

    /// The registrations stay on the device, as in the product. Without one they are a file of the test.
    init(registrations: DeviceStorage? = nil) { self.registrations = registrations }

    func sealRegistrations(_ bytes: Data) throws -> Data { try registrations?.sealRegistrations(bytes) ?? bytes }
    func openRegistrations(_ bytes: Data) throws -> Data? {
        guard let registrations else { return bytes }
        return try registrations.openRegistrations(bytes)
    }

    func read() -> TrustContainer {
        saved.withLock {
            TrustContainer(marker: $0.record != nil, record: Self.isDamaged.value ? .damaged : $0.record.map { .verified($0) } ?? .missing,
                           integrityKey: $0.record != nil, matchesInstallation: true, contentIdentity: Data([$0.revision]))
        }
    }

    func discardOrphan() {}
    func synchronize() {}

    func replace(_ value: Data) {
        saved.withLock { $0 = (value, $0.revision &+ 1) }
    }
}
#endif
