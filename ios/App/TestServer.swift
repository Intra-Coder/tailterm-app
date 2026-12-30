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
    ]

    static let ports: [String: Int32] = {
        let text = ProcessInfo.processInfo.environment["TAILTERM_TEST_PORTS"] ?? ""
        return (try? JSONDecoder().decode([String: Int32].self, from: Data(text.utf8))) ?? [:]
    }()

    /// 100.90.20.1 onwards, by name. Never an address of a real tailnet: nothing is sent there.
    static func address(_ machine: String) -> String? {
        machines.keys.sorted().firstIndex(of: machine).map { "100.90.20.\($0 + 1)" }
    }

    static var isOn: Bool { dialer != nil }

    static let dialer: TestDialer? = ports.isEmpty ? nil : TestDialer(ports: Dictionary(uniqueKeysWithValues:
        machines.compactMap { name, behaviour in
            guard let address = address(name), let port = ports[behaviour] else { return nil }
            return (address, port)
        }))

    /// The answer of an invented Seed. The list shows only Machines that publish some key, but this
    /// one goes to no trust, so each Machine is a first contact.
    static let list: MachineList.Query = { _ in
        var peers = [String: [String: Any]]()
        for name in machines.keys {
            peers[name] = ["DNSName": name + ".exemplo.ts.net.", "OS": "linux", "Online": true,
                           "TailscaleIPs": [address(name)!], "sshHostKeys": ["example"]]
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["Self": [:], "Peer": peers]), as: UTF8.self)
    }
}

/// The production Access over the test server: only the network around it is invented.
enum TestComposition {
    static func access(trust: TrustStore) -> (any Access)? {
        TestServer.dialer.map { dialer in
            SSHAccess(trust: trust, resolver: TestResolver(), dialer: dialer,
                      networks: { [ObservedNetwork(vpn: true, routes: [IPRoute("100.64.0.0", prefix: 10)!])] })
        }
    }

    private struct TestResolver: AddressResolver {
        func addresses(for name: String) async throws -> [IPAddress] {
            let short = String(name.prefix { $0 != "." })
            return TestServer.address(short).flatMap(IPAddress.init(literal:)).map { [$0] } ?? []
        }
    }
}

/// Keeps the trust in memory, for one run of the app. Every run starts with no known identity.
final class TestTrustStorage: TrustStorage, RegistrationProtection {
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
            TrustContainer(marker: $0.record != nil, record: $0.record.map { .verified($0) } ?? .missing,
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
