import Foundation
import Drafts
import Synchronization
@testable import Machines
import Testing
@testable import Tailterm

/// What the screens of the damaged storage say and do, over the storage of the product.
@MainActor
struct RecoveryScreenTests {
    private let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let service = "test.tailterm." + UUID().uuidString

    private typealias Opened = (device: DeviceStorage, trust: TrustStore, list: MachineList, composition: DeviceComposition)

    private func open() throws -> Opened { try Self.open(support: support, service: service) }

    private nonisolated static func open(support: URL, service: String) throws -> Opened {
        let composition = DeviceComposition(arguments: [], support: support, service: service)
        composition.availability.value = true
        let device = composition.files.device
        try device.prepare()
        let trust = TrustStore(adapter: device, directory: device.root, manual: DeviceStorage.Names(storage: device),
                               cache: DeviceStorage.Cache(storage: device), unlocked: device.unlocked,
                               hasDrafts: device.hasDrafts)
        let list = MachineList(stores: composition.files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        return (device, trust, list, composition)
    }

    private func clean() { Self.clean(support: support, service: service) }

    private nonisolated static func clean(support: URL, service: String) {
        try? AppleVault(service: service).remove()
        try? FileManager.default.removeItem(at: support)
    }

    private func withTestStorage(_ work: () async throws -> Void) async throws {
        let support = support, service = service
        let cleanup: @Sendable () -> Void = { Self.clean(support: support, service: service) }
        let disk = DiskDesk()
        do { try await work() }
        catch { await disk.run(cleanup); throw error }
        await disk.run(cleanup)
    }

    private func openOnDisk() async throws -> Opened {
        let support = support, service = service
        return try await DiskDesk().run { try Self.open(support: support, service: service) }
    }

    /// Answers the question as its alert does, and returns what the alert said.
    private func answer(_ reset: TrustReset, _ yes: Bool) async -> ResetQuestion? {
        for _ in 0..<2000 where !reset.question.asking { try? await Task.sleep(for: .milliseconds(1)) }
        let subject = reset.question.asking ? reset.question.subject : nil
        reset.question.reply(yes)
        return subject
    }

    @Test func oneProblemAtATimeAndOnlyDamageOffersTheReset() throws {
        #expect(ProtectionNotice(.ready, nil, added: .intact) == nil && ProtectionNotice(.waiting, nil, added: .intact) == nil)
        for problem in [RecoveryProblem.unavailableNow, .orphanKey, .synchronizationPending] {
            let notice = try #require(ProtectionNotice(.ready, problem, added: .intact))
            #expect(!notice.resets)
            // Its retry reads the added Machines again too.
            #expect(AddedNotice(.damaged, below: notice) == nil && AddedNotice(.unavailableNow, below: notice) == nil)
        }
        for scope in [ResetScope.trust, .trustAndRegistrations] {
            let notice = try #require(ProtectionNotice(.ready, .damaged(scope), added: .intact))
            #expect(notice.resets)
            #expect(AddedNotice(.damaged, below: notice)?.action == nil)
            #expect(AddedNotice(.damaged, below: notice)?.text == "Primeiro, redefina a confiança.")
            // Without storage nothing is known to be damaged.
            let storage = try #require(ProtectionNotice(.unavailable(.other), .damaged(scope), added: .intact))
            #expect(!storage.resets && storage.title.contains("armazenamento"))
        }
        let full = ProtectionNotice(.unavailable(.space), nil, added: .intact), other = ProtectionNotice(.unavailable(.other), nil, added: .intact)
        #expect(full?.title == other?.title && full?.text != other?.text)
        #expect(AddedNotice(.intact, below: nil) == nil)
        #expect(AddedNotice(.unavailableNow, below: nil)?.action == .retry)
        #expect(AddedNotice(.damaged, below: nil)?.action == .add)
        // Neither the "+" nor the empty list offers an addition that would be refused.
        #expect(AddedNotice.canAdd(.intact, below: nil) && AddedNotice.canAdd(.damaged, below: nil))
        #expect(!AddedNotice.canAdd(.unavailableNow, below: nil) && !AddedNotice.canAdd(.intact, below: full))
    }

    /// The registrations are gone. Whether the added Machines stay depends on their own list.
    @Test(arguments: [RecordCondition.intact, .unavailableNow, .damaged])
    func theNoticePromisesOnlyWhatCanBeRead(_ added: RecordCondition) throws {
        let notice = try #require(ProtectionNotice(.ready, .damaged(.trustAndRegistrations), added: added))
        let kept = added == .damaged ? "Seus textos não salvos continuam neste aparelho."
                                     : "Suas máquinas e seus textos não salvos continuam neste aparelho."
        #expect(notice.text == "Por segurança, novas conexões estão bloqueadas. " + kept)
        #expect(notice.resets)
    }

    @Test func theQuestionNeverPromisesWhatCannotBeRead() {
        for scope in [ResetScope.trust, .trustAndRegistrations] {
            for manual in [RecordCondition.intact, .damaged, .unavailableNow] {
                for drafts in [RecordCondition.intact, .damaged, .unavailableNow] {
                    let text = ResetQuestion(scope: scope, manual: manual, drafts: drafts).message
                    #expect(text.contains("Suas máquinas adicionadas") == (manual == .intact))
                    #expect(text.contains("já está ilegível") == (manual == .damaged))
                    #expect(text.contains("não pôde ser lida agora") == (manual == .unavailableNow))
                    #expect(text.contains("adicionar de novo à mão") == (manual != .intact))
                    #expect(text.contains("Pode haver textos não salvos que não abrem agora. Nenhum é apagado.") == (drafts != .intact))
                    #expect(text.contains("Se houver textos não salvos, eles continuam neste aparelho.") == (scope == .trust && drafts == .intact))
                    #expect(text.contains("Se houver textos não salvos, eles continuam neste aparelho, mas não vão mais abrir pela máquina.")
                            == (scope == .trustAndRegistrations && drafts == .intact))
                    #expect(!text.contains("em Ajustes"))
                    #expect(!text.contains("  ") && text.hasSuffix("."))
                }
            }
        }
    }

    /// The list is intact, but the folder of the registrations is gone. The way out keeps the list.
    @Test func losingTheRegistrationsKeepsTheAddedMachines() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        try await app.list.addManual("sol")
        let names = try Data(contentsOf: app.device.url("manual"))
        try FileManager.default.removeItem(at: app.device.url("registrations"))
        #expect(await app.trust.recoveryStatus().problem == .damaged(.trustAndRegistrations))
        #expect(await app.list.state.manualCondition == .intact)
        await #expect(throws: (any Error).self) { try await app.list.addManual("mar") { _ in true } }

        let reset = TrustReset()
        async let done: Void = reset.start(app.trust) {}
        let question = await answer(reset, true)
        await done
        #expect(question == ResetQuestion(scope: .trustAndRegistrations, manual: .intact, drafts: .intact))
        #expect(reset.phase == .idle)
        #expect(try Data(contentsOf: app.device.url("manual")) == names)
        try await app.list.addManual("mar")
        let again = try open()
        #expect(await again.trust.recoveryStatus().problem == nil)
        #expect(await again.list.state.machines.map(\.name) == ["lua", "mar", "sol"])
    }

    /// The window closes while the storage is still being read, before there is a question.
    @Test func aClosedWindowIsNeverAsked() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        try app.device.replace(Data([1]))
        try Data([0]).write(to: app.device.url("trust"))
        let reset = TrustReset()
        reset.question.enter()
        var finished = false
        let closed = Task {
            await reset.start(app.trust) { Issue.record("Nobody agreed") }
            finished = true
        }
        reset.question.leave()
        for _ in 0..<2000 where !finished { try await Task.sleep(for: .milliseconds(1)) }
        #expect(finished && !reset.question.asking && reset.phase == .idle)
        // With the defect, let the test end.
        reset.question.reply(false)
        await closed.value
        #expect(try Data(contentsOf: app.device.url("trust")) == Data([0]))
        reset.question.enter()
        async let again: Void = reset.start(app.trust) {}
        #expect(await answer(reset, false)?.scope == .trust)
        await again
    }

    /// Turning an iPad exchanges the screen that asks for another. SwiftUI does not promise which comes first.
    @Test(arguments: [true, false])
    func turningTheDeviceNeverRefusesTheReset(_ newFirst: Bool) async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        try app.device.replace(Data([1]))
        try Data([0]).write(to: app.device.url("trust"))
        let reset = TrustReset()
        func turn() {
            if newFirst { reset.question.enter() }
            reset.question.leave()
            if !newFirst { reset.question.enter() }
        }
        reset.question.enter()
        turn()
        try await Task.sleep(for: .milliseconds(700))
        async let first: Void = reset.start(app.trust) { Issue.record("Nobody agreed") }
        #expect(await answer(reset, false)?.scope == .trust)
        await first
        // With the question open, it stays until somebody answers it, also if its alert closed with the old screen.
        var finished = false
        async let second: Void = reset.start(app.trust) { finished = true }
        for _ in 0..<2000 where !reset.question.asking { try await Task.sleep(for: .milliseconds(1)) }
        turn()
        reset.question.asking = false
        for _ in 0..<3000 where !reset.question.asking { try await Task.sleep(for: .milliseconds(1)) }
        #expect(reset.question.asking)
        reset.question.reply(true)
        await second
        #expect(finished)
        #expect(await app.trust.recoveryStatus().problem == nil)
    }

    /// Any number of turns, in any order and at any pace, against the rule of the contract:
    /// it answers no only after half a second in a row without a screen, and otherwise the alert comes back.
    @Test func onlyAContinuousAbsenceAnswersNo() async {
        var random = Steps(state: 102)
        var refused = 0, returned = 0, pairs = 0
        for round in 0..<600 {
            let time = Timeline()
            let question = Confirmation<Int> { time.add($0, $1) }
            question.enter()
            time.advance(1000)
            var result: Bool?
            let asked = Task { result = await question.ask(round) }
            while !question.asking { await Task.yield() }
            var screens = 1, absent: Int?, left = false
            for _ in 0..<Int.random(in: 1...8, using: &random) {
                let wait = [0, 1, 150, 350, 499, 500, 650, 900].randomElement(using: &random)!
                time.advance(wait)
                if let since = absent, time.now - since >= 500 { break }
                if screens > 0 && (screens == 2 || Bool.random(using: &random)) {
                    screens -= 1
                    left = true
                    question.leave()
                    // The system may close the alert with its screen.
                    if Bool.random(using: &random) { question.asking = false }
                    if screens == 0 { absent = time.now }
                } else {
                    screens += 1
                    absent = nil
                    question.enter()
                }
            }
            if let since = absent {
                time.advance(max(0, since + 499 - time.now))
                if time.now == since + 499 {
                    for _ in 0..<3 { await Task.yield() }
                    #expect(result == nil, "Refused before half a second, round \(round)")
                }
                time.advance(max(0, since + 500 - time.now))
                #expect(!question.asking)
                await asked.value
                #expect(result == false)
                refused += 1
            } else {
                // Let everything settle, and look at every step for the change that shows the alert again.
                var changes: [Bool] = []
                for _ in 0..<700 { time.advance(1); changes.append(question.asking) }
                #expect(result == nil && question.asking, "The question is lost, round \(round)")
                if left && zip(changes, changes.dropFirst()).contains(where: { !$0 && $1 }) { returned += 1 }
                if left { pairs += 1 }
                question.reply(true)
                await asked.value
                #expect(result == true)
            }
        }
        #expect(refused > 50 && pairs > 50)
        // The rest had already come back during a long pause between two turns.
        #expect(returned > pairs / 2)
    }

    /// Turning with the alert on the screen: the value has to change for the new screen to show it, each time.
    @Test(arguments: [1, 2, 3])
    func theOpenQuestionComesBackAfterTurning(_ turns: Int) async {
        for newFirst in [true, false] {
            let time = Timeline()
            let question = Confirmation<Int> { time.add($0, $1) }
            question.enter()
            var result: Bool?
            let asked = Task { result = await question.ask(1) }
            while !question.asking { await Task.yield() }
            // The first screen is no turn, and the alert does not blink.
            for _ in 0..<700 { time.advance(1); #expect(question.asking) }
            for _ in 0..<turns {
                if newFirst { question.enter() }
                question.leave()
                if !newFirst { time.advance(200); question.enter() }
                time.advance(350)
            }
            #expect(question.asking)
            time.advance(150)
            #expect(!question.asking)
            time.advance(100)
            #expect(question.asking && result == nil)
            question.reply(true)
            await asked.value
            #expect(result == true)
        }
    }

    /// The folder opens and one text in it does not. Looking changes nothing.
    @Test func theQuestionNeverPromisesAnUnreadableDraft() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        let machine = try #require(MachineID("lua"))
        let scope = DraftScope(try await app.trust.begin(for: machine, scene: UUID()))
        let drafts = try app.device.drafts()
        for name in ["a", "b"] {
            let visit = try await drafts.load(scope, path: Data("/\(name)".utf8))
            try await drafts.store(Edit(text: name, crlf: false, finalNewline: false,
                                        base: Version(size: 0, seconds: nil, sha256: Data(repeating: 0, count: 32)),
                                        revision: 1), generation: visit.generation)
        }
        try app.device.replace(Data([1]))
        try Data([0]).write(to: app.device.url("trust"))
        let folder = app.device.url("drafts")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(files.count == 2)
        // Another window may be in the middle of a write.
        let staging = folder.appendingPathComponent(UUID().uuidString + ".staging")
        try Data([1]).write(to: staging)
        let ledger = try Data(contentsOf: app.device.url("draft-ledger"))
        func asked() async -> ResetQuestion? {
            let reset = TrustReset()
            async let done: Void = reset.start(app.trust) {}
            let question = await answer(reset, false)
            await done
            return question
        }
        #expect(await asked()?.message.contains("eles continuam neste aparelho") == true)

        let good = try Data(contentsOf: files[0])
        try good.prefix(good.count - 1).write(to: files[0])
        #expect(await asked()?.message.contains("eles continuam neste aparelho") == false)
        #expect(app.device.draftStatus == .unavailableNow)
        try good.write(to: files[0])
        #expect(app.device.draftStatus == .intact)
        // A lost key is not replaced by a question.
        let installation = try JSONDecoder().decode(DraftLedger.self, from: ledger).installation.uuidString
        try app.device.vault.remove(installation + ".1.content")
        #expect(app.device.draftStatus == .unavailableNow)
        #expect(try Data(contentsOf: app.device.url("draft-ledger")) == ledger)
        #expect(try app.device.vault.read(installation + ".2.content") == nil)
        #expect(FileManager.default.fileExists(atPath: staging.path))
    }

    /// The ledger is good and the folder does not open: do not promise that the texts can be used.
    @Test func theQuestionNoticesAFolderOfDraftsThatDoesNotOpen() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        _ = try app.device.drafts()
        #expect(app.device.draftStatus == .intact)
        try app.device.replace(Data([1]))
        try Data([0]).write(to: app.device.url("trust"))
        let folder = app.device.url("drafts")
        try? FileManager.default.removeItem(at: folder)
        try Data([7]).write(to: folder)
        let reset = TrustReset()
        async let asked: Void = reset.start(app.trust) {}
        let question = await answer(reset, true)
        await asked
        #expect(question?.drafts == .unavailableNow)
        #expect(question?.message.contains("eles continuam neste aparelho") == false)
        #expect(try Data(contentsOf: folder) == Data([7]))
    }

    @Test func declinedFailedAndChangedResets() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        try app.device.replace(Data([1]))
        try Data([0]).write(to: app.device.url("trust"))
        let reset = TrustReset()

        async let no: Void = reset.start(app.trust) { Issue.record("Declined") }
        #expect(await answer(reset, false)?.scope == .trust)
        await no
        #expect(reset.phase == .idle)
        #expect(try Data(contentsOf: app.device.url("trust")) == Data([0]))

        // The registrations break while the question waits: it asks again, about both.
        async let changed: Void = reset.start(app.trust) {}
        for _ in 0..<2000 where !reset.question.asking { try await Task.sleep(for: .milliseconds(1)) }
        try Data([0]).write(to: app.device.url("registrations/epochs"))
        #expect(await answer(reset, true)?.scope == .trust)
        #expect(await answer(reset, false)?.scope == .trustAndRegistrations)
        await changed
        #expect(try Data(contentsOf: app.device.url("trust")) == Data([0]))

        // A folder in the place of the copy makes the reset fail. The damage stays, and so does the way out.
        try Data([0]).write(to: app.device.url("recovery"))
        async let failed: Void = reset.start(app.trust) { Issue.record("Failed") }
        _ = await answer(reset, true)
        await failed
        #expect(reset.phase == .failed)
        // Another window may finish what this one could not.
        #expect(reset.shown(below: ProtectionNotice(.ready, .damaged(.trust), added: .intact)) == .failed)
        #expect(reset.shown(below: nil) == .idle)
        #expect(reset.shown(below: ProtectionNotice(.ready, .synchronizationPending, added: .intact)) == .idle)
        #expect(await app.trust.recoveryStatus().problem == .damaged(.trustAndRegistrations))
        try FileManager.default.removeItem(at: app.device.url("recovery"))
        var finished = false
        async let again: Void = reset.start(app.trust) { finished = true }
        _ = await answer(reset, true)
        await again
        #expect(finished && reset.phase == .idle)
        #expect(await app.trust.recoveryStatus().problem == nil)
        #expect(await app.list.state.machines.map(\.name) == ["lua"])
    }

    /// With more than the list damaged, adding is not a way around the reset.
    @Test(arguments: ["registrations", "trust"])
    func addingNeverHidesOtherDamage(_ lost: String) async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        try app.device.replace(Data([1]))
        try Data([0]).write(to: app.device.url("manual"))
        if lost == "trust" { try Data([0]).write(to: app.device.url("trust")) }
        else { try FileManager.default.removeItem(at: app.device.url("registrations")) }
        for app in [app, try open()] {
            await #expect(throws: (any Error).self) {
                try await app.list.addManual("sol") { _ in Issue.record("Asked over other damage"); return true }
            }
        }
        #expect(try Data(contentsOf: app.device.url("manual")) == Data([0]))
        #expect(FileManager.default.fileExists(atPath: app.device.url("registrations").path) == (lost == "trust"))
        guard case .damaged = await app.trust.recoveryStatus().problem else { Issue.record("The damage vanished"); return }
    }

    /// The registrations are damaged and the list is not: unlocking shows the list again.
    @Test func unlockingShowsAnIntactListBelowTheDamage() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        try Data([0]).write(to: app.device.url("registrations/epochs"))
        let unlocked = LockedFlag(false)
        let events = DeviceEvents(available: { unlocked.value }, composition: app.composition, trust: app.trust)
        await events.start()
        events.attach(app.list)
        let states = await app.list.states()
        var condition: RecordCondition?
        let reading = Task { for await state in states { condition = state.manualCondition } }
        defer { reading.cancel() }
        for _ in 0..<2000 where condition == nil { try await Task.sleep(for: .milliseconds(1)) }
        #expect(condition == .unavailableNow)
        unlocked.value = true
        await events.changed()?.value
        for _ in 0..<2000 where condition != .intact { try await Task.sleep(for: .milliseconds(1)) }
        #expect(condition == .intact)
        #expect(events.problem == .damaged(.trustAndRegistrations))
    }

    /// "Tentar de novo" reads the trust again, with no event of the system.
    @Test func tryingAgainReadsTheTrust() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        try app.device.replace(Data([1]))
        let url = app.device.url("trust")
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let events = DeviceEvents(available: { true }, composition: app.composition, trust: app.trust)
        await events.start()
        await events.changed()?.value
        #expect(events.problem == .unavailableNow)
        try FileManager.default.removeItem(at: url)
        try Data([0]).write(to: url)
        await events.retry()?.value
        #expect(events.problem == .damaged(.trust))
        #expect(events.retries == 1 && !events.retrying)
    }

    /// Registrations that cannot even be read are damage only when the owner tries again and they still fail.
    @Test func onlyTryingAgainConfirmsUnreadableRegistrations() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        let events = DeviceEvents(available: { true }, composition: app.composition, trust: app.trust)
        await events.start()
        await events.changed()?.value
        #expect(events.problem == nil)
        let url = app.device.url("registrations/epochs")
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        for _ in 0..<3 {
            await events.changed()?.value
            #expect(events.problem == .unavailableNow)
        }
        await events.retry()?.value
        #expect(events.problem == .damaged(.trustAndRegistrations))
    }

    /// A storage that comes and goes changes the answer at every reading. The events read once each.
    /// One status may read the file once or twice, so both rhythms have to stop.
    @Test(arguments: [2, 3])
    func aStorageThatComesAndGoesIsNotReadForever(_ rhythm: Int) async throws {
        let storage = Unsteady(fails: rhythm)
        let folder = support.appendingPathComponent("unsteady")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { clean() }
        let trust = TrustStore(adapter: storage, directory: folder, manual: DeviceStorage.Names(storage: try open().device),
                               unlocked: { true }, hasDrafts: { false })
        let composition = DeviceComposition(arguments: [], support: support, service: service)
        let events = DeviceEvents(available: { true }, composition: composition, trust: trust)
        await events.start()
        await events.changed()?.value
        try await Task.sleep(for: .milliseconds(200))
        let first = storage.reads.withLock { $0 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(storage.reads.withLock { $0 } == first && first < 40)
    }

    /// One event, one check. Without registrations a check reads the file twice, so compare with one alone.
    @Test func eachEventReadsTheTrustOnce() async throws {
        let storage = Unsteady(fails: nil)
        let folder = support.appendingPathComponent("steady")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { clean() }
        let trust = TrustStore(adapter: storage, directory: folder, manual: DeviceStorage.Names(storage: try open().device),
                               unlocked: { true }, hasDrafts: { false })
        await trust.protectedDataDidChange()
        let one = storage.reads.withLock { $0 }
        let composition = DeviceComposition(arguments: [], support: support, service: service)
        let events = DeviceEvents(available: { true }, composition: composition, trust: trust)
        await events.start()
        await events.changed()?.value
        // The first event also starts to listen to the trust.
        try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<3 {
            let before = storage.reads.withLock { $0 }
            await events.changed()?.value
            try await Task.sleep(for: .milliseconds(50))
            #expect(storage.reads.withLock { $0 } - before == one)
        }
    }

    /// The list read with the device locked may arrive only after it is unlocked.
    @Test func aListFromTheLockIsNotShownAfterUnlocking() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        let unlocked = LockedFlag(false)
        let events = DeviceEvents(available: { unlocked.value }, composition: app.composition, trust: app.trust)
        await events.start()
        let old = await app.list.state
        #expect(old.manualCondition == .unavailableNow && events.holds(old))
        unlocked.value = true
        let reading = events.changed()
        #expect(events.holds(old))
        #expect(await !events.holds(app.list.state))
        await reading?.value
        // From here on it is a failure of the storage, and the window shows it.
        #expect(!events.holds(old))
        events.changed(locking: true)
        #expect(events.holds(old))
    }

    /// The device locks while the storage is being read. That failure says nothing about the files.
    @Test func lockingDuringAReadingIsNotAProblem() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        let unlocked = LockedFlag(true)
        let events = DeviceEvents(available: { unlocked.value }, composition: app.composition, trust: app.trust)
        await events.start()
        await events.changed()?.value
        #expect(events.problem == nil)
        let reading = events.changed()
        unlocked.value = false
        events.changed(locking: true)
        await reading?.value
        #expect(events.problem == nil && events.locked)
        unlocked.value = true
        await events.changed()?.value
        #expect(events.problem == nil && !events.locked)
    }

    @Test(arguments: [false, true])
    func aLockBeforeOrDuringTrustReadingPreventsListUpdates(_ duringRead: Bool) async throws {
        let adapter = Unsteady(fails: nil)
        let trust = TrustStore(testing: adapter, registrations: MachineRegistrations(store: StoredValue()),
                               manual: Unconfirmed())
        let unlocked = LockedFlag(false)
        let composition = DeviceComposition(arguments: [], support: support, service: service)
        let events = DeviceEvents(available: { unlocked.value }, composition: composition, trust: trust, prepare: {})
        await events.start()
        var updates = 0
        events.attach(reread: { updates += 1 }, refresh: { updates += 1 })

        unlocked.value = true
        if duringRead {
            adapter.onRead.withLock { $0 = { unlocked.value = false } }
        }
        let event = try #require(events.changed())
        if !duringRead { unlocked.value = false }
        await event.value

        #expect(!unlocked.value)
        #expect(adapter.reads.withLock { $0 == (duringRead ? 1 : 0) })
        #expect(events.problem == nil && updates == 0)
        unlocked.value = true
        await events.changed()?.value
        #expect(updates == 1)
    }

    /// The device locks and the notice of it is still on the way. What the reading found waits for the next event.
    @Test func aLockNotToldYetHidesWhatTheReadingFound() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        let unlocked = LockedFlag(true)
        let events = DeviceEvents(available: { unlocked.value }, composition: app.composition, trust: app.trust)
        await events.start()
        await events.changed()?.value
        #expect(events.problem == nil)
        try Data([0]).write(to: app.device.url("registrations/epochs"))
        let reading = events.changed()
        unlocked.value = false
        await reading?.value
        #expect(events.problem == nil && !events.locked)
        events.changed(locking: true)
        unlocked.value = true
        await events.changed()?.value
        #expect(events.problem == .damaged(.trustAndRegistrations))
    }

    /// Another window replaced the damaged list first. The name stays typed, and repeating adds it.
    @Test func aConflictKeepsTheTypedName() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("lua")
        try Data([0]).write(to: app.device.url("manual"))
        let left = AddMachine(), right = AddMachine()
        left.entry = "Sol."
        right.entry = "mar"
        async let slow = left.save(in: app.list)
        for _ in 0..<2000 where !left.question.asking { try await Task.sleep(for: .milliseconds(1)) }
        async let fast = right.save(in: app.list)
        for _ in 0..<2000 where !right.question.asking { try await Task.sleep(for: .milliseconds(1)) }
        right.question.reply(true)
        #expect(await fast == .added)
        left.question.reply(true)
        #expect(await slow == .failed)
        #expect(left.failure == .conflict("sol") && left.entry == "Sol.")
        #expect(left.failure?.title == "A lista mudou enquanto você editava")
        #expect(left.failure?.text == "Nada foi substituído. Tente de novo para adicionar sol.")
        #expect(left.failures == 1)
        // The list can be read again, so nothing is asked.
        async let repeated = left.save(in: app.list)
        for _ in 0..<200 where !left.question.asking { try await Task.sleep(for: .milliseconds(1)) }
        #expect(!left.question.asking)
        left.question.reply(false)
        #expect(await repeated == .added)
        #expect(left.failure == nil && left.failures == 1)
        #expect(await app.list.state.machines.map(\.name) == ["mar", "sol"])
    }

    /// The write is there and the disk did not confirm it. Typing the name again in any way finishes it.
    @Test func editingDoesNotTurnAnUnfinishedAdditionIntoADuplicate() async throws {
        let names = Unconfirmed()
        let folder = support.appendingPathComponent("unconfirmed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { clean() }
        let trust = TrustStore(adapter: Unsteady(fails: nil), directory: folder, manual: names,
                               unlocked: { true }, hasDrafts: { false })
        let files = DeviceComposition(arguments: [], support: support, service: service).files
        let list = MachineList(stores: files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        let sheet = AddMachine()
        sheet.entry = "desk"
        #expect(await sheet.save(in: list) == .failed)
        #expect(sheet.failure == .pending("desk"))
        #expect(sheet.failures == 1)
        // Leaving the sheet must not say that it was not saved. Another name really was not.
        #expect(!sheet.losesText)
        sheet.entry = "mesa"
        #expect(sheet.losesText)
        sheet.entry = "desk."
        #expect(sheet.failure == nil && !sheet.losesText)
        #expect(await sheet.save(in: list) == .failed)
        // The same warning again takes the focus again.
        #expect(await sheet.save(in: list) == .failed)
        #expect(sheet.failure == .pending("desk") && sheet.failures == 3)
        // Also after closing the sheet.
        let other = AddMachine()
        #expect(!other.losesText)
        other.entry = "desk"
        #expect(other.losesText)
        #expect(await other.save(in: list) == .failed)
        names.confirms.value = true
        #expect(await other.save(in: list) == .added)
        #expect(await sheet.save(in: list) == .listed)
        #expect(await list.state.machines.map(\.name) == ["desk"])
    }

    /// HM12: the sheet asks before writing, and the answer holds until the name changes.
    @Test func aRepeatedShortNameIsAddedOnlyAfterTheAnswer() async throws {
        defer { clean() }
        let app = try open()
        try await app.list.addManual("nas.tail1234.ts.net")
        let sheet = AddMachine()
        sheet.entry = " NAS "
        #expect(await sheet.save(in: app.list) == .homonyms)
        #expect(sheet.homonyms?.machines.map(\.name) == ["nas.tail1234.ts.net"] && sheet.entry == " NAS ")
        #expect(await app.list.state.machines.count == 1)
        sheet.entry = "nas"
        #expect(sheet.homonyms == nil)
        #expect(await sheet.save(in: app.list) == .homonyms)
        try await app.list.addManual("nas.tail5678.ts.net")
        sheet.acceptHomonyms()
        // Another one appeared: the answer was not about it.
        #expect(await sheet.save(in: app.list) == .homonyms && sheet.homonyms?.asksWhich == true)
        sheet.acceptHomonyms()
        #expect(await sheet.save(in: app.list) == .added && sheet.homonyms == nil)
        #expect(await app.list.state.machines.count == 3)
        #expect(await sheet.save(in: app.list) == .listed)
    }

    @Test func aTemporarilyUnreadableManualListCannotHideAHomonym() async throws {
        try await withTestStorage {
            let names = Unconfirmed()
            names.confirms.value = true
            let app = try await withManualNames(names)
            try await app.addManual("nas.tail1234.ts.net")
            let sheet = AddMachine()
            sheet.entry = "nas"
            // The list comes back as the write would begin.
            names.failedReads.withLock { $0 = 2 }
            #expect(await sheet.save(in: app) == .failed)
            #expect(await app.state.added.map(\.id?.name) == ["nas.tail1234.ts.net"])
            #expect(await sheet.save(in: app) == .homonyms)
            #expect(sheet.homonyms?.machines.map(\.name) == ["nas.tail1234.ts.net"])
            sheet.acceptHomonyms()
            #expect(await sheet.save(in: app) == .added)
        }
    }

    @Test func aWriteFinishedInAnotherWindowClearsTheWarningBeforeNamesReturn() async throws {
        try await withTestStorage {
            let names = Unconfirmed()
            let list = try await withManualNames(names)
            let first = AddMachine(), second = AddMachine()
            first.entry = "desk"
            #expect(await first.save(in: list) == .failed)
            #expect(first.failure == .pending("desk"))
            names.confirms.value = true
            second.entry = "desk"
            #expect(await second.save(in: list) == .added)
            names.failedReads.withLock { $0 = 1 }
            let state = await list.state
            #expect(state.manualCondition == .unavailableNow && state.unfinished.isEmpty)
            first.know(state)
            #expect(first.failure == nil && first.entry == "desk")
            #expect(first.completedMessage == nil)
            let recovered = await list.state
            #expect(recovered.manualCondition == .intact)
            first.know(recovered)
            #expect(first.completedMessage == "desk já está na lista.")
        }
    }

    @Test func aRepairedListCannotTurnReplacementIntoAddition() async throws {
        let names = Unconfirmed()
        names.confirms.value = true
        names.replaceAll(["sol"])
        let list = inMemoryList(names)
        let adding = AddMachine()
        adding.entry = "desk"

        // Reading the form sees the damage. At the write, another window's list is already readable.
        names.nextDamage.withLock { $0 = ManualDamage(identity: Data([1])) }
        #expect(await adding.save(in: list) == .failed)
        #expect(adding.failure == .conflict("desk"))
        #expect(try names.load() == ["sol"])
    }

    @Test func pendingAdditionSurvivesDamageAndShowsWhenTheNameIsConfirmed() async throws {
        let names = Unconfirmed(), first = AddMachine(), second = AddMachine()
        let list = inMemoryList(names)
        first.entry = "desk"
        #expect(await first.save(in: list) == .failed)
        #expect(first.failure == .pending("desk") && first.completedMessage == nil)

        names.reading.withLock { $0 = ManualDamage(identity: Data([1])) }
        let damaged = await list.state
        #expect(damaged.manualCondition == .damaged)
        first.know(damaged)
        #expect(first.failure == .pending("desk") && !first.losesText && first.completedMessage == nil)

        names.reading.withLock { $0 = nil }
        names.confirms.value = true
        second.entry = "desk"
        #expect(await second.save(in: list) == .added)
        first.know(await list.state)
        #expect(first.failure == nil && first.completedMessage == "desk já está na lista.")
        #expect(first.entry == "desk" && !first.losesText)
        first.entry = "sol"
        #expect(first.completedMessage == nil && first.losesText)
    }

    private func inMemoryList(_ names: Unconfirmed) -> MachineList {
        let trust = TrustStore(testing: Unsteady(fails: nil), registrations: MachineRegistrations(store: StoredValue()),
                               manual: names)
        return MachineList(stores: MachineStores(trust: trust, recent: StoredValue(), options: StoredValue(), seeds: StoredValue()),
                           clock: Date.init, query: { _ in nil })
    }

    private func withManualNames(_ names: Unconfirmed) async throws -> MachineList {
        let folder = support.appendingPathComponent("unconfirmed")
        try await DiskDesk().run { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let trust = TrustStore(adapter: Unsteady(fails: nil), directory: folder, manual: names,
                               unlocked: { true }, hasDrafts: { false })
        let files = DeviceComposition(arguments: [], support: support, service: service).files
        return MachineList(stores: files.machines(trust: trust), clock: Date.init, query: { _ in nil })
    }

    /// Remover over the storage of the product: the drafts that it counts are the ones that it erases.
    @Test func removalCountsAndErasesTheDraftsOfTheDevice() async throws {
        defer { clean() }
        let app = try open()
        let desk = try #require(MachineID("desk")), file = Data("/a".utf8)
        try await app.list.addManual("desk")
        func removal() -> MachineRemoval {
            MachineRemoval(desk, list: app.list, drafts: { await RemovalDrafts.read($0, device: app.device, trust: app.trust) }, sessions: { 0 })
        }
        let first = removal()
        await first.open()
        #expect(first.shown?.drafts?.texts == 0 && first.offer == .remove)
        // A draft that is born with the question open is read before anything is erased.
        let scope = DraftScope(try await app.trust.begin(for: desk, scene: UUID()))
        let store = try app.device.drafts()
        let base = Version(size: 1, seconds: 1, sha256: Data(repeating: 1, count: 32))
        try await store.store(Edit(text: "a", crlf: false, finalNewline: true, base: base, revision: 1),
                              generation: store.load(scope, path: file).generation)
        await first.remove(first.revision)
        #expect(first.step == .question && first.changed == .deciding && first.shown?.drafts?.texts == 1)
        #expect(try await !store.copies(scope, path: file).isEmpty)
        await first.remove(first.revision)
        #expect(first.outcome == .removed)
        #expect(try await store.copies(scope, path: file).isEmpty)
        #expect(await app.list.state.machines.isEmpty)
        // Drafts that cannot be read are not none.
        try await app.list.addManual("desk")
        let again = DraftScope(try await app.trust.begin(for: desk, scene: UUID()))
        try await store.store(Edit(text: "b", crlf: false, finalNewline: true, base: base, revision: 1),
                              generation: store.load(again, path: file).generation)
        try Data([0]).write(to: app.device.url("draft-ledger"))
        let last = removal()
        await last.refresh()
        #expect(last.offer == .blocked)
    }

    @Test func aRemovalButtonTapKeepsTheRevisionItDisplayed() async throws {
        try await withTestStorage {
            let app = try await openOnDisk()
            let desk = try #require(MachineID("desk"))
            try await app.list.addManual(desk.name)
            let marks = Mutex<Set<Data>>([])
            let erased = Mutex(false)
            let removal = MachineRemoval(desk, list: app.list, drafts: { _ in
                let current = marks.withLock { $0 }
                return RemovalDrafts(texts: current.count, marks: current) { erased.withLock { $0 = true } }
            }, sessions: { 0 })
            await removal.open()
            try #require(removal.shown != nil)
            let seen = removal.revision
            let tapped = PreferenceSheet.performRemoval(.remove, seen: seen, removal: removal, openSeeds: {}) {
                marks.withLock { $0 = [Data([1])] }
                await removal.refresh()
            }
            await (try #require(tapped)).value
            #expect(removal.revision != seen && removal.shown?.drafts?.texts == 1)
            #expect(removal.outcome == nil && !erased.withLock { $0 })
            let confirmed = PreferenceSheet.performRemoval(.remove, seen: removal.revision, removal: removal, openSeeds: {})
            await (try #require(confirmed)).value
            #expect(removal.outcome == .removed && erased.withLock { $0 })
        }
    }

    @Test func removingFromAnUnwritableCacheSurvivesReopeningOffline() async throws {
        try await withTestStorage {
            let app = try await openOnDisk()
            let machine = try #require(MachineID("nas.tail1234.ts.net"))
            let cache = DeviceStorage.Cache(storage: app.device)
            let disk = DiskDesk()
            let oldAnswer = #"{"Self":{},"Peer":{"0":{"DNSName":"nas.tail1234.ts.net.","OS":"linux","Online":true,"TailscaleIPs":["100.64.0.21"],"sshHostKeys":["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"]}}}"#
            let online = MachineList(stores: app.composition.files.machines(trust: app.trust), clock: Date.init,
                                     query: { _ in oldAnswer })
            try await online.addManual(machine.name)
            await online.refresh()
            #expect(try await disk.run { try cache.load()?.machines.map(\.id) == [machine] })

            let trust = TrustStore(adapter: app.device, directory: app.device.root, manual: DeviceStorage.Names(storage: app.device),
                                   cache: UnwritableCache(cache: cache), unlocked: app.device.unlocked, hasDrafts: app.device.hasDrafts)
            let offline = MachineList(stores: app.composition.files.machines(trust: trust), clock: Date.init, query: { _ in nil })
            let removal = MachineRemoval(machine, list: offline, drafts: { _ in RemovalDrafts() }, sessions: { 0 })
            await removal.open()
            try #require(removal.shown != nil)
            await removal.remove(removal.revision)
            #expect(removal.outcome == .removed)
            let cacheURL = app.device.url("cache")
            #expect(await disk.run { FileManager.default.fileExists(atPath: cacheURL.path) })
            // The list would hide the row by its mark alone: the cache itself no longer gives it back.
            #expect(try await disk.run { try cache.load()?.machines.contains { $0.id == machine } } != true)

            let reopened = try await openOnDisk()
            #expect(await !reopened.list.state.machines.contains { $0.id == machine })
            await reopened.list.refresh()
            #expect(await !reopened.list.state.machines.contains { $0.id == machine })
        }
    }

    #if DEBUG
    /// The interface tests start from here, so each Machine has to be in the situation of its test.
    @Test func theSampleHasEverySituationOfARemoval() async throws {
        defer { clean() }
        let app = try open()
        try app.composition.files.write(Data(#"["atlas"]"#.utf8), to: .seeds)
        await RemovalSample.prepare(["-sample-removal-long"], files: app.composition.files, trust: app.trust, list: app.list)
        let expected: [(String, Removal.Presence)] = [
            ("nas.tail1234.ts.net", .omitted), ("farol.tail1234.ts.net", .reported), ("mar.tail1234.ts.net", .withoutIdentity),
            ("nas", .neverReported), ("atlas", .neverReported),
        ]
        for (name, presence) in expected {
            let removal = try await app.trust.removal(of: #require(MachineID(name)))
            #expect(removal.presence == presence && removal.isManual, "\(name)")
            #expect((removal.seed != nil) == (name == "atlas"))
            #expect(removal.hasOptions == (name == "nas.tail1234.ts.net"))
        }
        #expect(try await app.trust.removal(of: #require(MachineID("nas.tail1234.ts.net"))).hasIdentity)
        #expect(await app.list.state.machines.contains { $0.name == "longa" && $0.id?.name.count == 253 })
    }
    #endif

    /// The name was only in the list that another window replaced. Closing this sheet would lose it.
    @Test func aReplacementInAnotherWindowGivesTheTextBack() async throws {
        let names = Unconfirmed()
        let folder = support.appendingPathComponent("unconfirmed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { clean() }
        let trust = TrustStore(adapter: Unsteady(fails: nil), directory: folder, manual: names,
                               unlocked: { true }, hasDrafts: { false })
        let files = DeviceComposition(arguments: [], support: support, service: service).files
        let list = MachineList(stores: files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        let sheet = AddMachine()
        let following = Task { await sheet.follow(list) }
        defer { following.cancel() }
        sheet.entry = "desk"
        #expect(await sheet.save(in: list) == .failed)
        #expect(sheet.failure == .pending("desk") && !sheet.losesText)
        names.reading.withLock { $0 = ManualDamage(identity: Data([1])) }
        names.confirms.value = true
        try await list.addManual("sol") { _ in true }
        #expect(await list.state.machines.map(\.name) == ["sol"])
        for _ in 0..<2000 where !sheet.losesText { try await Task.sleep(for: .milliseconds(1)) }
        #expect(sheet.losesText && sheet.entry == "desk")
    }

    /// The second window finishes the write that the first one left. The open sheet has nothing to finish or to lose.
    @Test func aWriteFinishedInAnotherWindowEndsTheWarning() async throws {
        let names = Unconfirmed()
        let folder = support.appendingPathComponent("unconfirmed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { clean() }
        let trust = TrustStore(adapter: Unsteady(fails: nil), directory: folder, manual: names,
                               unlocked: { true }, hasDrafts: { false })
        let files = DeviceComposition(arguments: [], support: support, service: service).files
        let list = MachineList(stores: files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        let sheet = AddMachine(), other = AddMachine()
        let following = Task { await sheet.follow(list) }
        defer { following.cancel() }
        sheet.entry = "desk"
        #expect(await sheet.save(in: list) == .failed)
        #expect(sheet.failure == .pending("desk") && !sheet.losesText)
        names.confirms.value = true
        other.entry = "desk"
        #expect(await other.save(in: list) == .added)
        for _ in 0..<2000 where sheet.failure != nil { try await Task.sleep(for: .milliseconds(1)) }
        #expect(sheet.failure == nil && !sheet.losesText && sheet.entry == "desk")
        #expect(await sheet.save(in: list) == .listed)
        // Another name was never saved.
        sheet.entry = "mesa"
        #expect(sheet.losesText)
    }

    /// The write that did not finish began in the first sheet. The second one may not deny it.
    @Test func aSecondSheetKnowsTheUnfinishedName() async throws {
        let names = Unconfirmed()
        let folder = support.appendingPathComponent("unconfirmed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { clean() }
        let trust = TrustStore(adapter: Unsteady(fails: nil), directory: folder, manual: names,
                               unlocked: { true }, hasDrafts: { false })
        let files = DeviceComposition(arguments: [], support: support, service: service).files
        let list = MachineList(stores: files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        let first = AddMachine(), second = AddMachine()
        first.entry = "desk"
        #expect(await first.save(in: list) == .failed)
        names.reading.withLock { $0 = StorageFailure.load }
        second.entry = "desk"
        #expect(await second.save(in: list) == .failed)
        #expect(second.failure == .pending("desk") && !second.losesText)
        // Without any attempt too.
        let third = AddMachine()
        let following = Task { await third.follow(list) }
        defer { following.cancel() }
        third.entry = "desk"
        for _ in 0..<2000 where third.losesText { try await Task.sleep(for: .milliseconds(1)) }
        #expect(!third.losesText)
        third.entry = "mesa"
        #expect(third.losesText)
    }

    /// After a write that did not finish, the next failure says what is known about that name now.
    @Test func whatIsKnownOfAnUnfinishedNameFollowsTheList() async throws {
        let names = Unconfirmed()
        let folder = support.appendingPathComponent("unconfirmed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { clean() }
        let trust = TrustStore(adapter: Unsteady(fails: nil), directory: folder, manual: names,
                               unlocked: { true }, hasDrafts: { false })
        let files = DeviceComposition(arguments: [], support: support, service: service).files
        let list = MachineList(stores: files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        let sheet = AddMachine()
        sheet.entry = "desk"
        #expect(await sheet.save(in: list) == .failed)
        #expect(sheet.failure == .pending("desk"))
        // The list cannot be read now: the name may still be there.
        names.reading.withLock { $0 = StorageFailure.load }
        #expect(await sheet.save(in: list) == .failed)
        #expect(sheet.failure == .pending("desk") && !sheet.losesText)
        #expect(sheet.failures == 2)
        // Another name knows nothing of this one.
        sheet.entry = "mesa"
        #expect(await sheet.save(in: list) == .failed)
        #expect(sheet.failure == .unchanged("mesa") && sheet.losesText)
        // The list was damaged and another window replaced it. The name is not there any more.
        names.replaceAll(["sol"])
        names.reading.withLock { $0 = nil }
        names.full.value = true
        #expect(await sheet.save(in: list) == .failed)
        sheet.entry = "desk"
        #expect(sheet.losesText)
        #expect(await sheet.save(in: list) == .failed)
        #expect(sheet.failure == .unchanged("desk") && sheet.losesText)
        // A no is not a failure. The sheet takes the focus back to the field.
        let count = sheet.failures
        names.reading.withLock { $0 = ManualDamage(identity: Data([1])) }
        async let asked = sheet.save(in: list)
        for _ in 0..<2000 where !sheet.question.asking { try await Task.sleep(for: .milliseconds(1)) }
        sheet.question.reply(false)
        #expect(await asked == .declined)
        #expect(sheet.failure == nil && sheet.failures == count && sheet.entry == "desk")
    }

    @Test func anUnfinishedWriteIsNotTheSameAsNone() {
        #expect(AddFailure(DurableFile.Failure.published, adding: "lua") == .pending("lua"))
        #expect(AddFailure(StorageFailure.save, adding: "lua") == .unchanged("lua"))
        #expect(AddFailure(TrustError.stale, adding: "lua") == .conflict("lua"))
        #expect(AddFailure(TrustError.declined, adding: "lua") == nil)
    }
}

/// Runs what was left for later when the test says that the time passed.
@MainActor
private final class Timeline {
    private(set) var now = 0
    private var waiting: [(at: Int, action: @MainActor () -> Void)] = []
    func add(_ time: Duration, _ action: @escaping @MainActor () -> Void) {
        waiting.append((now + Int(time / .milliseconds(1)), action))
    }
    func advance(_ time: Int) {
        let end = now + time
        while let next = waiting.indices.min(by: { waiting[$0].at < waiting[$1].at }), waiting[next].at <= end {
            let item = waiting.remove(at: next)
            now = item.at
            item.action()
        }
        now = end
    }
}

/// The same cases in every run.
private struct Steps: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

private final class StoredValue<Value: Sendable>: MachineStore {
    private let value = Mutex<Value?>(nil)
    func load() throws -> Value? { value.withLock { $0 } }
    func save(_ newValue: Value) throws { value.withLock { $0 = newValue } }
}

/// One reading in so many fails.
private final class Unsteady: TrustStorage, RegistrationProtection {
    func openRegistrations(_ bytes: Data) -> Data? { bytes }
    func sealRegistrations(_ bytes: Data) -> Data { bytes }
    let reads = Mutex(0)
    let onRead = Mutex<(@Sendable () -> Void)?>(nil)
    private let fails: Int?
    init(fails: Int?) { self.fails = fails }
    func read() throws -> TrustContainer {
        let count = reads.withLock { $0 += 1; return $0 }
        onRead.withLock { hook in defer { hook = nil }; return hook }?()
        if let fails, count % fails == 0 { throw StorageFailure.load }
        return TrustContainer(marker: false, record: .missing, integrityKey: false, matchesInstallation: true,
                              contentIdentity: Data())
    }
    func replace(_ data: Data) throws { throw StorageFailure.save }
    func discardOrphan() throws {}
}

/// Keeps the list, and says that the disk did not confirm it until told otherwise.
private final class Unconfirmed: RecoverableNames {
    let confirms = LockedFlag(false)
    private let names = Mutex<[String]?>(nil)
    let reading = Mutex<(any Error)?>(nil)
    let nextDamage = Mutex<ManualDamage?>(nil)
    let failedReads = Mutex(0)
    /// Refuses to write, with nothing changed.
    let full = LockedFlag(false)
    func load() throws -> [String]? {
        let unavailable = failedReads.withLock { remaining in
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
        if unavailable { throw StorageFailure.load }
        if let damage = nextDamage.withLock({ value in defer { value = nil }; return value }) { throw damage }
        if let error = reading.withLock({ $0 }) { throw error }
        return names.withLock { $0 }
    }
    func replaceAll(_ value: [String]) { names.withLock { $0 = value } }
    func save(_ value: [String]) throws {
        if full.value { throw StorageFailure.save }
        names.withLock { $0 = value }
        try synchronizeManual()
    }
    func replace(_ evidence: ManualDamage, with name: String) throws {
        guard confirms.value else { throw TrustError.stale }
        replaceAll([name])
        reading.withLock { $0 = nil }
    }
    func synchronizeManual() throws { if !confirms.value { throw DurableFile.Failure.published } }
}

/// The disk refuses to replace or unlink the archive, and still accepts the invalidation.
private struct UnwritableCache: MachineCacheStorage {
    let cache: DeviceStorage.Cache
    func load() throws -> MachineCache? { try cache.load() }
    func save(_ value: MachineCache) throws { throw StorageFailure.save }
    func remove() throws { throw StorageFailure.save }
    func invalidate() throws { try cache.invalidate() }
}
