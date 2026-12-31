import Foundation
import Synchronization
import Testing
@testable import Machines

private final class SettingsMemory: SeedSettingsStore {
    private let contents = Mutex<SeedSettings?>(nil)
    let failReads = Mutex(false)

    init(_ saved: SeedSettings? = nil) { contents.withLock { $0 = saved } }

    func loadSettings() throws -> SeedSettings? {
        if failReads.withLock({ $0 }) { throw StorageFailure.load }
        return contents.withLock { $0 }
    }
    func save(_ settings: SeedSettings) throws { contents.withLock { $0 = settings } }
    func load() throws -> [String]? { try loadSettings()?.names }
    func save(_ names: [String]) throws {
        contents.withLock { $0 = SeedSettings(names: names, loginUser: $0?.loginUser) }
    }
}

private let cedarAnswer = #"{"Self":{"DNSName":"cedar.example.ts.net.","OS":"macOS","TailscaleIPs":["100.64.0.2"]}}"#

/// One device: `cedar` is a Mac that the list already knows, `homelab` was added by hand.
private struct Device {
    let stores = Stores(seeds: nil)
    let seeds: SettingsMemory
    let asked = Asked()

    final class Asked: Sendable {
        let requests = Mutex<[String]>([])
        let reply = Mutex<String?>(nil)
    }

    init(_ saved: SeedSettings? = SeedSettings(names: ["acorn"])) async throws {
        seeds = SettingsMemory(saved)
        let other = Stores()
        await other.list(query: { _ in cedarAnswer }).refresh()
        try stores.cache.save(try #require(try other.cache.load()))
        try stores.manual.save(["homelab"])
    }

    var storage: MachineStores {
        let trust = TrustStore(testing: TrustMemory(), registrations: stores.registrations,
                               manual: stores.manual, cache: stores.cache)
        return MachineStores(trust: trust, recent: stores.recent, options: stores.options, seeds: seeds)
    }

    func list() -> MachineList {
        MachineList(stores: storage, clock: { Date(timeIntervalSince1970: 0) }, query: { [asked] seed in
            asked.requests.withLock { $0.append("\(seed.loginUser) asks \(seed.name)") }
            return asked.reply.withLock { $0 }
        })
    }

    var requests: [String] { asked.requests.withLock { $0 } }
}

private func save(_ names: [String], user: String = "", in list: MachineList) async throws {
    var draft = try await list.editSeeds()
    while !draft.names.isEmpty { draft.remove(at: 0) }
    for name in names {
        draft.input = name
        draft.add()
    }
    draft.loginUser = user
    try await list.save(draft)
}

private func user(_ name: String, in list: MachineList) async -> String? {
    await list.state.machines.first { $0.name == name }?.loginUser
}

private func machine(_ name: String, in list: MachineList) async throws -> Machines.Machine {
    try #require(await list.state.machines.first { $0.name == name })
}

private struct Window: SearchWindow { let scene = UUID() }

struct SeedSettingsTests {
    @Test(arguments: [nil, SeedSettings(names: [])])
    func noSavedListOrAnEmptyOneAsksNobody(saved: SeedSettings?) async throws {
        let device = try await Device(saved)
        let list = device.list()
        await list.refresh()
        #expect(device.requests.isEmpty)
        guard case .failed(.noSeeds, _) = await list.state.phase else {
            Issue.record("No notice: \(await list.state.phase)")
            return
        }
    }

    @Test func discoveryStartsOnlyAfterNamesAreSaved() async throws {
        let device = try await Device(nil)
        let list = device.list()
        await list.refresh()
        #expect(device.requests.isEmpty)
        device.asked.reply.withLock { $0 = macAnswer }
        try await save(["acorn", "pine"], user: "tester", in: list)
        // Only the save asks: nothing else starts a search here.
        await list.finishSearching()
        #expect(device.requests == ["tester asks acorn"])
    }

    /// The search waits for a window on the screen while another user is saved.
    @Test func aDeferredQueryGoesOutWithTheUserSavedLast() async throws {
        let device = try await Device(SeedSettings(names: ["acorn"], loginUser: "tester"))
        let (arrivals, arrival) = AsyncStream<any SearchWindow>.makeStream()
        let list = MachineList(stores: device.storage, clock: { Date(timeIntervalSince1970: 0) }, window: {
            var iterator = arrivals.makeAsyncIterator()
            return await iterator.next()!
        }, query: { [asked = device.asked] request in
            asked.requests.withLock { $0.append("\(request.loginUser) asks \(request.name)") }
            return nil
        })
        let states = await list.states()
        #expect(await list.state.waiting == .deferred)
        try await save(["acorn"], user: "operator", in: list)
        #expect(device.requests.isEmpty)
        arrival.yield(Window())
        await list.finishSearching()
        #expect(device.requests == ["operator asks acorn"])
        _ = states
    }

    @Test func nothingSavedGivesNoAccount() async throws {
        let device = try await Device(nil)
        let list = device.list()
        await list.refresh()
        #expect(await user("homelab", in: list) == "")
        #expect(await user("cedar", in: list) == "")
    }

    @Test func anUpgradedListKeepsItsAccountsUntilASharedUserIsSaved() async throws {
        let device = try await Device()
        let list = device.list()
        await list.refresh()
        #expect(device.requests.allSatisfy { $0 == "alex asks acorn" } && !device.requests.isEmpty)
        #expect(await user("cedar", in: list) == "macuser")
        #expect(await user("homelab", in: list) == "alex")
        try await save(["acorn"], user: "tester", in: list)
        #expect(await user("cedar", in: list) == "tester")
        #expect(await user("homelab", in: list) == "tester")
    }

    @Test func addingASeedAppliesTheSharedUserBeforeAnySeedAnswers() async throws {
        let device = try await Device()
        let list = device.list()
        try await save(["acorn", "pine"], user: "tester", in: list)
        #expect(await user("homelab", in: list) == "tester")
        #expect(await user("cedar", in: list) == "tester")
        try await list.addManual("elm")
        #expect(await user("elm", in: list) == "tester")
        await list.finishSearching()
        #expect(device.requests == ["tester asks acorn", "tester asks pine"])
    }

    @Test func aReconnectResolvesTheLatestAccount() async throws {
        let device = try await Device()
        let list = device.list()
        await list.refresh()
        let opened = try await machine("cedar", in: list)
        #expect(opened.loginUser == "macuser")
        try await save(["acorn", "pine"], user: "tester", in: list)
        guard case .open(let now) = await list.reopening(opened, trusted: true) else {
            Issue.record("Lost the Machine")
            return
        }
        #expect(now.loginUser == "tester")
    }

    @Test func emptyingTheListKeepsSharedAndLegacyAccounts() async throws {
        let device = try await Device()
        let list = device.list()
        try await save([], in: list)
        await list.refresh()
        #expect(await user("homelab", in: list) == "alex")
        #expect(await user("cedar", in: list) == "macuser")
        try await save(["acorn"], user: "tester", in: list)
        try await save([], user: "  ", in: list)
        let asked = device.requests.count
        await list.refresh()
        #expect(device.requests.count == asked)
        let restarted = device.list()
        await restarted.refresh()
        #expect(await user("homelab", in: restarted) == "tester")
        #expect(await user("cedar", in: restarted) == "tester")
        try await restarted.addManual("elm")
        #expect(await user("elm", in: restarted) == "tester")
    }

    @Test func aMachinesOwnAccountWinsUntilItIsCleared() async throws {
        let device = try await Device()
        let list = device.list()
        await list.refresh()
        var own = try await list.editOptions(for: id("cedar.example.ts.net"))
        own.loginUser = "operator"
        own.autoTmux = true
        try await list.save(own)
        try await save(["acorn", "pine"], user: "tester", in: list)
        try await save([], in: list)
        #expect(await user("cedar", in: list) == "operator")
        #expect(try await machine("cedar", in: list).autoTmux)
        var cleared = try await list.editOptions(for: id("cedar.example.ts.net"))
        cleared.loginUser = ""
        try await list.save(cleared)
        #expect(await user("cedar", in: list) == "tester")
        #expect(try await machine("cedar", in: list).autoTmux)
    }

    /// Nothing tells which account a Machine has: none is invented, and what was chosen stays.
    @Test func withoutAnyDefaultOnlyOwnAccountsAreUsed() async throws {
        let device = try await Device(nil)
        try device.stores.options.save([id("cedar.example.ts.net"): MachineOptions(loginUser: "tester"),
                                        id("homelab"): MachineOptions(autoTmux: true)])
        let list = device.list()
        await list.refresh()
        #expect(await user("cedar", in: list) == "tester")
        #expect(await user("homelab", in: list) == "")
        #expect(try await machine("homelab", in: list).autoTmux)
    }

    @Test func unreadableOptionsRequireAnAccount() async throws {
        let device = try await Device(SeedSettings(names: ["acorn"], loginUser: "tester"))
        let list = device.list()
        await list.refresh()
        #expect(await user("homelab", in: list) == "tester")
        device.stores.options.failReads.withLock { $0 = true }
        let restarted = device.list()
        await restarted.refresh()
        #expect(await user("homelab", in: restarted) == "")
        device.stores.options.failReads.withLock { $0 = false }
        await restarted.refresh()
        #expect(await user("homelab", in: restarted) == "tester")
    }

    @Test func aDraftSaysWhatIsStillMissing() async throws {
        let fresh = SeedDraft(SeedSettings(names: []))
        #expect(fresh.missing == nil && !fresh.isDirty)
        var draft = fresh
        draft.input = "acorn"
        #expect(draft.missing == .loginUser)
        draft.loginUser = "tester"
        #expect(draft.missing == nil)
        draft.input = ""
        #expect(draft.missing == .name)

        // A list from before there was a shared user is reordered without being asked for one.
        var upgraded = SeedDraft(SeedSettings(names: ["acorn", "pine"]))
        upgraded.move(from: 0, to: 1)
        #expect(upgraded.missing == nil)
        upgraded.input = "elm"
        #expect(upgraded.missing == .loginUser)

        // A saved user is not erased by clearing the field.
        var saved = SeedDraft(SeedSettings(names: ["acorn"], loginUser: "tester"))
        saved.loginUser = ""
        #expect(saved.missing == .loginUser && saved.isDirty)
        saved.discard()
        #expect(saved.loginUser == "tester" && !saved.isDirty)
    }
}
