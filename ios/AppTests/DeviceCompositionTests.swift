import Foundation
@testable import Machines
import Testing
@testable import Tailterm

/// The storage of the product, in a folder and a Keychain service of the test.
/// Each opening has its own TrustStore and list, as after closing the app.
struct DeviceCompositionTests {
    private let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let service = "test.tailterm." + UUID().uuidString

    private struct Opened {
        let composition: DeviceComposition
        let trust: TrustStore
        let list: MachineList
        var device: DeviceStorage { composition.files.device }
    }

    private func open(unlocked: Bool = true) throws -> Opened {
        let composition = DeviceComposition(arguments: [], support: support, service: service)
        composition.availability.value = unlocked
        let device = composition.files.device
        if unlocked { try device.prepare() }
        let trust = TrustStore(adapter: device, directory: device.root, manual: DeviceStorage.Names(storage: device),
                               cache: DeviceStorage.Cache(storage: device), unlocked: device.unlocked,
                               hasDrafts: device.hasDrafts)
        let list = MachineList(stores: composition.files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        return Opened(composition: composition, trust: trust, list: list)
    }

    private func clean() {
        try? AppleVault(service: service).remove()
        try? FileManager.default.removeItem(at: support)
    }

    private func save(_ text: String, _ path: String) throws -> URL {
        let file = support.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    @Test func addedMachinesAndEpochsSurviveClosing() async throws {
        defer { clean() }
        let first = try open()
        guard case .absent = await first.trust.state() else { Issue.record("A clean device has no identity"); return }
        try await first.list.addManual("lua")
        try await first.list.addManual("sol")
        let epochs = try #require(await first.trust.currentEpochs())
        #expect(Set(epochs.keys.map(\.name)) == ["lua", "sol"])

        let second = try open()
        #expect(await second.list.state.machines.map(\.name) == ["lua", "sol"])
        #expect(await second.trust.currentEpochs() == epochs)
        #expect(await second.trust.recoveryStatus().problem == nil)
        for name in ["manual", "registrations/epochs"] {
            let bytes = try Data(contentsOf: second.device.url(name))
            #expect(bytes.range(of: Data("lua".utf8)) == nil)
        }
        #expect(!FileManager.default.fileExists(atPath: second.composition.files.root.appendingPathComponent("manual").path))
    }

    @Test func aLockedDeviceIsUnavailableAndNeverDamaged() async throws {
        defer { clean() }
        let first = try open()
        try await first.list.addManual("lua")
        let epochs = await first.trust.currentEpochs()

        let second = try open(unlocked: false)
        for _ in 0..<3 {
            await second.trust.protectedDataDidChange(retry: true)
            #expect(await second.trust.recoveryStatus().problem == .unavailableNow)
            guard case .unavailableNow = await second.trust.state() else { Issue.record("Locked is not damage"); return }
        }
        #expect(await second.list.state.manualReadFailed)
        #expect(throws: (any Error).self) { try second.composition.files.damaged(.manual) }
        await #expect(throws: (any Error).self) { try await second.list.addManual("sol") }

        // It may also lock between reading the file and its key.
        let bytes = try Data(contentsOf: second.device.url("manual"))
        #expect(throws: (any Error).self) { try second.device.openNames(bytes) }

        second.composition.availability.value = true
        await second.trust.protectedDataDidChange()
        await second.list.refresh()
        #expect(await second.trust.recoveryStatus().problem == nil)
        #expect(await second.trust.currentEpochs() == epochs)
        let state = await second.list.state
        #expect(!state.manualReadFailed && state.machines.map(\.name) == ["lua"])
    }

    @Test func aCleanDeviceOpenedLockedStartsNothing() async throws {
        defer { clean() }
        let locked = try open(unlocked: false)
        await locked.trust.protectedDataDidChange(retry: true)
        #expect(await locked.trust.recoveryStatus().problem == .unavailableNow)
        #expect(!FileManager.default.fileExists(atPath: locked.device.root.path))
        locked.composition.availability.value = true
        try locked.device.prepare()
        try await locked.list.addManual("lua")
        #expect(await locked.trust.recoveryStatus().problem == nil)
    }

    /// A development build kept these in the clear. Nothing converts them, and nothing hides them either.
    @Test(arguments: [["Preferences/manual"], ["registrations/epochs"], ["Preferences/manual", "registrations/epochs"]])
    func filesOfADevelopmentBuildAreDamageAndStayInPlace(_ paths: [String]) async throws {
        defer { clean() }
        var files: [URL: Data] = [:]
        for path in paths {
            let text = path.hasSuffix("manual") ? #"["lua"]"# : #"{"lua":"\#(UUID().uuidString)"}"#
            let file = try save(text, path)
            files[file] = Data(text.utf8)
        }
        let first = try open()
        #expect(await first.list.state.manualReadFailed)
        #expect(throws: (any Error).self) { try first.composition.files.damaged(.manual) }
        await #expect(throws: (any Error).self) { try await first.list.addManual("sol") }
        #expect(await first.trust.recoveryStatus().problem == .unavailableNow)
        // The second failure comes from a new opening, as for any other storage that cannot be read.
        let second = try open()
        #expect(await second.trust.recoveryStatus().problem == .damaged(.trustAndRegistrations))
        guard case .corrupt = await second.trust.state() else { Issue.record("The old files were ignored"); return }
        await #expect(throws: (any Error).self) { try await second.list.addManual("sol") }
        #expect(await second.list.state.manualReadFailed)
        for (file, bytes) in files { #expect(try Data(contentsOf: file) == bytes) }

        // The confirmed reset is the only way out besides reinstalling, and it works.
        let consent = try await second.trust.requestReset(scene: UUID()) { _ in true }
        try await second.trust.reset(consent)
        try await second.list.addManual("sol")
        let third = try open()
        #expect(await third.list.state.machines.map(\.name) == ["sol"])
        #expect(await third.trust.recoveryStatus().problem == nil)
        for (file, bytes) in files { #expect(try Data(contentsOf: file) == bytes) }
    }

    /// The notice offers to add the Machines again only when that works.
    @Test func onlyAReadableRegistryOffersToReplaceTheList() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        let files = app.composition.files
        #expect(await !files.canReplaceManual(trust: app.trust))
        try Data([0]).write(to: app.device.url("manual"))
        #expect(await files.canReplaceManual(trust: app.trust))

        let epochs = try Data(contentsOf: app.device.url("registrations/epochs"))
        try Data([0]).write(to: app.device.url("registrations/epochs"))
        #expect(await app.trust.recoveryStatus().problem == .damaged(.trustAndRegistrations))
        #expect(await app.list.state.manualReadFailed)
        #expect(await !files.canReplaceManual(trust: app.trust))
        let refused = try #require(try files.damaged(.manual))
        await #expect(throws: (any Error).self) { try await refused.add("sol", in: app.list) }
        #expect(try Data(contentsOf: app.device.url("manual")) == Data([0]))

        try epochs.write(to: app.device.url("registrations/epochs"))
        #expect(await files.canReplaceManual(trust: app.trust))
        app.composition.availability.value = false
        #expect(await !files.canReplaceManual(trust: app.trust))
        app.composition.availability.value = true
        try await #require(try files.damaged(.manual)).add("sol", in: app.list)
        let state = await app.list.state
        #expect(!state.manualReadFailed && state.machines.map(\.name) == ["sol"])
    }

    #if DEBUG
    /// The example of the interface test really has only the list damaged.
    /// One at a time: both use the Keychain service of the example, and a clean opening empties it.
    @Test(.serialized, arguments: [("-sample-broken", false), ("-sample-broken-names", true)])
    func examplesOfTheNotice(_ flag: String, _ offers: Bool) async throws {
        let example = DeviceComposition(arguments: ["-sample-machines", flag], support: support)
        let device = example.files.device
        defer { try? device.vault.remove(); clean() }
        let trust = TrustStore(adapter: device, directory: device.root, manual: DeviceStorage.Names(storage: device),
                               unlocked: device.unlocked, hasDrafts: device.hasDrafts)
        #expect(throws: (any Error).self) { try DeviceStorage.Names(storage: device).load() }
        #expect(await example.files.canReplaceManual(trust: trust) == offers)
        // The interface test adds this one, and it is there.
        let list = MachineList(stores: example.files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        let damage = try #require(try example.files.damaged(.manual))
        if offers {
            try await damage.add("alfa", in: list)
            #expect(await list.state.machines.map(\.name) == ["alfa"])
        } else {
            await #expect(throws: (any Error).self) { try await damage.add("alfa", in: list) }
        }
    }
    #endif

    @Test func keepingIdentitiesDoesNotTurnOnTheLogin() async throws {
        defer { clean() }
        let product = try open()
        let reach = MachineServices.reach(product.composition, trust: product.trust)
        #expect(reach.access == nil && !reach.sample)
        #expect(product.composition.example == nil)
    }
}
