import Access
import Foundation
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
    /// nil in the product until it can ask the real network. Nothing logs in without it.
    let access: (any Access)?

    /// An example with no server has nothing to connect to.
    var connects: Bool { !sample || access != nil }

    static let process = Task<MachineServices, Never> {
        let composition = DeviceComposition.current
        // Learn first whether the device is unlocked. Until then the storage only says that it is unavailable.
        await DeviceEvents.shared.start()
        let services = await compose(composition, trust: composition.trust())
        await DeviceEvents.shared.attach(services.list)
        return services
    }

    /// What the list asks, and whether there is a login. Only a test has one.
    static func reach(_ composition: DeviceComposition, trust: TrustStore)
        -> (sample: Bool, query: MachineList.Query, access: (any Access)?) {
        var sample = false
        var query: MachineList.Query = { _ in throw Unavailable.transport }
        // The product keeps identities now, and still logs in nowhere. Consulta real turns this on.
        var access: (any Access)?
        #if DEBUG
        let args = composition.arguments
        if composition.example != nil && !args.contains("-sample-release") {
            sample = true
            query = SampleMachines.query(args)
            #if TAILTERMTEST && targetEnvironment(simulator)
            if args.contains("-sample-connections") {
                (query, access) = (TestServer.list, TestComposition.access(trust: trust))
            }
            #endif
        }
        if sample && args.contains("-sample-repair-race") {
            try? composition.files.write(Data([0]), to: .options)
        }
        #endif
        return (sample, query, access)
    }

    private static func compose(_ composition: DeviceComposition, trust: TrustStore) async -> MachineServices {
        let (sample, query, access) = reach(composition, trust: trust)
        let files = composition.files
        let list = await MachineList.shared(stores: files.machines(trust: trust), query: query)
        return MachineServices(list: list, files: files, trust: trust, keys: KeyPreferences(files: files), sample: sample,
                               fictional: composition.example != nil,
                               workspaceExample: composition.arguments.contains("-sample-workspace"),
                               dialer: TransportDialer(), access: access)
    }

    #if DEBUG
    // Act as a second window between opening the editor and committing the draft.
    func simulateConcurrentSave(_ file: PreferenceFiles.File) async throws {
        guard sample, ProcessInfo.processInfo.arguments.contains("-sample-repair-race") else { return }
        switch file {
        case .seeds:
            try files.write(Data(#"["brisa"]"#.utf8), to: .seeds)
        case .options:
            try files.write(Data(#"{"barco":{"user":"marujo","tmux":false}}"#.utf8), to: .options)
        case .keys:
            let current = try await keys.load()
            try await keys.save(current.editor.saved.encoded, physical: true, replacing: current)
        default: break
        }
    }
    #endif

    private enum Unavailable: Error { case transport }

    func defaultUser(_ machine: Machine? = nil) -> String {
        if fictional { return "demo" }
        return machine?.defaultLoginUser ?? "alex"
    }

    func user(_ machine: Machine) -> String {
        machine.loginUser == machine.defaultLoginUser ? defaultUser(machine) : machine.loginUser
    }
}

#if DEBUG
private enum SampleMachines {
    static func query(_ args: Set<String>) -> MachineList.Query {
        { _ in
            if args.contains("-sample-machines") { try await Task.sleep(for: .milliseconds(650)) }
            if args.contains("-sample-failure") { return nil }
            if args.contains("-sample-loading") { try await Task.sleep(for: .seconds(60)) }
            if args.contains("-sample-empty") { return #"{"Self":{}}"# }
            if args.contains("-sample-rejected-key") {
                return #"{"Self":{"OS":"linux","DNSName":"bad_name.exemplo.ts.net."}}"#
            }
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
}
#endif
