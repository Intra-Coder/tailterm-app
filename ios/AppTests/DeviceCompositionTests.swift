import Drafts
import Foundation
import Synchronization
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

    private func open(unlocked: Bool = true, arguments: [String] = []) throws -> Opened {
        let composition = DeviceComposition(arguments: arguments, support: support, service: service)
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
        #expect(await second.list.state.manualCondition == .unavailableNow)
        await #expect(throws: (any Error).self) {
            try await second.list.addManual("sol") { _ in Issue.record("Asked to replace an intact list"); return true }
        }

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
        #expect(await first.list.state.manualCondition == .unavailableNow)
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

    /// A development build ran after this one. What it saved is not hidden by what was here before.
    @Test func filesOfALaterDevelopmentBuildAreNoticedToo() async throws {
        defer { clean() }
        try await open().list.addManual("sol")
        for text in [#"["lua"]"#, #"["lua","mar"]"#] {
            let file = try save(text, "Preferences/manual")
            let app = try open()
            #expect(await app.list.state.manualCondition == .unavailableNow)
            guard case .damaged = await app.trust.recoveryStatus().problem else {
                Issue.record("The other list was hidden")
                return
            }
            await #expect(throws: (any Error).self) { try await app.list.addManual("rio") { _ in true } }
            try await app.trust.reset(app.trust.requestReset(scene: UUID()) { $0.manual == .unavailableNow })
            for app in [app, try open()] {
                #expect(await app.trust.recoveryStatus().problem == nil)
                #expect(await app.list.state.machines.map(\.name) == ["sol"])
            }
            #expect(try Data(contentsOf: file) == Data(text.utf8))
        }
    }

    /// Agreeing over one file says nothing about another that came while the question waited.
    @Test func aLaterFileNeedsItsOwnAnswer() async throws {
        defer { clean() }
        try await open().list.addManual("sol")
        _ = try save(#"["lua"]"#, "Preferences/manual")
        let app = try open()
        #expect(await app.trust.recoveryStatus().problem != nil)
        await #expect(throws: TrustError.stale) {
            try await app.trust.requestReset(scene: UUID()) { _ in
                do { _ = try save(#"["lua","mar"]"#, "Preferences/manual") } catch { Issue.record("Not written") }
                return true
            }
        }
        let consent = try await app.trust.requestReset(scene: UUID()) { _ in true }
        _ = try save(#"["lua","mar","rio"]"#, "Preferences/manual")
        await #expect(throws: TrustError.stale) { try await app.trust.reset(consent) }
        #expect(await app.trust.recoveryStatus().problem != nil)
        try await app.trust.reset(app.trust.requestReset(scene: UUID()) { _ in true })
        #expect(await app.trust.recoveryStatus().problem == nil)
    }

    /// The answer is about exactly those files, and not about others in the same place.
    /// A development build can write the same size, put the date back or change only what is inside the folder.
    @Test(arguments: ["Preferences/manual", "registrations/epochs"])
    func rewritingAnOldFileNeedsItsOwnAnswer(_ path: String) async throws {
        defer { clean() }
        try await open().list.addManual("sol")
        let file = try save(#"["lua"]"#, path)
        let date = try #require(FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        let app = try open()
        @Sendable func rewrite(_ text: String) throws {
            // The disk counts the time in steps.
            Thread.sleep(forTimeInterval: 0.02)
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        #expect(await app.trust.recoveryStatus().problem != nil)
        await #expect(throws: TrustError.stale) {
            try await app.trust.requestReset(scene: UUID()) { _ in
                do { try rewrite(#"["mar"]"#) } catch { Issue.record("Not written") }
                return true
            }
        }
        let consent = try await app.trust.requestReset(scene: UUID()) { _ in true }
        try rewrite(#"["rio"]"#)
        await #expect(throws: TrustError.stale) { try await app.trust.reset(consent) }
        try await app.trust.reset(app.trust.requestReset(scene: UUID()) { _ in true })
        #expect(await app.trust.recoveryStatus().problem == nil)
        try rewrite(#"["vau"]"#)
        guard case .damaged = await app.trust.recoveryStatus().problem else { Issue.record("Not noticed"); return }
        #expect(try Data(contentsOf: file).count == 7)
    }

    /// The last comparison was made, and only then the file changes.
    @Test func aFileThatComesDuringTheResetNeedsItsOwnAnswer() async throws {
        defer { clean() }
        try await open().list.addManual("sol")
        let file = try save("[1]", "Preferences/manual")
        let app = try open()
        let late = LockedFlag(true)
        let trust = TrustStore(adapter: app.device, directory: app.device.root,
                               manual: DeviceStorage.Names(storage: app.device), unlocked: app.device.unlocked,
                               hasDrafts: app.device.hasDrafts) { step in
            if step == .beforeTrust, late.value { try Data("[1, 2, 3]".utf8).write(to: file) }
        }
        #expect(await trust.recoveryStatus().problem != nil)
        let before = try? Data(contentsOf: app.device.url("trust"))
        await #expect(throws: TrustError.stale) {
            try await trust.reset(trust.requestReset(scene: UUID()) { _ in true })
        }
        #expect((try? Data(contentsOf: app.device.url("trust"))) == before)
        guard case .damaged = await trust.recoveryStatus().problem else { Issue.record("Hidden without an answer"); return }
        late.value = false
        try await trust.reset(trust.requestReset(scene: UUID()) { _ in true })
        #expect(await trust.recoveryStatus().problem == nil)
        #expect(try Data(contentsOf: file) == Data("[1, 2, 3]".utf8))
    }

    /// Even in the last moment before the new trust takes the place of the old one.
    @Test func aFileThatComesDuringTheWriteNeedsItsOwnAnswer() async throws {
        defer { clean() }
        try await open().list.addManual("sol")
        let file = try save("[1]", "Preferences/manual")
        let late = LockedFlag(true)
        let device = DeviceStorage(root: support.appendingPathComponent("protected"), service: service,
                                   unlocked: { true }, previous: [file], operation: { step in
            if step == .rename, late.value { try Data("[1, 2, 3]".utf8).write(to: file) }
        })
        try device.prepare()
        let trust = TrustStore(adapter: device, directory: device.root, manual: DeviceStorage.Names(storage: device),
                               unlocked: device.unlocked, hasDrafts: device.hasDrafts)
        _ = await trust.recoveryStatus()
        let before = try? Data(contentsOf: device.url("trust"))
        await #expect(throws: TrustError.stale) {
            try await trust.reset(trust.requestReset(scene: UUID()) { _ in true })
        }
        #expect((try? Data(contentsOf: device.url("trust"))) == before)
        #expect(!FileManager.default.fileExists(atPath: device.url("previous").path))
        guard case .damaged = await trust.recoveryStatus().problem else { Issue.record("Hidden without an answer"); return }
        late.value = false
        try await trust.reset(trust.requestReset(scene: UUID()) { _ in true })
        #expect(await trust.recoveryStatus().problem == nil)
        #expect(try DeviceStorage.Names(storage: device).load() == ["sol"])
    }

    /// Looking at the drafts costs the same whatever the ledger says, while there is no text. An absurd one is damage.
    @Test func anAnomalousLedgerDoesNotHoldTheStorage() async throws {
        defer { clean() }
        let looks = Mutex(0)
        let device = DeviceStorage(root: support.appendingPathComponent("protected"), service: service,
                                   unlocked: { looks.withLock { $0 += 1 }; return true })
        try device.prepare()
        _ = try device.read()
        // The folder comes with the first use.
        #expect(try await device.drafts().unreadableCopies().isEmpty)
        func cost(_ last: UInt64) throws -> (RecordCondition, Int) {
            let text = #"{"installation":"\#(UUID().uuidString)","last":\#(last),"lost":[]}"#
            try Data(text.utf8).write(to: device.url("draft-ledger"))
            looks.withLock { $0 = 0 }
            let status = device.draftStatus
            return (status, looks.withLock { $0 })
        }
        let small = try cost(1), large = try cost(DraftLedger.limit - 1)
        #expect(small.0 == .intact && large.0 == .intact && small.1 == large.1)
        // With something in the folder, it is worth reading. It still has an end.
        try Data([1]).write(to: device.url("drafts").appendingPathComponent(UUID().uuidString + ".draft"))
        #expect(try cost(1).0 == .unavailableNow)
        let absurd = try cost(10_000)
        #expect(absurd.0 == .damaged && absurd.1 <= small.1)
        #expect(throws: (any Error).self) { try device.drafts() }
        var ledger = try JSONDecoder().decode(DraftLedger.self, from: Data(contentsOf: device.url("draft-ledger")))
        #expect(throws: StorageFailure.load) {
            try ledger.resolve(save: { _ in }, read: { _ in Issue.record("Read a key"); return nil }, create: { _ in Data() })
        }
    }

    /// The last key of the last generation is gone. The texts of the other keys still open, now and after a restart.
    @Test func theLastGenerationKeepsTheGoodTexts() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        let scope = DraftScope(try await app.trust.begin(for: #require(MachineID("lua")), scene: UUID()))
        let path = Data("/a".utf8)
        func text(_ revision: UInt64) -> Edit {
            Edit(text: "kept", crlf: false, finalNewline: false,
                 base: Version(size: 0, seconds: nil, sha256: Data(repeating: 0, count: 32)), revision: revision)
        }
        let edit = text(1)
        let drafts = try app.device.drafts()
        try await drafts.store(edit, generation: drafts.load(scope, path: path).generation)
        let url = app.device.url("draft-ledger"), last = DraftLedger.limit - 1
        let first = try JSONDecoder().decode(DraftLedger.self, from: Data(contentsOf: url))
        #expect(first.last == 1)
        let ledger = #"{"installation":"\#(first.installation.uuidString)","last":\#(last),"lost":[]}"#
        try Data(ledger.utf8).write(to: url)
        // Every use reads the ledger again, as a restart does.
        for _ in 0..<2 { #expect(try await drafts.load(scope, path: path).draft?.edit == edit) }
        #expect(app.device.draftStatus == .intact)
        // Nothing is written without a key, and the saved text stays.
        let visit = try await drafts.load(scope, path: path)
        await #expect(throws: DraftError.self) { try await drafts.store(text(2), generation: visit.generation) }
        #expect(try await drafts.load(scope, path: path).draft?.edit == edit)
        #expect(try JSONDecoder().decode(DraftLedger.self, from: Data(contentsOf: url)).last == last)
    }

    /// Adding again replaces a damaged list, only once confirmed and only when the rest can be read.
    @Test func onlyAReadableRegistryLetsTheListBeReplaced() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        let epochs = try Data(contentsOf: app.device.url("registrations/epochs"))
        try Data([0]).write(to: app.device.url("registrations/epochs"))
        try Data([0]).write(to: app.device.url("manual"))
        #expect(await app.trust.recoveryStatus().problem == .damaged(.trustAndRegistrations))
        #expect(await app.list.state.manualCondition == .damaged)
        await #expect(throws: (any Error).self) {
            try await app.list.addManual("sol") { _ in Issue.record("Asked before the registrations work"); return true }
        }
        #expect(try Data(contentsOf: app.device.url("manual")) == Data([0]))

        try epochs.write(to: app.device.url("registrations/epochs"))
        await #expect(throws: TrustError.declined) { try await app.list.addManual("sol") { _ in false } }
        #expect(try Data(contentsOf: app.device.url("manual")) == Data([0]))
        try await app.list.addManual("sol") { $0 == "sol" }
        #expect(await app.list.state.machines.map(\.name) == ["sol"])
        // The original is still somewhere, and an intact list never asks.
        let kept = try FileManager.default.contentsOfDirectory(at: app.device.url("manual-recovery"),
                                                               includingPropertiesForKeys: nil)
        #expect(try kept.map { try Data(contentsOf: $0) } == [Data([0])])
        try await app.list.addManual("lua") { _ in Issue.record("Asked to replace an intact list"); return true }
        #expect(try open().device.manualNames.load() == ["sol", "lua"])
    }

    #if DEBUG
    /// The examples of the interface tests show what they say.
    /// One at a time: all use the Keychain service of the example, and a clean opening empties it.
    @Test(.serialized, arguments: ["-sample-broken", "-sample-broken-names", "-sample-broken-trust", "-sample-broken-registry"])
    func examplesOfTheNotices(_ flag: String) async throws {
        let example = DeviceComposition(arguments: ["-sample-machines", flag], support: support)
        let device = example.files.device
        defer { try? device.vault.remove(); clean() }
        let trust = TrustStore(adapter: device, directory: device.root, manual: DeviceStorage.Names(storage: device),
                               unlocked: device.unlocked, hasDrafts: device.hasDrafts)
        let list = MachineList(stores: example.files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        let condition: RecordCondition = switch flag {
        case "-sample-broken": .unavailableNow
        case "-sample-broken-names": .damaged
        default: .intact
        }
        let problem: RecoveryProblem? = switch flag {
        case "-sample-broken-trust": .damaged(.trust)
        case "-sample-broken-registry": .damaged(.trustAndRegistrations)
        default: nil
        }
        #expect(await list.state.manualCondition == condition)
        #expect(await trust.recoveryStatus().problem == problem)
        if condition == .damaged {
            // The interface test adds this one, and it is there.
            try await list.addManual("alfa") { _ in true }
            #expect(await list.state.machines.map(\.name) == ["alfa"])
        }
        if problem != nil {
            #expect(await list.state.machines.map(\.name) == ["alfa", "brisa"])
            try await trust.reset(trust.requestReset(scene: UUID()) { _ in true })
            #expect(await trust.recoveryStatus().problem == nil)
            #expect(await list.state.machines.map(\.name) == ["alfa", "brisa"])
        }
    }
    #endif

    @Test func turningLoginOffAndOnKeepsTheRegistrationAndPreferences() async throws {
        defer { clean() }
        let first = try open(arguments: ["-product-network"])
        let enabled = await MachineServices.reach(first.composition, trust: first.trust)
        #expect(enabled.access != nil && enabled.asker != nil)
        try await first.list.addManual("birch")
        let row = try #require(await first.list.state.machines.first)
        let id = try #require(row.id)
        var options = try await first.list.editOptions(for: id)
        options.loginUser = "demo"
        try await first.list.save(options)
        await first.list.opened(row)
        let epochs = await first.trust.currentEpochs()
        let disabled = try open(arguments: ["-product-network", "-login-off"])
        let off = await MachineServices.reach(disabled.composition, trust: disabled.trust)
        #expect(off.access == nil && off.asker == nil)
        var seeds = try await disabled.list.editSeeds()
        seeds.input = "willow"
        seeds.add()
        try await disabled.list.save(seeds)
        let last = try open(arguments: ["-product-network"])
        let restored = await MachineServices.reach(last.composition, trust: last.trust)
        #expect(restored.access != nil && restored.asker != nil)
        #expect(await last.trust.currentEpochs() == epochs)
        #expect(try await last.list.editSeeds().names == seeds.names)
        #expect(try await last.list.editOptions(for: id).loginUser == "demo")
        #expect(await last.list.state.recent.map(\.id) == [row.id])
    }

    /// A list saved by an earlier version is the same after the update, and so is its file until
    /// the person saves a user.
    @Test func anUpdateKeepsTheSavedListAndItsAccounts() async throws {
        defer { clean() }
        let before = try open()
        let file = Data(#"["acorn","pine"]"#.utf8)
        try before.composition.files.write(file, to: .seeds)
        try await before.list.addManual("birch")
        var own = try await before.list.editOptions(for: try #require(MachineID("birch")))
        own.loginUser = "operator"
        own.autoTmux = true
        try await before.list.save(own)
        let updated = try open()
        var draft = try await updated.list.editSeeds()
        #expect(draft.names == ["acorn", "pine"] && draft.loginUser.isEmpty && !draft.isDirty)
        try await updated.list.addManual("elm")
        #expect(await updated.list.state.machines.map(\.loginUser) == ["operator", "alex"])
        draft.move(from: 0, to: 1)
        try await updated.list.save(draft)
        #expect(try updated.composition.files.read(.seeds) == Data(#"["pine","acorn"]"#.utf8))

        var shared = try await updated.list.editSeeds()
        shared.loginUser = "demo"
        try await updated.list.save(shared)
        let again = try open()
        let saved = try await again.list.editSeeds()
        #expect(saved.names == ["pine", "acorn"] && saved.loginUser == "demo")
        // What was chosen for one Machine wins over the shared user, before and after it.
        let machines = await again.list.state.machines
        #expect(machines.map(\.loginUser) == ["operator", "demo"])
        #expect(machines.map(\.autoTmux) == [true, false])
    }

    @Test func keepingIdentitiesDoesNotTurnOnTheLogin() async throws {
        defer { clean() }
        let product = try open(arguments: ["-login-off"])
        let reach = await MachineServices.reach(product.composition, trust: product.trust)
        #expect(reach.access == nil && !reach.sample)
        #expect(product.composition.example == nil)
    }
}
