import Access
import Foundation
import KeySettings
import Machines
import TransportBridge

struct MachineServices: Sendable {
    let list: MachineList
    let files: PreferenceFiles
    let trust: TrustStore
    let keys: KeyPreferences
    let sample: Bool
    /// Also true for the example of Release, which shows no real login user either.
    let fictional: Bool
    let workspaceExample: Bool
    /// For the Access of the product.
    let dialer: any SSHDialer
    let access: (any Access)?

    var asker: ListAsker? = nil

    /// An example with no server has nothing to connect to.
    var connects: Bool { !sample || access != nil }

    static let process = Task<MachineServices, Never> {
        let composition = DeviceComposition.current
        // Learn first whether the device is unlocked. Until then the storage only says that it is unavailable.
        await DeviceEvents.shared.start()
        let services = await compose(composition, trust: composition.trust())
        #if DEBUG && TAILTERMTEST && targetEnvironment(simulator)
        await TestEvents.start(services)
        #endif
        await DeviceEvents.shared.attach(services.list)
        await Sessions.shared.observeRemoval(in: services.trust)
        return services
    }

    @MainActor
    static func reach(_ composition: DeviceComposition, trust: TrustStore,
                      resolver: any AddressResolver = SystemResolver(), dialer: any SSHDialer = TransportDialer())
        -> (sample: Bool, query: MachineList.Query, access: (any Access)?, asker: ListAsker?) {
        #if DEBUG || PROVA
        let enabled = true
        #else
        let enabled = false
        #endif

        var sample = false
        var query: MachineList.Query = { _ in throw Unavailable.transport }
        var access: (any Access)?
        var network: SSHAccess?
        #if DEBUG
        let args = composition.arguments
        #if TAILTERMTEST && targetEnvironment(simulator)
        if enabled, args.contains("-sample-query"), composition.example != nil,
           !args.contains("-sample-release"), !args.contains("-login-off") {
            network = TestComposition.queryAccess(trust: trust)
        }
        let permitted = args.contains("-product-network")
        #else
        let permitted = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        #endif
        let product = permitted && !args.contains("-login-off") && !args.contains { $0.hasPrefix("-sample-") }
        if composition.example != nil && !args.contains("-sample-release") {
            sample = true
            query = SampleMachines.query(args)
            #if TAILTERMTEST && targetEnvironment(simulator)
            if args.contains("-sample-connections"), !args.contains("-login-off"), !args.contains("-sample-query") {
                (query, access) = (TestServer.list, TestComposition.access(trust: trust))
            }
            #endif
        }
        #else
        let product = true
        #endif
        if enabled && product {
            network = SSHAccess(trust: trust, resolver: resolver, dialer: dialer, networks: { nil })
        }
        if let network {
            let asker = ListAsker(trust: trust)
            return (sample, asker.query(network.listQuery()), network, asker)
        }
        return (sample, query, access, nil)
    }

    private static func compose(_ composition: DeviceComposition, trust: TrustStore) async -> MachineServices {
        let (sample, query, access, asker) = await reach(composition, trust: trust)
        let files = composition.files
        #if DEBUG
        if sample && composition.arguments.contains("-sample-repair-race") {
            try? await files.device.apart { try files.write(Data([0]), to: .options) }
        }
        #endif
        var window: MachineList.Window?
        if let asker { window = { await asker.automaticWindow() } }
        let list = await MachineList.shared(stores: files.machines(trust: trust), window: window, query: query)
        #if DEBUG
        if sample && composition.arguments.contains("-sample-removal") {
            await RemovalSample.prepare(composition.arguments, files: files, trust: trust, list: list)
        }
        #endif
        #if DEBUG
        let fictional = composition.example != nil && !composition.arguments.contains("-sample-query")
        #else
        let fictional = false
        #endif
        return MachineServices(list: list, files: files, trust: trust, keys: KeyPreferences(files: files), sample: sample,
                               fictional: fictional,
                               workspaceExample: composition.arguments.contains("-sample-workspace"),
                               dialer: TransportDialer(), access: access, asker: asker)
    }

    #if DEBUG
    // Act as a second window between opening the editor and committing the draft.
    func simulateConcurrentSave(_ file: PreferenceFiles.File) async throws {
        let arguments = ProcessInfo.processInfo.arguments
        if sample, arguments.contains("-sample-rejected-save") { throw StorageFailure.save }
        if sample, file == .options { try await RemovalSample.race(arguments, files: files, list: list) }
        guard sample, arguments.contains("-sample-repair-race") else { return }
        switch file {
        case .seeds:
            try files.write(Data(#"["brisa"]"#.utf8), to: .seeds)
        case .options:
            try files.write(Data(#"{"barco.exemplo.ts.net":{"user":"marujo","tmux":false}}"#.utf8), to: .options)
        case .keys:
            let current = try await keys.load()
            try await keys.save(current.editor.saved.encoded, physical: true, replacing: current)
        default: break
        }
    }

    /// The other window removes the Machine when the conflict alert asks to read Options again.
    func simulateRemovalBeforeReadingOptions() async {
        guard sample, ProcessInfo.processInfo.arguments.contains("-sample-removed-later") else { return }
        await RemovalSample.removeFromOptions(list)
    }

    /// The same for the added Machines, after the owner agreed to replace the list.
    func simulateConcurrentAdd() async {
        guard sample, ProcessInfo.processInfo.arguments.contains("-sample-repair-race") else { return }
        try? await list.addManual("brisa") { _ in true }
    }
    #endif

    private enum Unavailable: Error { case transport }

    /// The account that a Machine without its own is shown to use. nil when there is none.
    func defaultUser(_ login: LoginDefaults?, for machine: Machine? = nil) -> String? {
        if let shared = login?.sharedUser { return shared }
        guard login?.legacy == true else { return nil }
        if fictional { return "demo" }
        return machine?.defaultLoginUser ?? "alex"
    }

    /// What a window that had this Machine open may do now. Files and the connection page both ask here.
    func reopening(_ machine: Machine) async -> Reopening {
        let problem = await trust.recoveryStatus().problem
        return await list.reopening(machine, trusted: problem == nil)
    }

    func user(_ machine: Machine) -> String {
        fictional && machine.loginUser == machine.defaultLoginUser ? "demo" : machine.loginUser
    }
}

#if DEBUG
/// Machines typed by hand in each situation that Remover tells apart: one that the last search left
/// out, one that it names, one that it names without an identity, a short name and the only Seed.
enum RemovalSample {
    private static let gone = "nas.tail1234.ts.net", kept = "farol.tail1234.ts.net", closed = "mar.tail1234.ts.net"
    private static let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"
    private static let hasReturned = LockedFlag(false)

    static var answer: String { answer(with: hasReturned.value) }

    private static func answer(with returned: Bool) -> String {
        let peers = ((returned ? [gone] : []) + [kept, closed]).enumerated().map { index, name in
            #""\#(index)":{"DNSName":"\#(name).","OS":"linux","Online":true,"TailscaleIPs":["100.64.0.\#(index + 41)"],"sshHostKeys":[\#(name == closed ? "" : "\"\(key)\"")]}"#
        }
        return #"{"Self":{},"Peer":{\#(peers.joined(separator: ","))}}"#
    }

    static func prepare(_ args: Set<String>, files: PreferenceFiles, trust: TrustStore, list: MachineList) async {
        let long = "longa." + [63, 63, 63, 48].map { String(repeating: "abcdefghi", count: 8).prefix($0) }.joined(separator: ".") + ".ts.net"
        for name in [gone, kept, closed, "nas", "atlas"] + (args.contains("-sample-removal-long") ? [long] : []) {
            try? await list.addManual(name)
        }
        // Options for the long name too: the sheet then has something to lose, and lists it.
        let edited = [gone] + (args.contains("-sample-removal-long") ? [long] : [])
        let saved = edited.map { #""\#($0)":{"user":"marujo","tmux":false}"# }.joined(separator: ",")
        try? files.write(Data("{\(saved)}".utf8), to: .options)
        await publish(answer(with: true), trust)
        await publish(answer(with: false), trust)
    }

    /// The test has opened the question. A confirmed Seed names the Machine.
    static func reportAgain(trust: TrustStore, list: MachineList) async {
        hasReturned.value = true
        await publish(answer, trust)
        await list.refresh()
    }

    /// Another window removes the Machine while its Options are open here: before the save, or only
    /// after the first alert, which other Options caused.
    static func race(_ args: [String], files: PreferenceFiles, list: MachineList) async throws {
        guard let id = MachineID(gone) else { return }
        if args.contains("-sample-removed-race") { return try await list.remove(list.removal(of: id)) { _, _ in } }
        guard args.contains("-sample-removed-later") else { return }
        try files.write(Data(#"{"\#(gone)":{"user":"outra","tmux":false}}"#.utf8), to: .options)
    }

    static func removeFromOptions(_ list: MachineList) async {
        guard let id = MachineID(gone) else { return }
        try? await list.remove(list.removal(of: id)) { _, _ in }
    }

    /// `-sample-taken-removed` really removes it. `-sample-taken-unmarked` only takes the manual entry.
    static func takeOut(_ args: Set<String>, list: MachineList) async {
        let removes = args.contains("-sample-taken-removed")
        guard removes || args.contains("-sample-taken-unmarked"), let id = MachineID(gone),
              let shown = try? await list.removal(of: id) else { return }
        if removes { try? await list.remove(shown) { _, _ in } } else { try? await list.removeManualMark(shown) }
    }

    /// What a confirmed Seed would have answered.
    private static func publish(_ json: String, _ trust: TrustStore) async {
        guard let seed = MachineID("atlas"), let key = HostKeyBlob(openSSH: key),
              let attempt = try? await trust.begin(for: seed, scene: UUID()),
              let ticket = try? await trust.verifySeed(attempt, key: key, ask: { _ in true }),
              let candidate = try? await DiscoveryCandidate(json, from: seed, ticket: ticket) else { return }
        try? await trust.commit(candidate, ticket: ticket)
    }
}

private enum SampleMachines {
    static func query(_ args: Set<String>) -> MachineList.Query {
        { _ in
            if args.contains("-sample-machines") { try await Task.sleep(for: .milliseconds(650)) }
            if args.contains("-sample-failure") { return nil }
            if args.contains("-sample-loading") {
                let (pending, source) = AsyncStream<Never>.makeStream()
                defer { source.finish() }
                var iterator = pending.makeAsyncIterator()
                _ = await iterator.next()
                try Task.checkCancellation()
                return nil
            }
            if args.contains("-sample-empty") { return #"{"Self":{}}"# }
            if args.contains("-sample-removal") { return RemovalSample.answer }
            if args.contains("-sample-homonyms") { return homonyms }
            if args.contains("-sample-invalid") { return invalid(nameless: args.contains("-sample-nameless") ? 2 : 1) }
            let names = ["oficina", "estudio", "barco", "casa", "foco", "lago", "luz", "norte", "sol", "azul"]
            var peers = [String: [String: Any]]()
            for (index, name) in names.enumerated() {
                if args.contains("-sample-workspace") && index > 1 { break }
                peers[name] = [
                    "DNSName": name + ".exemplo.ts.net.", "OS": index % 3 == 1 ? "macOS" : "linux",
                    "Online": index < 8 && !args.contains("-sample-offline"),
                    "TailscaleIPs": ["100.90.10.\(index + 10)"], "sshHostKeys": ["example"]
                ]
            }
            let data = try JSONSerialization.data(withJSONObject: ["Self": [:], "Peer": peers])
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// One Machine that works, one with an invalid name, one reported twice and some without a name.
    private static func invalid(nameless: Int) -> String {
        let names = ["farol.tail1234.ts.net", "casa_nova.tail1234.ts.net", "porto.tail1234.ts.net", "porto.tail1234.ts.net"]
            + Array(repeating: "", count: nameless)
        let peers = names.enumerated().map { index, name in
            #""\#(index)":{"DNSName":"\#(name)","OS":"linux","Online":\#(index != 2),"sshHostKeys":["example"]}"#
        }
        return #"{"Self":{},"Peer":{\#(peers.joined(separator: ","))}}"#
    }

    /// Three Machines with one short name. The last has 253 letters, the most that DNS allows.
    private static var homonyms: String {
        let long = [63, 63, 63, 50].map { String(repeating: "abcdefghi", count: 8).prefix($0) }.joined(separator: ".")
        let names = ["nas.tail1234", "nas.tail5678", "nas." + long, "farol.tail1234", "mar.tail1234", "sol.tail1234",
                     "lua.tail1234", "rio.tail1234", "vento.tail1234"]
        let peers = names.enumerated().map { index, name in
            #""\#(index)":{"DNSName":"\#(name).ts.net.","OS":"linux","Online":\#(index != 1),"TailscaleIPs":["100.64.0.\#(index + 1)"],"sshHostKeys":["example"]}"#
        }
        return #"{"Self":{},"Peer":{\#(peers.joined(separator: ","))}}"#
    }
}
#endif
