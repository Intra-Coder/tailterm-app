import Foundation
@testable import Machines
import Synchronization
import Testing
@testable import Tailterm

/// Holds each turn of the folder until the main thread lets it go. Then it fails, as with a full disk,
/// until the test says otherwise.
private final class SlowFolder: Sendable {
    let tries = Atomic(0)
    let full = Atomic(true)
    let late = Atomic(false)
    private let free = Atomic(0)

    func prepare() throws {
        let turn = tries.add(1, ordering: .relaxed).newValue
        let end = ContinuousClock.now + .seconds(10)
        while free.load(ordering: .relaxed) < turn, !late.load(ordering: .relaxed) {
            if ContinuousClock.now > end { late.store(true, ordering: .relaxed) }
            sched_yield()
        }
        if full.load(ordering: .relaxed) { throw CocoaError(.fileWriteOutOfSpace) }
    }

    /// Lets one more turn go.
    func release() { free.add(1, ordering: .relaxed) }

    /// Until this turn holds the disk. One that never comes counts as late.
    @MainActor
    func holds(_ turn: Int) async {
        if await !comes({ tries.load(ordering: .relaxed) >= turn }) { late.store(true, ordering: .relaxed) }
    }
}

/// Lets the others run until the condition is true. The limit only ends a test that already failed.
@MainActor
private func comes(_ condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(10)
    while !condition() {
        if ContinuousClock.now > end { return false }
        await Task.yield()
    }
    return true
}

@MainActor
@Suite struct SlowDeviceTests {
    private let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let service = "test.tailterm." + UUID().uuidString

    private func composition() -> DeviceComposition {
        DeviceComposition(arguments: [], support: support, service: service)
    }

    // The folder never becomes ready in the first two, so they do not ask for the trust of the process.
    @Test func aSlowFolderLeavesTheMainThreadFree() async {
        let composition = composition()
        let folder = SlowFolder()
        let events = DeviceEvents(available: { true }, composition: composition) { try folder.prepare() }
        var opened = 0
        let window = Task { await events.start(); opened += 1 }
        let list = Task { await events.start(); opened += 1 }
        await folder.holds(1)
        for _ in 0..<100 { await Task.yield() }
        // The disk is still held. The main thread runs, and whoever needs the folder waits.
        #expect(opened == 0)
        // The device locks in the middle. The last event is the one that counts.
        let locking = events.changed(locking: true)
        #expect(!composition.availability.value)
        #expect(events.locked)
        folder.release()
        await window.value
        await list.value
        await locking?.value
        #expect(folder.late.load(ordering: .relaxed) == false)
        #expect(!composition.availability.value)
        #expect(folder.tries.load(ordering: .relaxed) == 1)
        // The failure is from before the lock, so there is no notice of it.
        #expect(events.preparation == .waiting)
        #expect(events.locked)
    }

    @Test func onlyTheLatestUnlockRereadsTheList() async throws {
        let folder = SlowFolder()
        let unlocked = LockedFlag(false)
        let events = DeviceEvents(available: { unlocked.value }, composition: composition()) { try folder.prepare() }
        var readings = 0
        await events.start()
        events.attach(reread: { readings += 1 }, refresh: { readings += 1 })
        unlocked.value = true
        let first = try #require(events.changed())
        await folder.holds(1)

        unlocked.value = false
        events.changed(locking: true)
        unlocked.value = true
        let second = try #require(events.changed())
        folder.release()
        await folder.holds(2)
        await first.value
        #expect(readings == 0)
        folder.release()
        await second.value
        #expect(readings == 1)
        #expect(folder.late.load(ordering: .relaxed) == false)
    }

    /// "Tentar de novo" with a slow disk shows the progress, runs once and tells why it failed.
    @Test func tryingTheFolderAgainWaitsForTheDisk() async {
        let folder = SlowFolder()
        let events = DeviceEvents(available: { true }, composition: composition()) { try folder.prepare() }
        folder.release()
        await events.start()
        #expect(events.preparation == .unavailable(.space))
        let again = events.retry()
        await folder.holds(2)
        #expect(events.retrying && events.retries == 0)
        #expect(events.retry() == nil)
        folder.release()
        await again?.value
        #expect(!events.retrying && events.retries == 1)
        #expect(events.preparation == .unavailable(.space))
        #expect(folder.tries.load(ordering: .relaxed) == 2)
        #expect(folder.late.load(ordering: .relaxed) == false)
    }

    /// Locking and unlocking while the folder is on the disk. Each answer counts only for its own time.
    @Test func theWindowKeepsItsListUntilTheFolderAnswers() async throws {
        let composition = composition()
        let device = composition.files.device
        defer {
            try? device.vault.remove()
            try? FileManager.default.removeItem(at: support)
        }
        composition.availability.value = true
        try device.prepare()
        let trust = TrustStore(adapter: device, directory: device.root, manual: DeviceStorage.Names(storage: device),
                               cache: DeviceStorage.Cache(storage: device), unlocked: device.unlocked,
                               hasDrafts: device.hasDrafts)
        let list = MachineList(stores: composition.files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        try await list.addManual("lua")

        let unlocked = LockedFlag(false)
        let folder = SlowFolder()
        let events = DeviceEvents(available: { unlocked.value }, composition: composition, trust: trust) {
            try folder.prepare()
        }
        await events.start()
        events.attach(list)
        let states = await list.states()
        var last: MachineListState?
        let window = Task { for await state in states { last = state } }
        defer { window.cancel() }
        // The first search ends here. From now on only the events make the list tell something.
        await list.refresh()
        #expect(await comes { last.map { $0.phase != .loading } == true })
        let old = try #require(last)
        #expect(old.manualCondition == .unavailableNow && events.holds(old))

        unlocked.value = true
        let first = events.changed()
        await folder.holds(1)
        #expect(events.holds(old))
        events.changed(locking: true)
        let second = events.changed()
        folder.release()
        await first?.value
        // The second turn has the disk now. Nothing was said about the time after the lock.
        #expect(events.holds(old))
        #expect(events.preparation == .waiting)
        folder.release()
        await second?.value
        #expect(!events.holds(old))
        #expect(events.preparation == .unavailable(.space))
        // What the owner added can be read, so the list is published again below the notice.
        #expect(await comes { last?.manualCondition == .intact })

        // The device locks and the notice of it is still on the way. The window keeps what it had.
        events.changed(locking: true)
        let early = events.changed()
        await folder.holds(3)
        unlocked.value = false
        folder.release()
        await early?.value
        #expect(events.holds(old))
        unlocked.value = true

        // Ready at last, but the device locks before the answer. The next event takes it, with no other turn of the disk.
        folder.full.store(false, ordering: .relaxed)
        let third = events.changed()
        await folder.holds(4)
        events.changed(locking: true)
        folder.release()
        await third?.value
        #expect(events.preparation == .unavailable(.space) && events.locked)
        await events.changed()?.value
        #expect(events.preparation == .ready && events.problem == nil)
        #expect(folder.tries.load(ordering: .relaxed) == 4)
        #expect(folder.late.load(ordering: .relaxed) == false)
    }
}
