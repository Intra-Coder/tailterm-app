import Foundation
@testable import Machines
import Synchronization
import Testing

private let owner = MachineOptions(loginUser: "owner"), new = MachineOptions(loginUser: "new")
private let nobody = answer([(mac.name, nil, [a])])

/// Something that a window does between what another one read and what it writes.
private final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}

/// Fails to read a given number of times.
private final class Flaky: MachineStore {
    private let value = Mutex<[String]?>(nil)
    let failures = Mutex(0)
    func load() throws -> [String]? {
        try failures.withLock { if $0 > 0 { $0 -= 1; throw StorageFailure.load } }
        return value.withLock { $0 }
    }
    func save(_ names: [String]) throws { value.withLock { $0 = names } }
}

@Suite struct TwoWindowsTests {
    /// desk typed by hand with Options, the key a, and left out by the last answer of a confirmed Seed.
    private func omitted(_ site: Site, keyFrom seed: MachineID = first) async throws -> (TrustStore, MachineList) {
        let stores = site.stores(), list = site.list(stores, reply: Memory())
        try site.seeds.save([first.name])
        try await list.addManual(desk.name)
        if seed != first { try await stores.trust.commit(nobody) }
        try await stores.trust.commit(answer([(desk.name, nil, [a])]), from: seed)
        try site.options.save([desk: owner])
        try await stores.trust.commit(nobody)
        return (stores.trust, list)
    }

    /// The Options are read by another window exactly while the confirmed keys are being written.
    @Test(arguments: [false, true]) func readingOptionsDuringAReplacementDoesNotEndIt(_ published: Bool) async throws {
        let site = Site(), stores = site.stores(), store = stores.trust, list = site.list(stores, reply: Memory())
        try await store.commit(answer([(desk.name, nil, [a])]))
        try site.options.save([desk: owner])
        let old = try await store.open(desk)
        try await store.commit(answer([(desk.name, nil, [b])]))
        let consent = try await store.requestReplacement(old) { _ in true }
        let read = Flag()
        site.memory.failAfterPublish = published
        site.memory.onReplace.withLock {
            $0 = {
                let done = DispatchSemaphore(value: 0)
                Task.detached {
                    if try await list.editOptions(for: desk).loginUser == "owner" { read.set() }
                    done.signal()
                }
                _ = done.wait(timeout: .now() + 5)
            }
        }
        do { try await store.replaceIdentity(consent) } catch { #expect(published && error == .published) }
        #expect(read.isSet)
        site.memory.failAfterPublish = false
        for store in [store, site.store()] {
            #expect(try await store.open(desk).epoch != old.epoch)
            #expect(try site.options.load() == [:])
            try await store.check(desk, b)
        }
    }

    /// Two windows confirm the same removal. The first waits for the drafts while the second finishes
    /// and the person adds the Machine again, trusts another key and chooses Options.
    @Test func aLateRemovalErasesNothingThatAnotherWindowMade() async throws {
        let site = Site(), (store, list) = try await omitted(site)
        let shown = try await list.removal(of: desk), began = Flag()
        await #expect(throws: TrustError.stale) {
            try await list.remove(shown, drafts: { _, _ in
                try await list.remove(shown) { _, _ in }
                try await list.addManual(desk.name)
                try await store.acceptIfUnpinned(b, for: store.open(desk)) { _ in true }
                var draft = try await list.editOptions(for: desk)
                draft.loginUser = "new"
                try await list.save(draft)
            }, beginning: { began.set() })
        }
        // `stale` after the drafts: they may be gone, and nothing else is.
        #expect(!began.isSet)
        for store in [store, site.store()] { try await store.check(desk, b) }
        #expect(try site.options.load() == [desk: new])
        #expect(try site.manual.load() == [desk.name])
    }

    /// Each thing that the sheet showed, changed by another window while the drafts are erased.
    @Test(arguments: ["options", "value", "manual", "again", "seed", "key", "named", "cameAndWent"])
    func aRemovalStopsWhenAnythingShownChangesInTheWait(_ change: String) async throws {
        let site = Site(), (store, list) = try await omitted(site, keyFrom: change == "key" ? other : first)
        let shown = try await list.removal(of: desk)
        let kept = Mutex<([MachineID: MachineOptions]?, [String]?)>((nil, nil))
        await #expect(throws: TrustError.stale) {
            try await list.remove(shown) { _, _ in
                switch change {
                case "options": try site.options.save([:])
                case "value": try site.options.save([desk: new])
                case "manual": try await list.removeManualMark(list.removal(of: desk))
                case "again":
                    try await list.removeManualMark(list.removal(of: desk))
                    try await list.addManual(desk.name)
                case "seed": try site.seeds.save([first.name, desk.name])
                case "key":
                    // The same key and the same answers. Now a touch trusts it too.
                    let consent = try await store.requestIdentityConfirmation(store.open(desk), key: a) { _ in true }
                    try await store.confirmIdentity(consent)
                case "named": try await store.commit(answer([(desk.name, nil, [a])]), from: other)
                default:
                    try await store.commit(answer([(desk.name, nil, [])]))
                    try await store.commit(nobody)
                }
                let now = try (site.options.load(), site.manual.load())
                kept.withLock { $0 = now }
            }
        }
        let before = kept.withLock { $0 }
        #expect(try site.options.load() == before.0 && site.manual.load() == before.1)
        try await store.check(desk, a)
    }

    /// The same, for the sheet that was open before the last touch.
    @Test func anOldSheetErasesNothingAfterItCameAndWent() async throws {
        let site = Site(), (store, list) = try await omitted(site)
        let shown = try await list.removal(of: desk)
        try await store.commit(answer([(desk.name, nil, [a])]))
        try await store.commit(nobody)
        let now = try await list.removal(of: desk)
        #expect(now.presence == shown.presence && now.isAllowed)
        await #expect(throws: TrustError.stale) { try await list.remove(shown) { _, _ in Issue.record("Erased") } }
        try await list.remove(now) { _, _ in }
    }

    /// While the erasing itself is under way, a window on another actor adds the Machine and saves the
    /// Options that it had open. The first counts and the second is of a machine that left.
    @Test func whatArrivesDuringTheErasingComesAfterIt() async throws {
        let site = Site(), (store, list) = try await omitted(site)
        let old = try await store.open(desk).epoch
        let shown = try await list.removal(of: desk)
        var draft = try await list.editOptions(for: desk)
        draft.loginUser = "late"
        let late = draft, added = Flag(), refused = Flag(), done = AsyncStream<Void>.makeStream()
        site.memory.onReplace.withLock {
            $0 = {
                Task.detached {
                    do { try await list.addManual(desk.name); added.set() } catch {}
                    do { try await list.save(late) } catch { if error as? StorageFailure == .stale { refused.set() } }
                    done.continuation.yield()
                }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        try await list.remove(shown) { _, _ in }
        try #require(await firstWithinDeadline(done.stream) != nil)
        #expect(added.isSet && refused.isSet)
        #expect(try site.manual.load() == [desk.name] && site.options.load() == [:])
        #expect(try await store.open(desk).epoch != old)
    }

    /// The Manual mark that a window shows is not the one that another window made later.
    @Test func aLateManualMarkIsNotTheOneAddedAgain() async throws {
        let site = Site(), (store, list) = try await omitted(site)
        let shown = try await list.removal(of: desk)
        try await list.remove(shown) { _, _ in }
        try await list.addManual(desk.name)
        try await store.commit(answer([(desk.name, nil, [b])]))
        await #expect(throws: TrustError.stale) { try await list.removeManualMark(shown) }
        #expect(try site.manual.load() == [desk.name])
        // The same Machine all along, taken out and added again by the other window.
        let twice = try await list.removal(of: desk)
        try await list.removeManualMark(twice)
        #expect(try site.manual.load() == [])
        try await list.addManual(desk.name)
        await #expect(throws: TrustError.stale) { try await list.removeManualMark(twice) }
        #expect(try site.manual.load() == [desk.name])
    }

    /// Two sheets over the same Options, and over the same Seeds: the second does not undo the first.
    @Test func aLateSheetDoesNotUndoWhatAnotherSaved() async throws {
        let site = Site(), (_, list) = try await omitted(site)
        var one = try await list.editOptions(for: desk), two = one
        one.loginUser = "new"
        two.autoTmux = true
        try await list.save(one)
        try await list.save(one)
        let late = two
        await #expect(throws: StorageFailure.stale) { try await list.save(late) }
        #expect(try site.options.load() == [desk: new])
        var seeds = try await list.editSeeds(), others = seeds
        seeds.input = "one"
        seeds.add()
        others.input = "two"
        others.add()
        try await list.save(seeds)
        try await list.save(seeds)
        let last = others
        await #expect(throws: StorageFailure.stale) { try await list.save(last) }
        #expect(try site.seeds.load() == [first.name, "one"])
    }

    /// Opened when nothing said which machine it was, as after a reset or with a damaged ledger.
    @Test(arguments: ["replaced", "removed", "reset"]) func optionsWithoutAnEpochDoNotReachTheNextMachine(_ change: String) async throws {
        let site = Site(), stores = site.stores(), store = stores.trust, list = site.list(stores, reply: Memory())
        try site.seeds.save([first.name])
        // Without saved Options, the empty ones of the next machine look like those of this one.
        if change == "reset" {
            try site.options.save([desk: owner])
            try site.ledger.save(Data([0]))
        }
        var draft = try await list.editOptions(for: desk)
        #expect(draft.mark.epoch == nil)
        draft.loginUser = "late"
        // The first registration is still the same machine.
        if change != "reset" {
            try await store.commit(answer([(desk.name, nil, [a])]))
            try await list.save(draft)
        }
        switch change {
        case "reset": try await store.reset(store.requestReset(scene: UUID()) { _ in true })
        case "replaced":
            try await store.commit(answer([(desk.name, nil, [b])]))
            try await store.replaceIdentity(store.requestReplacement(store.open(desk)) { _ in true })
        default:
            try await store.commit(nobody)
            try await list.remove(list.removal(of: desk)) { _, _ in }
            try await list.addManual(desk.name)
        }
        let left = try site.options.load(), late = draft
        await #expect(throws: StorageFailure.stale) { try await list.save(late) }
        #expect(try site.options.load() == left)
    }

    /// The row was read, and its login user chosen, before another machine took the name.
    @Test func aRowReadBeforeAReplacementOpensNothing() async throws {
        let site = Site(), (store, list) = try await omitted(site)
        let row = try #require(await list.state.machines.first { $0.id == desk })
        #expect(row.loginUser == "owner")
        _ = try await store.begin(for: desk, scene: UUID(), as: row.mark)
        try await store.commit(answer([(desk.name, nil, [b])]))
        try await store.replaceIdentity(store.requestReplacement(store.open(desk)) { _ in true })
        await #expect(throws: TrustError.stale) { try await store.begin(for: desk, scene: UUID(), as: row.mark) }
        await list.opened(row)
        #expect(try site.recent.load() ?? [] == [])
        let now = try #require(await list.state.machines.first { $0.id == desk })
        #expect(now.loginUser != "owner")
        _ = try await store.begin(for: desk, scene: UUID(), as: now.mark)
        await list.opened(now)
        #expect(try site.recent.load()?.map(\.id) == [desk])
        // Taken out, a late touch does not even register the name again.
        try await store.commit(nobody)
        try await list.remove(list.removal(of: desk)) { _, _ in }
        await #expect(throws: TrustError.stale) { try await store.begin(for: desk, scene: UUID(), as: now.mark) }
        // Nor does a row that could not tell whose the name was.
        await #expect(throws: TrustError.stale) { try await store.begin(for: desk, scene: UUID(), as: nil) }
        #expect(try store.currentEpoch(of: desk) == nil)
    }

    /// The rows of the added Machines stay in sight when nothing else can be verified, and open them too.
    @Test func anAddedRowSaysWhoseItIs() async throws {
        let site = Site(), (store, list) = try await omitted(site)
        let row = try #require(await list.state.added.first)
        #expect(row.id == desk && row.loginUser == "owner")
        _ = try await store.begin(for: desk, scene: UUID(), as: row.mark)
        try await store.commit(answer([(desk.name, nil, [b])]))
        try await store.replaceIdentity(store.requestReplacement(store.open(desk)) { _ in true })
        await #expect(throws: TrustError.stale) { try await store.begin(for: desk, scene: UUID(), as: row.mark) }
    }

    /// The Options cannot be read, and the row still says whose it is. The other way around, it shows the saved user.
    @Test func eachHalfOfARowIsReadAlone() async throws {
        let site = Site(), (_, list) = try await omitted(site)
        site.options.failReads.withLock { $0 = true }
        for rows in await [list.state.machines, list.state.added] {
            let row = try #require(rows.first { $0.id == desk })
            #expect(row.mark != nil && !row.knowsOptions && row.loginUser == defaultUser)
            await list.opened(row)
        }
        #expect(try site.recent.load()?.map(\.id) == [desk])
        site.options.failReads.withLock { $0 = false }
        site.ledger.failReads.withLock { $0 = true }
        for rows in await [list.state.machines, list.state.added] {
            let row = try #require(rows.first { $0.id == desk })
            #expect(row.mark == nil && row.knowsOptions && row.loginUser == "owner")
        }
    }

    /// Whichever window confirmed the other identity, the rows on every screen are of the Machine of now.
    @Test func aReplacementRereadsTheListOnTheScreen() async throws {
        let site = Site(), (store, list) = try await omitted(site)
        try await store.commit(answer([(desk.name, nil, [b])]))
        let consent = try await store.requestReplacement(store.open(desk)) { _ in true }
        let screen = await list.states()
        let old = try #require(await list.state.machines.first { $0.id == desk })
        for _ in 0..<2000 where await store.eventObservers.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        try await store.replaceIdentity(consent)
        let shown = await firstWithinDeadline(screen) { state in
            state.machines.contains { $0.id == desk && $0.mark != old.mark && $0.loginUser == defaultUser }
        }
        let row = try #require(shown?.machines.first { $0.id == desk })
        _ = try await store.begin(for: desk, scene: UUID(), as: row.mark)
    }

    /// Nothing is chosen for a Machine that left, and added again it starts over.
    @Test func aRemovedMachineTakesNoOptions() async throws {
        let site = Site(), (_, list) = try await omitted(site)
        var draft = try await list.editOptions(for: desk)
        draft.loginUser = "late"
        // Out of the manual list only: they count when it comes back.
        try await list.removeManualMark(list.removal(of: desk))
        #expect(await !list.state.machines.contains { $0.id == desk })
        try await list.save(draft)
        #expect(try site.options.load() == [desk: MachineOptions(loginUser: "late")])
        draft = try await list.editOptions(for: desk)
        draft.loginUser = "later"
        try await list.addManual(desk.name)
        try await list.remove(list.removal(of: desk)) { _, _ in }
        let late = draft
        await #expect(throws: StorageFailure.removed) { try await list.save(late) }
        await #expect(throws: StorageFailure.removed) { try await list.editOptions(for: desk) }
        #expect(try site.options.load() == [:])
        try await list.addManual(desk.name)
        #expect(try await list.editOptions(for: desk).loginUser == "")
        await #expect(throws: StorageFailure.stale) { try await list.save(late) }
    }

    /// Another window saved, and only the first reading of this save fails: what cannot be read is not overwritten.
    @Test func seedsThatCannotBeReadAreNotOverwritten() async throws {
        let seeds = Flaky(), stores = MachineStores(trust: Site().store(), recent: Memory(), options: Memory(), seeds: seeds)
        let list = MachineList(stores: stores, clock: Date.init, query: { _ in nil })
        var draft = try await list.editSeeds()
        draft.input = "late"
        draft.add()
        try seeds.save(["other"])
        seeds.failures.withLock { $0 = 1 }
        let late = draft
        await #expect(throws: StorageFailure.load) { try await list.save(late) }
        #expect(try seeds.load() == ["other"])
    }

    /// The last answer did not reach the disk, which still has the one with the Machine.
    @Test(arguments: [false, true]) func anOlderCacheDoesNotBringItBack(_ stillFails: Bool) async throws {
        let site = Site(), stores = site.stores(), reply = Memory<String>(), list = site.list(stores, reply: reply)
        try site.seeds.save([first.name])
        try await list.addManual(desk.name)
        try reply.save(answer([(desk.name, nil, [a]), (mac.name, nil, [a])]))
        await list.refresh()
        #expect(try site.cache.load()?.machines.count == 2)
        site.cache.failWrites.withLock { $0 = true }
        try reply.save(nobody)
        await list.refresh()
        site.cache.failWrites.withLock { $0 = stillFails }
        try reply.save("")
        try await list.remove(list.removal(of: desk)) { _, _ in }
        #expect(await list.state.machines.map(\.id) == [mac])
        await list.refresh()
        #expect(await list.state.machines.map(\.id) == [mac])
        let reopened = site.list(site.stores(), reply: Memory())
        await reopened.refresh()
        #expect(await reopened.state.machines.map(\.id) == (stillFails ? [] : [mac]))
    }

    @Test func removingDiscardsAnUnreadableArchive() async throws {
        let site = Site(), stores = site.stores(), reply = Memory<String>()
        let list = site.list(stores, reply: reply)
        try site.seeds.save([first.name])
        try await list.addManual(desk.name)
        try reply.save(answer([(desk.name, nil, [a]), (mac.name, nil, [a])]))
        await list.refresh()
        #expect(try site.cache.load()?.machines.count == 2)

        // The newer trust answer omits desk. A fresh process has only the older archive.
        site.cache.failWrites.withLock { $0 = true }
        try reply.save(nobody)
        await list.refresh()
        site.cache.failWrites.withLock { $0 = false }
        site.cache.failReads.withLock { $0 = true }
        let offline = site.list(site.stores(), reply: Memory())
        try await offline.remove(offline.removal(of: desk)) { _, _ in }

        site.cache.failReads.withLock { $0 = false }
        let reopened = site.list(site.stores(), reply: Memory())
        await reopened.refresh()
        // The entire unreadable answer is gone, including the other cached row.
        #expect(await reopened.state.machines.isEmpty)
        #expect(try site.cache.load() == nil)
    }

    /// The Seeds change on the actor of the list, while another one checks them and erases.
    @Test func seedsSavedDuringTheErasingComeAfterIt() async throws {
        let site = Site(), (_, list) = try await omitted(site)
        let shown = try await list.removal(of: desk)
        var draft = try await list.editSeeds()
        draft.input = desk.name
        draft.add()
        let seeds = draft, during = Flag(), done = AsyncStream<Void>.makeStream()
        site.memory.onReplace.withLock {
            $0 = {
                Task.detached {
                    try? await list.save(seeds)
                    done.continuation.yield()
                }
                Thread.sleep(forTimeInterval: 0.2)
                if (try? site.seeds.load()) != [first.name] { during.set() }
            }
        }
        try await list.remove(shown) { _, _ in }
        try #require(await firstWithinDeadline(done.stream) != nil)
        #expect(!during.isSet)
        #expect(try site.seeds.load() == [first.name, desk.name] && site.options.load() == [:])
    }
}

/// What the rules say about one name, seen by nobody in particular. Written from the decision and
/// not from the code: who the machine is, what belongs to it, and what the answers said of it.
private struct Rules: Equatable {
    enum Alert: Equatable { case none, conflict, replacement(Int) }
    enum Word: Equatable { case absent, bare, key(Int) }

    /// Counts machines: another one after a confirmed replacement or a removal.
    var machine = 0
    var key: Int?
    /// Trusted by a touch or by a confirmed Seed, and not only taken from an unconfirmed one.
    var strong = false
    var alert = Alert.none
    /// The keys that the last answer of the confirmed Seed offers in place of the present one.
    var offer: Int?
    var options: String?
    var isManual = true
    /// Times that it was added by hand: once more is not the one that a window showed.
    var additions = 1
    /// Removed on purpose: only a touch or a confirmed Seed brings a key back.
    var barred = false
    /// Removed, and neither added, touched nor listed since: it has no Options to choose.
    var isGone = false
    var everNamed = false
    var listed = false
    var confirmed: Word?
    var informedSince = false
    /// Changes of what the answers say, so that coming back is not staying.
    var turns = 0
    var answers = 0

    var presence: Removal.Presence {
        if listed || informedSince { return .reported }
        if confirmed == .bare { return .withoutIdentity }
        guard everNamed else { return .neverReported }
        return confirmed == nil ? .unknown : .omitted
    }
    var mayRemove: Bool { ![.reported, .unknown].contains(presence) }

    mutating func hear(_ word: Word, confirmed trusted: Bool) {
        let before = presence
        if word != .absent { everNamed = true }
        listed = false
        if case .key(let brought) = word {
            (listed, isGone) = (true, false)
            informedSince = confirmed != nil
            hear(key: brought, confirmed: trusted)
        }
        if trusted {
            offer = nil
            if case .replacement(let brought) = alert, word == .key(brought) { offer = brought }
            confirmed = word
            informedSince = listed
            answers += 1
        }
        if presence != before { turns += 1 }
    }

    private mutating func hear(key brought: Int, confirmed trusted: Bool) {
        guard let key else {
            if trusted || !barred { (self.key, strong, alert) = (brought, trusted, .none) }
            if trusted { barred = false }
            return
        }
        if brought == key {
            if trusted { (strong, alert, barred) = (true, .none, false) }
        } else if trusted {
            if strong { alert = .replacement(brought) } else { (self.key, strong, alert) = (brought, true, .none) }
        } else if case .replacement = alert {} else { alert = .conflict }
    }

    mutating func leave() {
        machine += 1
        (key, strong, alert, offer, options, isManual, barred) = (nil, false, .none, nil, nil, false, true)
        (everNamed, isGone) = (false, true)
        // The answer that named it without a key is still the last one.
        answers += 1
    }

    mutating func replace(by next: Int) {
        machine += 1
        (key, strong, alert, offer, options) = (next, true, .none, nil, nil)
        answers += 1
    }

    /// All that the sheet of a removal shows.
    func looksLike(_ shown: Rules) -> Bool {
        machine == shown.machine && key == shown.key && strong == shown.strong && options == shown.options
            && isManual == shown.isManual && additions == shown.additions && presence == shown.presence && turns == shown.turns
    }
}

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Window A stops at each place where it waits, and window B goes on from there.
private actor TwoWindows {
    enum Step: CaseIterable { case hear, options, add, unmark, touch, replace, remove }
    enum Wait: CaseIterable { case removal, removalDrafts, options, row, mark, question, consent, replacementDrafts }

    let site = Site()
    let store: TrustStore
    let list: MachineList
    var rules = Rules()
    var dice: Dice
    var epochs: [Int: MachineEpoch] = [:]
    var trace: [String] = []
    var refused = 0, done = 0
    private var path: String { trace.suffix(24).joined(separator: " ") }
    private var names = 0

    init(_ seed: UInt64) {
        let stores = site.stores()
        store = stores.trust
        list = site.list(stores, reply: Memory())
        dice = Dice(state: seed)
    }

    private func blob(_ key: Int) -> HostKeyBlob { [b, c, ed(4)][key] }
    private func open() async throws -> TrustAttempt { try await store.open(desk) }

    func start() async throws {
        try site.seeds.save([first.name])
        _ = try await store.ticket()
        try await list.addManual(desk.name)
        try await compare()
    }

    /// Everything on the disk is what the rules say.
    func compare(_ line: Int = #line) async throws {
        let record = try await store.snapshot()
        let keys = record.pins[desk].map { Set($0.keys) }
        #expect(keys == rules.key.map { [blob($0)] }, "key \(path)")
        #expect(try site.options.load()?[desk]?.loginUserOverride == rules.options, "options \(path)")
        #expect(try site.manual.load()?.contains(desk.name) == rules.isManual, "manual \(path)")
        #expect(try await store.removal(of: desk).presence == rules.presence, "presence \(path)")
        let blocked = switch rules.alert { case .none: false; default: true }
        #expect(record.blocked(desk) == blocked, "alert \(path)")
        guard let epoch = try store.currentEpoch(of: desk) else { return }
        #expect(epochs[rules.machine] ?? epoch == epoch, "epoch \(path)")
        epochs[rules.machine] = epoch
        #expect(Set(epochs.values).count == epochs.count, "epochs \(path)")
    }

    private func answered(_ word: Rules.Word) -> String {
        switch word {
        case .absent: nobody
        case .bare: answer([(desk.name, nil, [])])
        case .key(let key): answer([(desk.name, nil, [blob(key)])])
        }
    }

    /// One whole action of window B.
    func act() async throws {
        let step = Step.allCases.randomElement(using: &dice)!
        trace.append("\(step)")
        switch step {
        case .hear:
            let word = [Rules.Word.absent, .absent, .bare, .key(0), .key(1), .key(2)].randomElement(using: &dice)!
            let trusted = Int.random(in: 0..<4, using: &dice) > 0
            trace.append("\(word) \(trusted)")
            try await store.commit(answered(word), from: trusted ? first : other)
            rules.hear(word, confirmed: trusted)
        case .options:
            names += 1
            guard !rules.isGone else {
                await #expect(throws: StorageFailure.removed, "gone \(path)") { try await list.editOptions(for: desk) }
                break
            }
            var draft = try await list.editOptions(for: desk)
            #expect(draft.loginUser == rules.options ?? "")
            draft.loginUser = "user\(names)"
            try await list.save(draft)
            rules.options = draft.loginUser
        case .add:
            try await list.addManual(desk.name)
            if !rules.isManual { rules.additions += 1 }
            (rules.isManual, rules.isGone) = (true, false)
        case .unmark:
            guard rules.isManual, rules.presence != .neverReported else { break }
            try await list.removeManualMark(list.removal(of: desk))
            rules.isManual = false
        case .touch:
            guard rules.key == nil else { break }
            try await store.acceptIfUnpinned(blob(0), for: open()) { _ in true }
            (rules.key, rules.strong, rules.barred, rules.isGone) = (0, true, false, false)
        case .replace:
            guard let next = rules.offer else { break }
            try await store.replaceIdentity(store.requestReplacement(open()) { _ in true })
            rules.replace(by: next)
        case .remove:
            guard rules.mayRemove else { break }
            try await list.remove(list.removal(of: desk)) { _, _ in }
            rules.leave()
        }
        try await compare()
    }

    private func others() async throws {
        for _ in 0..<Int.random(in: 0...4, using: &dice) { try await act() }
        trace.append("|")
    }

    /// Whether A got through must be what the rules say, and then so is everything on the disk.
    private func settle(_ expected: Bool, _ then: (inout Rules) -> Void, _ run: () async throws -> Void) async throws {
        do {
            try await run()
            #expect(expected, "went through \(path)")
            done += 1
        } catch where error as? TrustError == .stale || [.stale, .removed].contains(error as? StorageFailure) || error as? TrustError == .refreshRequired {
            #expect(!expected, "refused \(path)")
            refused += 1
        }
        if expected { then(&rules) }
        try await compare()
    }

    func round() async throws {
        let wait = Wait.allCases.randomElement(using: &dice)!
        trace.append("A:\(wait)")
        let shown = rules
        switch wait {
        case .removal:
            let sheet = try await list.removal(of: desk)
            try await others()
            try await settle(rules.mayRemove && rules.looksLike(shown), { $0.leave() }) { try await list.remove(sheet) { _, _ in } }
        case .removalDrafts:
            let sheet = try await list.removal(of: desk)
            guard rules.mayRemove else { return }
            var expected = false
            let stop = Gatekeeper(), result = Task { [list] in
                do { try await list.remove(sheet) { _, _ in await stop.wait() } } catch { await stop.end(); throw error }
            }
            await stop.reached()
            try await others()
            expected = rules.mayRemove && rules.looksLike(shown)
            await stop.go()
            try await settle(expected, { $0.leave() }) { try await result.value }
        case .options:
            guard !rules.isGone else { return }
            var draft = try await list.editOptions(for: desk)
            draft.loginUser = "late\(trace.count)"
            let late = draft
            try await others()
            try await settle(rules.machine == shown.machine && rules.options == shown.options,
                             { $0.options = late.loginUser }) { try await list.save(late) }
        case .row:
            guard let row = await list.state.machines.first(where: { $0.id == desk }) else { return }
            #expect(row.options.loginUserOverride == rules.options, "row \(path)")
            try await others()
            try await settle(rules.machine == shown.machine, { _ in }) {
                _ = try await store.begin(for: desk, scene: UUID(), as: row.mark)
            }
        case .mark:
            let sheet = try await list.removal(of: desk)
            try await others()
            try await settle(rules.machine == shown.machine && shown.isManual && rules.additions == shown.additions
                                && rules.presence != .neverReported,
                             { $0.isManual = false }) { try await list.removeManualMark(sheet) }
        case .question, .consent, .replacementDrafts:
            guard let next = rules.offer else { return }
            let attempt = try await open(), stop = Gatekeeper()
            let result = Task { [store] in
                do {
                    let consent = try await store.requestReplacement(attempt) { _ in
                        if wait == .question { await stop.wait() }
                        return true
                    }
                    if wait == .consent { await stop.wait() }
                    try await store.replaceIdentity(consent) { _, _ in
                        if wait == .replacementDrafts { await stop.wait() }
                        return false
                    }
                } catch { await stop.end(); throw error }
            }
            await stop.reached()
            try await others()
            let same = rules.machine == shown.machine && rules.answers == shown.answers
                && (rules.options == nil) == (shown.options == nil)
            // Reading the Options in the middle of the write is what another window does all the time.
            site.memory.onReplace.withLock { [settlement = store.settlement] in
                $0 = { _ = try? settlement.with { stores throws(StorageFailure) in try stores.options.read() } }
            }
            await stop.go()
            try await settle(same, { $0.replace(by: next) }) { try await result.value }
            site.memory.onReplace.withLock { $0 = nil }
        }
    }
}

/// Holds one window where it waits, until the test lets it go.
private actor Gatekeeper {
    private var arrived = false, open = false
    private var arrival: CheckedContinuation<Void, Never>?
    private var passage: CheckedContinuation<Void, Never>?

    func wait() async {
        end()
        guard !open else { return }
        await withCheckedContinuation { passage = $0 }
    }
    /// It arrived, or it will never come.
    func end() {
        arrived = true
        arrival?.resume()
        arrival = nil
    }
    func reached() async {
        guard !arrived else { return }
        await withCheckedContinuation { arrival = $0 }
    }
    func go() {
        open = true
        passage?.resume()
        passage = nil
    }
}

@Suite struct InterleavingTests {
    @Test(arguments: 0..<40) func twoWindowsFollowTheRules(_ seed: UInt64) async throws {
        let windows = TwoWindows(seed)
        try await windows.start()
        for _ in 0..<25 {
            try await windows.act()
            try await windows.round()
        }
        // Both outcomes, or the sequence proved nothing.
        let (done, refused) = await (windows.done, windows.refused)
        #expect(done > 0 && refused > 0)
    }
}
