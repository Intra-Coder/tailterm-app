import Machines
import Testing

struct EditingTests {
    @Test func manualEntriesReturnAfterSeedStopsListingThem() async throws {
        let stores = Stores()
        let list = stores.list { _ in macAnswer }
        for entry in [" Desk. ", "desk", "Desk.lab.ts.net.", "100.64.0.7"] {
            try await list.addManual(entry)
        }
        #expect(try stores.manual.load() == ["desk", "desk.lab.ts.net", "100.64.0.7"])
        await list.refresh()
        let rows = await list.state.machines
        #expect(rows.map(\.id) == [id("100.64.0.7"), id("desk"), id("desk.lab.ts.net")])
        #expect(rows.last?.loginUser == rows.last?.defaultLoginUser)
        #expect(rows.last?.status == .online)
        let restarted = stores.list { _ in emptyAnswer }
        await restarted.refresh()
        let manual = await restarted.state.machines
        #expect(manual.map(\.id) == [id("100.64.0.7"), id("desk"), id("desk.lab.ts.net")])
        #expect(manual.allSatisfy { $0.status == .unknown && $0.os == nil })
        #expect(manual.map(\.rowAddress) == [nil, nil, "desk.lab.ts.net"])
        #expect(manual.allSatisfy { $0.loginUser == defaultUser && $0.shownAddress == $0.id?.name })
    }

    @Test func manualFailureDoesNotPublishOrOverwrite() async throws {
        let stores = Stores()
        let list = stores.list()
        await list.refresh()
        await #expect(throws: ManualAddress.Failure.outsideTailnet) { try await list.addManual("192.168.0.1") }
        stores.manual.failWrites.withLock { $0 = true }
        await #expect(throws: StorageFailure.save) { try await list.addManual("desk") }
        #expect(await list.state.machines.isEmpty)
        stores.manual.failWrites.withLock { $0 = false }
        try await list.addManual("desk")
        #expect(await list.state.machines.map(\.name) == ["desk"])
        stores.manual.failReads.withLock { $0 = true }
        await #expect(throws: StorageFailure.load) { try await list.addManual("box") }
        stores.manual.failReads.withLock { $0 = false }
        #expect(try stores.manual.load() == ["desk"])
    }

    @Test func optionsFollowNameAndRetainFailedDraft() async throws {
        let stores = Stores()
        let list = stores.list { _ in macAnswer }
        try await list.addManual("Desk.lab.ts.net")
        var draft = try await list.editOptions(for: desk)
        draft.loginUser = "   "
        #expect(!draft.isDirty)
        draft.autoTmux = true
        #expect(draft.isDirty)
        draft.loginUser = "  O.Reilly Test  "
        stores.options.failWrites.withLock { $0 = true }
        await #expect(throws: StorageFailure.save) { try await list.save(draft) }
        #expect(draft.loginUser == "  O.Reilly Test  ")
        #expect(draft.autoTmux)
        #expect(await list.state.machines.last?.loginUser == "alex")
        stores.options.failWrites.withLock { $0 = false }
        try await list.save(draft)
        #expect(await list.state.machines.first?.loginUser == "O.Reilly Test")
        await list.refresh()
        let current = try #require(await list.state.machines.first)
        #expect(current.loginUser == "O.Reilly Test")
        #expect(current.autoTmux)
        #expect(current.shownAddress == "100.64.0.7")
        let restarted = stores.list()
        var edit = try await restarted.editOptions(for: desk)
        edit.loginUser += " "
        #expect(!edit.isDirty)
        edit.loginUser = ""
        edit.discard()
        #expect(edit.loginUser == "O.Reilly Test")
        edit.loginUser = "\n "
        edit.autoTmux = false
        try await restarted.save(edit)
        #expect(try stores.options.load()?.isEmpty == true)
        #expect(await restarted.state.machines.first?.loginUser == "macuser")
        #expect(await restarted.state.machines.first?.autoTmux == false)
    }

    @Test func savingOptionsRequiresAReadableStore() async throws {
        let stores = Stores()
        let list = stores.list()
        try await list.addManual("desk")
        try await list.addManual("lab")
        let existing: [MachineID: MachineOptions] = [id("lab"): MachineOptions(loginUser: "other", autoTmux: true)]
        try stores.options.save(existing)
        var draft = try await list.editOptions(for: id("desk"))
        draft.loginUser = "owner"
        stores.options.failReads.withLock { $0 = true }
        await #expect(throws: StorageFailure.load) { try await list.save(draft) }
        stores.options.failReads.withLock { $0 = false }
        #expect(try stores.options.load() == existing)
        try await list.save(draft)
        #expect(try stores.options.load()?[id("lab")] == existing[id("lab")])
        #expect(try stores.options.load()?[id("desk")]?.loginUserOverride == "owner")
    }

    @Test func readFailuresDegradeOnlyTheirOwnListData() async throws {
        let stores = Stores()
        stores.options.failReads.withLock { $0 = true }
        stores.manual.failReads.withLock { $0 = true }
        stores.recent.failReads.withLock { $0 = true }
        let list = stores.list { _ in macAnswer }
        await list.refresh()
        #expect(await list.state.machines.first?.loginUser == "macuser")
        #expect(await list.state.recent.isEmpty)
        #expect(await list.state.manualReadFailed)
        await #expect(throws: StorageFailure.load) { try await list.editOptions(for: id("desk")) }
        stores.seeds.failReads.withLock { $0 = true }
        await #expect(throws: StorageFailure.load) { try await list.editSeeds() }
        await list.refresh()
        #expect(await list.state.phase == .failed(.seedsUnreadable, hasCache: true))
    }

    @Test func seedValidationOrderAndDiscard() async throws {
        let list = Stores().list()
        var draft = try await list.editSeeds()
        #expect(draft.names == defaultSeeds)
        draft.input = "   "
        #expect(!draft.isDirty)
        #expect(draft.validation == .empty)
        draft.input = " PINE "
        #expect(draft.validation == .duplicate)
        #expect(draft.isDirty)
        draft.add()
        for bad in ["desk.example.com", "-b", "foo-", "foo bar", "á", String(repeating: "a", count: 64)] {
            draft.input = bad
            #expect(draft.validation == .invalid)
            draft.add()
        }
        for digits in [" 1 ", "2024."] {
            draft.input = digits
            #expect(draft.validation == .numeric)
            draft.add()
        }
        #expect(!SeedDraft.canAsk("2024") && SeedDraft.canAsk("2024.lab.ts.net") && SeedDraft.canAsk("box"))
        #expect(draft.names == defaultSeeds)
        let longest = String(repeating: "x", count: 63)
        for name in [" n1 ", longest, " Box-1 "] {
            draft.input = name
            #expect(draft.validation == .valid)
            draft.add()
            #expect(draft.input.isEmpty)
        }
        draft.move(from: 5, to: 0)
        draft.move(from: 0, to: 6)
        draft.remove(at: 1)
        #expect(draft.names == ["box-1"] + defaultSeeds.dropFirst() + ["n1", longest])
        // One saved by an earlier version still opens, to be taken out.
        #expect(try MachineArchive.seeds(["2024", "box"]).names == ["2024", "box"])
        draft.input = "pending"
        draft.discard()
        #expect(draft.names == defaultSeeds)
        #expect(draft.input.isEmpty)
        #expect(!draft.isDirty)
    }

    @Test func reorderedSeedsStopAtTheEndsAndSurviveAFailedSave() async throws {
        let stores = Stores()
        try stores.seeds.save(defaultSeeds)
        let list = stores.list()
        var draft = try await list.editSeeds()
        // The first one does not go up, the last one does not go down.
        draft.move(from: 0, to: -1)
        #expect(draft.names == defaultSeeds)
        draft.move(from: 2, to: 3)
        #expect(draft.names == defaultSeeds)
        #expect(!draft.isDirty)
        draft.move(from: 0, to: 1)
        draft.move(from: 2, to: 1)
        let order = ["pine", "elm", "acorn"]
        #expect(draft.names == order)
        stores.seeds.failWrites.withLock { $0 = true }
        await #expect(throws: StorageFailure.save) { try await list.save(draft) }
        #expect(draft.names == order)
        #expect(draft.isDirty)
        #expect(try await stores.list().editSeeds().names == defaultSeeds)
        stores.seeds.failWrites.withLock { $0 = false }
        try await list.save(draft)
        #expect(try await stores.list().editSeeds().names == order)
    }

    @Test func savingSeedsRefreshesOnlyAddedNamesAndKeepsEmptyPreference() async throws {
        let stores = Stores()
        let calls = Memory<[String]>()
        let list = stores.list { seed in
            try calls.save((calls.load() ?? []) + [seed.name])
            return seed.name == "pine" ? macAnswer : nil
        }
        var draft = try await list.editSeeds()
        draft.remove(at: 0)
        draft.move(from: 1, to: 0)
        draft.input = "pending"
        await list.refresh()
        let beforeSave = await list.state
        #expect(beforeSave.phase == .ready)
        #expect(try calls.load() == ["acorn", "pine"])
        try calls.save([])
        stores.seeds.failWrites.withLock { $0 = true }
        await #expect(throws: StorageFailure.save) { try await list.save(draft) }
        #expect(try calls.load() == [])
        #expect(await list.state == beforeSave)
        #expect(draft.input == "pending")
        #expect(draft.isDirty)
        stores.seeds.failWrites.withLock { $0 = false }
        try await list.save(draft)
        let ready = await firstWithinDeadline(list.states()) { $0.phase == .ready }
        #expect(ready?.source?.seed == "pine")
        #expect(try calls.load() == ["elm", "pine"])
        #expect(await list.state.source?.seed == "pine")
        var restored = try await stores.list().editSeeds()
        #expect(restored.names == ["elm", "pine"])
        restored.restoreDefaults()
        #expect(restored.names == defaultSeeds)
        restored.discard()
        restored.remove(at: 1)
        restored.remove(at: 0)
        try await list.save(restored)
        let empty = await firstWithinDeadline(list.states()) { $0.phase != .loading }
        #expect(empty?.phase == .failed(.noSeeds, hasCache: true))
        #expect(try await stores.list().editSeeds().names.isEmpty)
        #expect(try calls.load() == ["elm", "pine"])
    }
}
