import Foundation
import KeySettings
import Machines
import XCTest
@testable import Tailterm
#if TAILTERMTEST && targetEnvironment(simulator)
@testable import Machines
import SwiftUI
import TransportBridge
#endif

final class PreferenceTests: XCTestCase, @unchecked Sendable {
    private func temporary() -> DeviceComposition {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let composition = DeviceComposition(arguments: [], support: root, service: "test.tailterm." + UUID().uuidString)
        addTeardownBlock { try? composition.files.device.vault.remove() }
        return composition
    }

    func testPrivateFilesRoundTripAndRefuseStaleRecovery() async throws {
        let composition = temporary()
        let files = composition.files
        // The device events come first here, as when the window opens before anybody asks for the list.
        let available = LockedFlag(true)
        let asked = LockedFlag(false)
        let events = await DeviceEvents(available: { available.value }, composition: composition)
        await events.start()
        let trust = composition.trust()
        let stores = files.machines(trust: trust)
        XCTAssertNil(try files.read(.seeds))
        try files.write(Data("[".utf8), to: .seeds)
        let list = await MachineList.shared(stores: stores, query: { _ in
            asked.value = true
            return """
            {"Self":{"OS":"linux","DNSName":"oficina.exemplo.ts.net.","TailscaleIPs":["100.80.0.4"]},
             "Peer":{"a":{"OS":"linux","DNSName":"2024.exemplo.ts.net.","Online":true,"sshHostKeys":["example"]}}}
            """
        })
        await events.attach(list)
        await list.refresh()
        var state = await list.state
        XCTAssertEqual(state.phase, .failed(.seedsUnreadable, hasCache: false))
        let recovery = try XCTUnwrap(try files.damaged(.seeds))
        var draft = try recovery.emptySeeds
        draft.input = " Atlas "
        XCTAssertTrue(draft.prepareToSave())
        XCTAssertEqual(draft.names, ["atlas"])
        try await recovery.save(draft, in: list)
        await list.refresh()
        do {
            try await recovery.save(recovery.emptySeeds, in: list)
            XCTFail("Stale recovery replaced a newer preference")
        } catch {}
        let names = try await list.editSeeds().names
        XCTAssertEqual(names, ["atlas"])
        try await checkUnreadableSeedsBlockNormalSave(in: list, files: files)
        var pending = try await list.editSeeds()
        for bad in ["Atlas", "x.y"] {
            pending.input = bad
            XCTAssertFalse(pending.prepareToSave())
            XCTAssertEqual(pending.input, bad)
        }
        async let first: Void = list.addManual("lua")
        async let second: Void = list.addManual("sol")
        _ = try await (first, second)
        let written = try XCTUnwrap(DeviceStorage.Names(storage: files.device).load())
        XCTAssertEqual(Set(written), ["lua", "sol"])
        XCTAssertNil(try Data(contentsOf: files.device.url("manual")).range(of: Data("lua".utf8)))
        state = await list.state
        XCTAssertEqual(state.machines.map(\.name), ["2024", "lua", "oficina", "sol"])
        try await list.addManual("mapa")
        XCTAssertEqual(try DeviceStorage.Names(storage: files.device).load(), written + ["mapa"])
        // Whoever asks later gets the same trust, and the epochs are of the folder of this device.
        XCTAssertTrue(trust === temporary().trust())
        // Locking hides the added Machines without calling them damaged. Unlocking brings them back.
        await events.changed(locking: true)?.value
        state = await list.state
        XCTAssertTrue(state.manualReadFailed)
        var problem = await trust.recoveryStatus().problem
        XCTAssertEqual(problem, .unavailableNow)
        XCTAssertEqual(state.manualCondition, .unavailableNow)
        await MainActor.run { XCTAssertTrue(events.locked); XCTAssertNil(events.problem) }
        asked.value = false
        await events.changed()?.value
        state = await list.state
        XCTAssertFalse(state.manualReadFailed)
        XCTAssertTrue(asked.value)
        problem = await trust.recoveryStatus().problem
        XCTAssertNil(problem)
        // Nothing was blocked, so another event does not ask the network again.
        asked.value = false
        await events.changed()?.value
        XCTAssertFalse(asked.value)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.device.url("registrations/epochs").path))
        let epochs = await trust.currentEpochs()
        XCTAssertEqual(Set(epochs?.keys.map(\.name) ?? []), ["lua", "mapa", "sol"])
        var one = try await list.editOptions(for: id("lua"))
        var two = try await list.editOptions(for: id("sol"))
        one.loginUser = "piloto"
        two.autoTmux = true
        try await list.save(one)
        try await list.save(two)
        try await list.opened(XCTUnwrap(state.machines.first { $0.name == "lua" }))
        state = await list.state
        XCTAssertEqual(state.recent.map(\.name), ["lua"])
        XCTAssertTrue(state.machines.contains { $0.autoTmux && $0.name == "sol" })
        XCTAssertTrue(state.machines.contains { $0.loginUser == "piloto" && $0.name == "lua" })
        XCTAssertEqual(state.source?.seed, "atlas")
        let cache = try XCTUnwrap(DeviceStorage.Cache(storage: files.device).load())
        XCTAssertEqual(cache.machines.map(\.name), ["2024", "oficina"])
        XCTAssertEqual(cache.source, state.source)
        // The protected cache refuses a repeated full name too, and keeps what it had.
        let row = try XCTUnwrap(cache.machines.first)
        let repeated = MachineCache(machines: [row, row], source: cache.source)
        XCTAssertThrowsError(try DeviceStorage.Cache(storage: files.device).save(repeated))
        XCTAssertEqual(try DeviceStorage.Cache(storage: files.device).load()?.machines, cache.machines)
        try await checkReportedOptions(in: list, files: files)
        try Data("invalid".utf8).write(to: files.device.url("manual"))
        do {
            try await list.addManual("mar")
            XCTFail("Manual entries were overwritten")
        } catch {}
        state = await list.state
        XCTAssertTrue(state.manualReadFailed)
        XCTAssertEqual(state.manualCondition, .damaged)
        XCTAssertEqual(try Data(contentsOf: files.device.url("manual")), Data("invalid".utf8))
        try await list.addManual("mar") { name in name == "mar" }
        state = await list.state
        XCTAssertFalse(state.manualReadFailed)
        XCTAssertEqual(state.machines.map(\.name), ["2024", "mar", "oficina"])
        try files.write(Data("invalid".utf8), to: .options)
        let repair = try XCTUnwrap(try files.damaged(.options))
        var draftOptions = try await repair.editOptions(id("mar"), in: list)
        draftOptions.autoTmux = true
        XCTAssertEqual(try files.read(.options), Data("invalid".utf8))
        try await repair.save(draftOptions, in: list)
        let saved = try await list.editOptions(for: id("mar"))
        XCTAssertTrue(saved.autoTmux)
        do {
            try await repair.save(draftOptions, in: list)
            XCTFail("Obsolete options replacement")
        } catch {}
        try Data("invalid".utf8).write(to: files.device.url("cache"))
        XCTAssertThrowsError(try DeviceStorage.Cache(storage: files.device).load())
        try files.write(Data("invalid".utf8), to: .recent)
        await list.opened(list.state.machines.first { $0.name == "mar" }!)
        state = await list.state
        XCTAssertEqual(state.recent.map(\.name), ["mar"])
    }

    // MachineList.shared owns this process's stores throughout the hosted suite.
    private func checkUnreadableSeedsBlockNormalSave(in list: MachineList, files: PreferenceFiles) async throws {
        let original = try XCTUnwrap(try files.read(.seeds))
        var draft = try await list.editSeeds()
        draft.input = "farol"
        XCTAssertTrue(draft.prepareToSave())
        for bytes in [Data([0]), Data(#"["atlas","atlas"]"#.utf8)] {
            try files.write(bytes, to: .seeds)
            do {
                try await list.save(draft)
                XCTFail("Unconfirmed replacement of unreadable Seeds")
            } catch { XCTAssertEqual(error, .load) }
            XCTAssertEqual(try files.read(.seeds), bytes)
        }
        try files.write(original, to: .seeds)
    }

    private func id(_ name: String) throws -> MachineID { try XCTUnwrap(MachineID(name)) }

    private func checkReportedOptions(in list: MachineList, files: PreferenceFiles) async throws {
        XCTAssertThrowsError(try ManualAddress("2024"))
        var numeric = try await list.editOptions(for: id("2024.exemplo.ts.net"))
        numeric.autoTmux = true
        try await list.save(numeric)
        let rows = await list.state.machines
        XCTAssertTrue(rows.contains { $0.magicDNSName == "2024.exemplo.ts.net" && $0.autoTmux })
        XCTAssertTrue(rows.contains { $0.name == "lua" && $0.loginUser == "piloto" })
        XCTAssertNil(try files.damaged(.options))
    }

    #if TAILTERMTEST && targetEnvironment(simulator)
    /// XCUITest has no way to run a custom accessibility action, so this runs the ones that the sheet
    /// registers on each Seed, as VoiceOver would.
    @MainActor
    func testAccessibilityActionsReorderSeedsUpToTheEnds() async throws {
        let composition = temporary()
        let files = composition.files
        try files.write(Data(#"["acorn","pine","elm"]"#.utf8), to: .seeds)
        // Not composition.trust(), which is one for the whole process.
        let trust = TrustStore(adapter: files.device, directory: files.device.root, manual: DeviceStorage.Names(storage: files.device),
                               unlocked: files.device.unlocked, hasDrafts: files.device.hasDrafts)
        let list = MachineList(stores: files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        let services = MachineServices(list: list, files: files, trust: trust, keys: KeyPreferences(files: files), sample: false,
                                       fictional: true, workspaceExample: false, dialer: TransportDialer(), access: nil)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PreferenceSheet(destination: .seeds, services: services,
                                                                                  window: MachinesWindow()))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }

        try await checkMoves("acorn", ["Mover para baixo"], in: window)
        try await checkMoves("pine", ["Mover para cima", "Mover para baixo"], in: window)
        try await checkMoves("elm", ["Mover para cima"], in: window)
        try await run("Mover para baixo", of: "acorn", in: window)
        try await checkMoves("pine", ["Mover para baixo"], in: window)
        try await run("Mover para cima", of: "elm", in: window)
        try await checkMoves("acorn", ["Mover para cima"], in: window)
        try await checkMoves("elm", ["Mover para cima", "Mover para baixo"], in: window)
        // Nothing is written before Salvar.
        let before = try await list.editSeeds().names
        XCTAssertEqual(before, ["acorn", "pine", "elm"])

        let save = try await element(labeled: "Salvar", in: window)
        XCTAssertTrue(save.accessibilityActivate())
        var names = before
        for _ in 0..<500 where names == before {
            try await Task.sleep(for: .milliseconds(10))
            names = try await list.editSeeds().names
        }
        XCTAssertEqual(names, ["pine", "elm", "acorn"])
    }

    @MainActor
    private func checkMoves(_ name: String, _ expected: [String], in window: UIWindow,
                            line: UInt = #line) async throws {
        // The sheet draws again after a move.
        var found: [String] = []
        for _ in 0..<500 {
            found = accessible(labeled: "Mover " + name, in: window)?.accessibilityCustomActions?.map(\.name) ?? []
            if found == expected { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(found, expected, name, line: line)
    }

    @MainActor
    private func run(_ action: String, of name: String, in window: UIWindow) async throws {
        let row = try await element(labeled: "Mover " + name, in: window)
        let custom = try XCTUnwrap(row.accessibilityCustomActions?.first { $0.name == action })
        if let handler = custom.actionHandler {
            XCTAssertTrue(handler(custom))
        } else {
            _ = try XCTUnwrap(custom.target as? NSObject).perform(custom.selector, with: custom)
        }
    }

    @MainActor
    private func element(labeled label: String, in window: UIWindow) async throws -> NSObject {
        for _ in 0..<500 where accessible(labeled: label, in: window) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        return try XCTUnwrap(accessible(labeled: label, in: window), label)
    }

    @MainActor
    private func accessible(labeled label: String, in window: UIWindow) -> NSObject? {
        // Kept alive: the address of one that was freed could be given to the next.
        var queue: [NSObject] = [window], seen: [ObjectIdentifier: NSObject] = [:]
        while let next = queue.popLast() {
            guard seen.updateValue(next, forKey: ObjectIdentifier(next)) == nil else { continue }
            if next.accessibilityLabel == label { return next }
            if let elements = next.accessibilityElements {
                queue += elements.compactMap { $0 as? NSObject }
            } else {
                let count = next.accessibilityElementCount()
                if count != NSNotFound {
                    queue += (0..<count).compactMap { next.accessibilityElement(at: $0) as? NSObject }
                }
            }
            if let view = next as? UIView { queue += view.subviews }
        }
        return nil
    }
    #endif

    func testKeyPreferencesAndInvalidData() async throws {
        let files = temporary().files
        let keys = KeyPreferences(files: files)
        var editor = KeyEditor()
        editor.edit(.step(.escape, .down))
        editor.edit(.toggle(.alt))
        let encoded = try XCTUnwrap(editor.beginSave())
        try await keys.save(encoded, physical: true)
        let restored = try await KeyPreferences(files: files).load()
        XCTAssertEqual(restored.editor.draft, editor.draft)
        XCTAssertTrue(restored.physical)
        try files.write(Data([0]), to: .keys)
        let damaged = try await keys.load()
        XCTAssertTrue(damaged.damaged)
        XCTAssertEqual(damaged.editor.draft, KeyLayout())
        XCTAssertEqual(try files.read(.keys), Data([0]))
        var feedback = await keys.saveFeedback(replacing: damaged)
        XCTAssertTrue(feedback.failed)
        XCTAssertNil(feedback.change)
        try await keys.save(encoded, physical: false, replacing: damaged)
        feedback = await keys.saveFeedback(replacing: damaged)
        XCTAssertFalse(feedback.failed)
        XCTAssertEqual(feedback.change, .edited)
        do {
            try await keys.save(encoded, physical: true, replacing: damaged)
            XCTFail("Obsolete key replacement")
        } catch {}
    }

    func testInvalidSeedsAreNotMissingAndReadErrorsAreNotDamage() throws {
        let files = temporary().files
        for bytes in [#"["a","a"]"#, #"["a.b"]"#, #"["UPPER"]"#, "null"] {
            try files.write(Data(bytes.utf8), to: .seeds)
            XCTAssertNotNil(try files.damaged(.seeds))
        }
        try files.write(Data("[]".utf8), to: .seeds)
        XCTAssertNil(try files.damaged(.seeds))
        let blocked = temporary().files
        try FileManager.default.createDirectory(at: blocked.root.appendingPathComponent("seeds"),
                                                withIntermediateDirectories: true)
        XCTAssertThrowsError(try blocked.damaged(.seeds))
    }

    func testProtectedReplacementExcludesDirectoryAndFileBeforePublication() throws {
        let files = temporary().files
        let destination = files.root.appendingPathComponent("seeds")
        let system = PreferenceFiles.FileIO()
        let original = Data([1])
        try files.write(original, to: .seeds)
        var excluded: [URL] = []
        var staged: URL?
        var io = system
        io.attributes = { url, values in
            XCTAssertTrue(try files.read(.seeds) == original)
            XCTAssertEqual(values.isExcludedFromBackup, true)
            excluded.append(url)
            try system.attributes(url, values)
        }
        io.create = { data, url, options in
            XCTAssertEqual(excluded, [files.root])
            XCTAssertTrue(options.contains(.completeFileProtection))
            XCTAssertTrue(options.contains(.withoutOverwriting))
            XCTAssertNotEqual(url, destination)
            staged = url
            try system.create(data, url, options)
        }
        try files.write(Data([2]), to: .seeds, using: io)
        XCTAssertEqual(excluded, [files.root, try XCTUnwrap(staged)])
        XCTAssertEqual(try files.read(.seeds), Data([2]))
        #if os(iOS)
        for url in [files.root, destination] {
            XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        }
        #if !targetEnvironment(simulator)
        let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .complete)
        #endif
        #endif
        io.attributes = { url, values in
            guard url == files.root else { throw StorageFailure.save }
            try system.attributes(url, values)
        }
        io.create = system.create
        XCTAssertThrowsError(try files.write(Data([3]), to: .seeds, using: io))
        XCTAssertEqual(try files.read(.seeds), Data([2]))
    }

    func testSaveFeedbackDistinguishesFailureFromConflict() throws {
        let files = temporary().files
        try files.write(Data([0]), to: .seeds)
        let damaged = try XCTUnwrap(try files.damaged(.seeds))
        let failure = files.saveFeedback(damage: nil)
        XCTAssertTrue(failure.failed)
        XCTAssertNil(failure.change)
        try files.write(Data(#"["brisa"]"#.utf8), to: .seeds)
        let conflict = files.saveFeedback(damage: damaged)
        XCTAssertFalse(conflict.failed)
        XCTAssertEqual(conflict.change, .edited)
        // Saving the same thing again would never work: the sheet offers what is saved now.
        let stale = files.saveFeedback(damage: nil, error: StorageFailure.stale)
        XCTAssertTrue(stale.change == .edited && !stale.failed)
        let removed = files.saveFeedback(damage: nil, error: StorageFailure.removed)
        XCTAssertTrue(removed.change == .removed && !removed.failed)
        XCTAssertTrue(files.saveFeedback(damage: nil, error: StorageFailure.save).failed)
    }
}
