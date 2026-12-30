import Foundation
import Machines

/// Which storage this run of the app uses. The list and the device events both take the trust from here,
/// so it does not matter which of them comes first.
struct DeviceComposition: Sendable {
    static let current = DeviceComposition(arguments: ProcessInfo.processInfo.arguments, support: .applicationSupportDirectory)

    let files: PreferenceFiles
    let availability = LockedFlag(false)
    let arguments: Set<String>
    /// The name of the example of a test. nil in the product.
    let example: String?
    private let storage: any TrustStorage

    init(arguments: [String], support: URL, service: String = "tech.intrador.tailterm.device") {
        let root = support.appendingPathComponent("Preferences", isDirectory: true)
        #if DEBUG
        let args = Set(arguments)
        self.arguments = args
        if !args.isDisjoint(with: ["-sample-workspace", "-sample-machines", "-sample-connections"]) {
            let name = args.contains("-sample-workspace") ? "WorkspaceExample" : "ListExample"
            example = name
            files = Self.example(root.appendingPathComponent(name), name: name, args)
            #if TAILTERMTEST && targetEnvironment(simulator)
            let remembers = !args.contains("-sample-connections") || args.contains("-sample-release") || args.contains("-sample-query")
            storage = remembers ? files.device : TestTrustStorage(registrations: files.device)
            #else
            storage = files.device
            #endif
            return
        }
        #else
        self.arguments = []
        #endif
        example = nil
        let device = DeviceStorage(
            root: support.appendingPathComponent("protected"), service: service,
            unlocked: { [availability] in availability.value },
            previous: [root.appendingPathComponent("manual"), support.appendingPathComponent("registrations")]
        )
        files = PreferenceFiles(root: root, device: device)
        storage = device
    }

    /// The one trust of the process. Nothing is read or written until it is used.
    func trust() -> TrustStore { files.device.owner(storage: storage) }

    func prepare() throws {
        #if DEBUG
        if arguments.contains("-sample-no-space") { throw CocoaError(.fileWriteOutOfSpace) }
        #endif
        try files.device.prepare()
    }

    #if DEBUG
    private static func example(_ root: URL, name: String, _ args: Set<String>) -> PreferenceFiles {
        if args.contains("-reset-sample") { try? FileManager.default.removeItem(at: root) }
        // Each example has its own keys: the first use of a folder discards those of its service.
        let device = DeviceStorage(root: root.appendingPathComponent("protected"),
                                   service: "tech.intrador.tailterm.example." + name, unlocked: { true })
        let files = PreferenceFiles(root: root, device: device)
        // `-sample-unconfigured` is a device where nobody chose a Seed yet.
        if !args.contains("-sample-unconfigured"), (try? files.read(.seeds)) == nil {
            let seeds = args.contains("-sample-query") ? #"["acorn","pine","elm"]"# : #"["atlas"]"#
            try? files.write(Data(seeds.utf8), to: .seeds)
        }
        // Digits alone were accepted by an earlier version.
        if args.contains("-sample-digits") { try? files.write(Data(#"["atlas","2024"]"#.utf8), to: .seeds) }
        let broken = args.contains("-sample-broken")
        if broken { try? files.write(Data([0]), to: .seeds) }
        let names = args.contains("-sample-broken-names")
        let trust = args.contains("-sample-broken-trust")
        let registry = args.contains("-sample-broken-registry")
        if broken || names || trust || registry {
            try? device.prepare()
            _ = try? device.read()
            // Two Machines stay listed whatever happens to the identities.
            try? DeviceStorage.Names(storage: device).save(["alfa", "brisa"])
            let folder = device.url("registrations")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let ledger = registry ? Data([0]) : try? device.sealRegistrations(Data("{}".utf8)) {
                try? DurableFile.replace(ledger, at: folder.appendingPathComponent("epochs"))
            }
            if trust {
                try? device.replace(Data([0]))
                try? Data([0]).write(to: device.url("trust"))
            }
            if names { try? Data([0]).write(to: device.url("manual")) }
            if broken {
                // Not damage: the added Machines are there and cannot be read.
                try? FileManager.default.removeItem(at: device.url("manual"))
                try? FileManager.default.createDirectory(at: device.url("manual"), withIntermediateDirectories: true)
            }
        }
        if args.contains("-sample-recent") {
            try? files.write(Data(#"["barco.exemplo.ts.net","casa.exemplo.ts.net"]"#.utf8), to: .recent)
        }
        return files
    }
    #endif
}
