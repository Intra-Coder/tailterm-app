import SwiftUI

extension View {
    @MainActor
    @ViewBuilder
    func presentingRemoteScreenExample() -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-sample-remote-screen") { RemoteScreenExample() }
        else { self }
        #else
        self
        #endif
    }
}

#if DEBUG
import Access
import Foundation
import Machines
import PrivateRoute
import RemoteScreen
import Synchronization

struct RemoteScreenExample: View {
    private let scenario = ProcessInfo.processInfo.environment["TAILTERM_REMOTE_CASE"] ?? ""
    @State private var demo: RemoteDemo?
    @State private var left = false
    @State private var unavailable = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if left {
                Text("Tela remota fechada")
            } else if let demo {
                VStack(spacing: 0) {
                    RemoteScreenWindow(scene: demo.scene) { _, close in
                        AnyView(demo.approvalPage(close))
                    }
                    if demo.scene.stage != .ended && ProcessInfo.processInfo.arguments.contains("-remote-screen-controls") {
                        demo.controls
                    }
                }
                .onChange(of: phase) { _, value in
                    if value == .background && scenario == "approval-away" {
                        Task { @MainActor in demo.network.approve() }
                    }
                }
            } else if unavailable {
                Text("Não foi possível abrir o exemplo da Tela remota.")
            } else {
                ProgressView()
            }
        }
        .frame(width: ProcessInfo.processInfo.environment["TAILTERM_WIDTH"].flatMap(Int.init).map { CGFloat($0) })
        .preferredColorScheme(scheme)
        .dynamicTypeSize(ProcessInfo.processInfo.arguments.contains("-large-sample") ? .accessibility5 : .large)
        .task {
            if demo == nil {
                demo = await RemoteDemo(scenario: scenario) { left = true }
                unavailable = demo == nil
            }
        }
    }

    private var scheme: ColorScheme? {
        switch ProcessInfo.processInfo.environment["TAILTERM_THEME"] {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }
}

@MainActor private final class RemoteDemo {
    let scene: RemoteScreenScene
    let network: RemoteDemoNetwork

    init?(scenario: String, back: @escaping @MainActor () -> Void) async {
        let demoNetwork = RemoteDemoNetwork(scenario)
        let id = MachineID("cedro")!
        let storage = RemoteDemoTrust()
        let manual = RemoteDemoMemory<[String]>()
        guard let directory = await Self.fixtureDirectory() else { return nil }
        let trust = TrustStore.shared(storage: storage, directory: directory, manual: manual, cache: RemoteDemoCache(),
                                      unlocked: { true }, hasDrafts: { false })
        // Start from an empty installation so the registration ledger comes before the sample pins.
        guard (try? await trust.begin(for: id, scene: UUID())) != nil else { return nil }
        storage.install(scenario)
        manual.save([id.name])
        let stores = MachineStores(trust: trust, recent: RemoteDemoMemory<[MachineID]>(),
                                   options: RemoteDemoMemory<[MachineID: MachineOptions]>(), seeds: RemoteDemoMemory<[String]>())
        let list = await MachineList.shared(stores: stores) { _ in nil }
        guard let machine = (await list.state).added.first else { return nil }
        let access = SSHAccess(trust: trust, resolver: demoNetwork, dialer: demoNetwork, networks: {
            [ObservedNetwork(vpn: true, routes: [IPRoute("100.64.0.0", prefix: 10)!])]
        })
        let identityWindow = UUID()
        let actions = RemoteScreenActions(back: back, openSession: back, openTailscale: {},
                                          vpn: { demoNetwork.vpn }, identity: {
            guard case .present(let stored) = await trust.state(), let keys = stored.pins[id], !keys.isEmpty else { return nil }
            let displayed = keys.keys.map(\.display).sorted { $0.fingerprint < $1.fingerprint }
            return RemoteIdentity(keys: displayed) {
                if scenario == "identity-changed" { return .changed }
                if scenario == "identity-failed" { return .failed }
                guard case .present(let current) = await trust.state(), current.pins[id] == keys,
                      keys.count == 1, let key = keys.keys.first else { return .changed }
                do throws(TrustError) {
                    let attempt = try await trust.begin(for: id, scene: identityWindow, as: machine.mark)
                    let grant = try await trust.requestIdentityConfirmation(attempt, key: key) { prompt in
                        prompt.key == key.display
                    }
                    try await trust.confirmIdentity(grant)
                    return .confirmed
                } catch {
                    return error == .writeFailed ? .failed : .changed
                }
            }
        })
        let route = PrivateRoute(access: access)
        let source: RemoteScreenSource
        switch scenario {
        case "timeout": source = RemoteScreenSource(failure: .timeout)
        case "removed": source = RemoteScreenSource(failure: .access(.machineRemoved))
        case "replaced": source = RemoteScreenSource(failure: .access(.identityReplaced))
        case "interrupted": source = RemoteScreenSource(failure: .access(.cancelled))
        default: source = RemoteScreenSource(route: route)
        }
        scene = RemoteScreenScene(machine: machine, source: source, actions: actions)
        network = demoNetwork
    }

    private static func fixtureDirectory() async -> URL? {
        await withCheckedContinuation { result in
            DispatchQueue.global().async {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                    result.resume(returning: folder)
                } catch { result.resume(returning: nil) }
            }
        }
    }

    func approvalPage(_ close: @escaping (Bool) -> Void) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Página de exemplo").font(.title2.bold())
                Button("Aprovar") { self.network.approve() }.remoteTarget()
                Button("Negar") { self.network.deny() }.remoteTarget()
                Button("Expirar") { self.network.end(.loginTimeout) }.remoteTarget()
                Button("Interromper") { self.network.end(.dropped) }.remoteTarget()
                Button("Falha na página") { close(true) }.remoteTarget()
                Button("Fechar") { close(false) }.remoteTarget()
            }
            .padding(24)
        }
    }

    var controls: some View {
        ScrollView(.horizontal) {
            HStack {
                if self.scene.stage == .password {
                    Button("Continuar exemplo") {
                        // This peer accepts any response. Only the app process handles the field.
                        self.scene.password = String(repeating: "x", count: 1)
                        self.scene.submit()
                    }.remoteTarget()
                }
                if self.scene.stage == .verifying {
                    Button("Responder") { self.network.releaseProbe() }.remoteTarget()
                }
                if self.scene.stage == .live {
                    Button("Aguardar escrita") {
                        self.network.holdWrites()
                        self.scene.control?.handle(.edit(.commit("exemplo")))
                    }.remoteTarget()
                }
                if self.scene.stage == .live {
                    Button("Aguardar setas") {
                        self.network.holdWrites()
                        self.scene.control?.handle(.edit(.control(.left)))
                    }.remoteTarget()
                    Button("Compor exemplo") { self.scene.control?.handle(.edit(.compose("abc"))) }.remoteTarget()
                    Button("Descartar composição") { self.scene.control?.handle(.focusLost) }.remoteTarget()
                }
                Button("Interromper conexão") {
                    self.network.drop()
                }.remoteTarget()
                Button("Trocar chave") { self.network.changeKey() }.remoteTarget()
            }
            .padding(.horizontal, 12)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("remote-example-controls")
    }
}

private final class RemoteDemoMemory<Value: Sendable>: MachineStore {
    private let value: Mutex<Value?>
    init(_ initial: Value? = nil) { value = Mutex(initial) }
    func load() -> Value? { value.withLock { $0 } }
    func save(_ newValue: Value) { value.withLock { $0 = newValue } }
}

private struct RemoteDemoCache: MachineCacheStorage {
    func load() -> MachineCache? { nil }
    func save(_ value: MachineCache) {}
    func remove() {}
}

private final class RemoteDemoTrust: TrustStorage, RegistrationProtection {
    private let record = Mutex<Data?>(nil)

    func install(_ scenario: String) {
        let touched = scenario != "automatic" && scenario != "identity-changed" && scenario != "identity-failed"
        let blob = Data(RemoteDemoNetwork.key).base64EncodedString()
        let automatic = touched ? "" : #","automatic":"seed""#
        let pins = scenario == "identity-missing" ? "{}" :
            #"{"cedro":[{"blob":"\#(blob)","touched":\#(touched),"confirmed":false\#(automatic)}]}"#
        let sample = Data(#"{"version":1,"rows":[],"pins":\#(pins),"alerts":{},"malformed":[],"links":{},"successions":{},"cited":[]}"#.utf8)
        record.withLock { $0 = sample }
    }

    func read() -> TrustContainer {
        record.withLock {
            TrustContainer(marker: $0 != nil, record: $0.map(TrustContainer.Record.verified) ?? .missing,
                           integrityKey: $0 != nil, matchesInstallation: true, contentIdentity: $0 ?? Data())
        }
    }

    func discardOrphan() {}
    func sealRegistrations(_ bytes: Data) throws -> Data { bytes }
    func openRegistrations(_ bytes: Data) throws -> Data? { bytes }
    func replace(_ value: Data) { record.withLock { $0 = value } }
}

private final class RemoteDemoNetwork: SSHDialer, AddressResolver {
    static let key = [UInt8(0), 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: 1, count: 32)
    let scenario: String
    private let current = Mutex<RemoteDemoSSH?>(nil)
    private let vpnStatus = Mutex(VPNRoute.present)
    var vpn: VPNRoute { vpnStatus.withLock { $0 } }

    init(_ scenario: String) { self.scenario = scenario }

    func addresses(for name: String) async throws -> [IPAddress] { [IPAddress(literal: "100.64.0.7")!] }

    func connection(to literal: String, forwardPort: UInt16) throws(SSHCode) -> any SSHConnection {
        let ssh = RemoteDemoSSH(scenario, port: forwardPort)
        current.withLock { $0 = ssh }
        return ssh
    }

    func approve() { current.withLock { $0 }?.approve() }
    func deny() { current.withLock { $0 }?.publish(.banner(Array("tailscale: access denied".utf8))) }
    func releaseProbe() { current.withLock { $0 }?.releaseProbe() }
    func holdWrites() { current.withLock { $0 }?.channel.holdWrites() }
    func end(_ code: SSHCode) { current.withLock { $0 }?.end(code) }
    func changeKey() { current.withLock { $0 }?.changeKey() }

    func drop() {
        if scenario == "route" { vpnStatus.withLock { $0 = .absent } }
        end(.dropped)
    }
}

/// Access runs the blocking transport methods on its own queues. The fixture shares no
/// external resources. Closing interrupts each wait, as on the real transport.
private final class RemoteDemoSSH: SSHConnection, @unchecked Sendable {
    let channel: RemoteDemoRFB
    private let scenario: String
    private let port: UInt16
    private let lock = NSCondition()
    private var events: [SSHEvent] = []
    private var failure: SSHCode?
    private var loggedIn = false
    private var probing: Bool

    init(_ scenario: String, port: UInt16) {
        self.scenario = scenario
        self.port = port
        probing = scenario == "approval-away"
        channel = RemoteDemoRFB(scenario)
    }

    func preferHostKey(_ blob: [UInt8]) throws(SSHCode) {}
    func connect() throws(SSHCode) {
        lock.lock()
        defer { lock.unlock() }
        while scenario == "waiting", failure == nil { lock.wait() }
        if let failure { throw failure }
    }

    func login(user: String) throws(SSHCode) {
        var key = RemoteDemoNetwork.key
        if scenario == "mismatch" { key[key.count - 1] = 2 }
        publish(.hostKey(key, question: 1, rekey: false))
    }

    func next() -> SSHEvent {
        lock.lock()
        defer { lock.unlock() }
        while events.isEmpty && failure == nil { lock.wait() }
        if !events.isEmpty { return events.removeFirst() }
        return .ended(failure ?? .closed)
    }

    func answer(_ question: Int64, trusted: Bool) throws(SSHCode) {
        if !trusted { throw .hostKeyRefused }
        if scenario.hasPrefix("approval") {
            publish(.banner(Array("https://login.tailscale.com/a/test".utf8)))
        } else {
            approve()
        }
    }

    func approve() {
        lock.lock()
        if failure == nil && !loggedIn {
            loggedIn = true
            events.append(.loggedIn)
            lock.broadcast()
        }
        lock.unlock()
    }

    func probe() throws(SSHCode) {
        lock.lock()
        defer { lock.unlock() }
        if failure == nil && !loggedIn { throw .wrongState }
        while probing && failure == nil { lock.wait() }
        if let failure { throw failure }
    }

    func releaseProbe() {
        lock.lock()
        probing = false
        lock.broadcast()
        lock.unlock()
    }

    func seedQuery() {}
    func fileOpening() -> any SSHFileOpening { UnavailableFiles() }
    func openTerminal(command: [UInt8], columns: Int32, rows: Int32) throws(SSHCode) -> any SSHChannel { throw .channelRefused }
    func run(_ command: [UInt8]) throws(SSHCode) -> any SSHChannel { throw .commandRefused }

    func openLoopback() throws(SSHCode) -> any SSHChannel {
        if port == 5900 {
            switch scenario {
            case "port": throw .portRefused
            case "forwarding": throw .forwardingDenied
            case "unsupported": throw .forwardingUnsupported
            case "unknown": throw .targetConnectFailed
            default: break
            }
        }
        return channel
    }

    func publish(_ event: SSHEvent) {
        lock.lock()
        if failure == nil { events.append(event); lock.broadcast() }
        lock.unlock()
    }

    func changeKey() {
        var key = RemoteDemoNetwork.key
        key[key.count - 1] = 2
        publish(.hostKey(key, question: 2, rekey: true))
    }

    func end(_ code: SSHCode) {
        lock.lock()
        if failure == nil { failure = code; lock.broadcast() }
        lock.unlock()
        channel.end(code)
    }

    func close() { end(.closed) }

    private struct UnavailableFiles: SSHFileOpening {
        func start() throws(SSHCode) -> any SSHFiles { throw .filesUnavailable }
        func cancel() {}
    }
}

private final class RemoteDemoRFB: SSHChannel, @unchecked Sendable {
    private let lock = NSCondition()
    private let scenario: String
    private var nextState = 0
    private var output: [[UInt8]]
    private var failure: SSHCode?
    private var blocked = false

    init(_ scenario: String) {
        self.scenario = scenario
        switch scenario {
        case "version": output = [Array("RFB 004.001\n".utf8)]
        case "protocol": output = [Array("RFB bad wire".utf8)]
        default: output = [Array("RFB 003.008\n".utf8)]
        }
        if scenario == "early-eof" { failure = .eof }
    }

    func read() -> SSHOutput {
        lock.lock()
        defer { lock.unlock() }
        while output.isEmpty && failure == nil { lock.wait() }
        if !output.isEmpty { return .data(output.removeFirst(), isError: false) }
        return failure == .eof ? .eof : .ended(failure ?? .closed)
    }

    func write(_ bytes: [UInt8]) throws(SSHCode) {
        lock.lock()
        defer { lock.unlock() }
        while blocked && failure == nil { lock.wait() }
        if let failure { throw failure }
        switch nextState {
        case 0:
            switch scenario {
            case "no-password": output.append([1, 1])
            case "security": output.append([1, 19])
            default: output.append([1, 2])
            }
        case 1: output.append(Array(repeating: 0, count: 16))
        case 2: output.append(scenario == "rejected" ? [0, 0, 0, 1] : [0, 0, 0, 0])
        case 3:
            output.append([0, 160, 0, 100, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0, 0, 0, 0, 0])
        case 4:
            if scenario != "first-frame" { output.append(Self.frame(unsupported: scenario == "encoding")) }
        default: return
        }
        nextState += 1
        lock.broadcast()
    }

    private static func frame(unsupported: Bool) -> [UInt8] {
        let header: [UInt8] = [0, 0, 0, 1, 0, 0, 0, 0, 0, 160, 0, 100, 0, 0, 0, unsupported ? 2 : 0]
        if unsupported { return header }
        let colours: [[UInt8]] = [[212, 158, 69, 0], [91, 156, 83, 0], [134, 97, 169, 0], [65, 110, 229, 0]]
        var bytes = header
        for y in 0..<100 {
            for x in 0..<160 {
                let colour = y < 16 || x < 5 || x > 154 ? [UInt8(56), 46, 34, 0] : colours[(x / 40 + y / 30) % colours.count]
                bytes.append(contentsOf: colour)
            }
        }
        return bytes
    }

    func resize(columns: Int32, rows: Int32) throws(SSHCode) { throw .wrongState }
    func close() { end(.closed) }

    func holdWrites() {
        lock.lock()
        blocked = true
        lock.unlock()
    }

    func end(_ code: SSHCode) {
        lock.lock()
        if failure == nil { failure = code; lock.broadcast() }
        lock.unlock()
    }
}
#endif
