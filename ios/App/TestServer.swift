#if TAILTERMTEST && targetEnvironment(simulator)
import Access
import Foundation
import Machines
import SwiftUI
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
        machines.keys.sorted().firstIndex(of: machine).map { "100.90.20.\($0 + 1)" }
    }

    static var isOn: Bool { dialer != nil }

    static let dialer: TestDialer? = ports.isEmpty ? nil : TestDialer(ports: Dictionary(uniqueKeysWithValues:
        machines.compactMap { name, behaviour in
            guard let address = address(name), let port = ports[behaviour] else { return nil }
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

/// XCTest can neither open nor close a window of the app. With `-sample-windows`, a second one opens
/// when the first asks about an identity, and the one that Mostrar brought forward then closes. With
/// `-sample-windows-removal`, it opens when the first asks about Remover, and closes after it removed.
@MainActor
enum TestWindows {
    private static let isOn = ProcessInfo.processInfo.arguments.contains("-sample-windows")
    private static let removes = ProcessInfo.processInfo.arguments.contains("-sample-windows-removal")
    private static var opened = false
    private static var first: Set<String> = []

    static func asked() { if isOn { open() } }
    static func removing() { if removes { open() } }

    static func removed() {
        guard removes else { return }
        Task {
            // Long enough to see what the first window says, and to answer it when both are in sight.
            try? await Task.sleep(for: .seconds(10))
            for session in UIApplication.shared.openSessions where !first.contains(session.persistentIdentifier) {
                UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
            }
        }
    }

    private static func open() {
        guard !opened else { return }
        opened = true
        first = Set(UIApplication.shared.openSessions.map(\.persistentIdentifier))
        Task {
            try? await Task.sleep(for: .seconds(1))
            UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(role: .windowApplication, userActivity: nil, options: nil), errorHandler: nil)
        }
    }

    static func shown(_ session: UISceneSession) {
        guard isOn else { return }
        Task {
            try? await Task.sleep(for: .seconds(5))
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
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

/// Stands in for the Tailscale page. It loads nothing: the test decides through the server.
struct TestApprovalPage: View {
    let close: (_ failed: Bool) -> Void

    var body: some View {
        NavigationStack {
            ContentUnavailableView("Página de exemplo", systemImage: "globe",
                                   description: Text("No aparelho, aqui abre a página do Tailscale."))
                .background(Color("Surface"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Fechar") { close(false) }.accessibilityIdentifier("approval-page-close")
                    }
                }
        }
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-sample-page-fails") { close(true) }
        }
    }
}
#endif
