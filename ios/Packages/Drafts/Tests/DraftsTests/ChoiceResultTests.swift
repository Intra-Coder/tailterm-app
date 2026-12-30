import Foundation
import Synchronization
import Testing
@testable import Drafts

/// Breaks one step of a choice. The bytes stay in the disk of the lab.
private final class Breaking: DraftDisk, Sendable {
    enum Plan: CaseIterable { case write, unconfirmed, firstDelete, secondDelete, reading, blindWrite, lostKey }
    let disk: Memory
    let plan = Mutex<Plan?>(nil)
    let deletes = Mutex(0)
    let blind = Mutex(false)
    let onLanded = Mutex<(@Sendable () -> Void)?>(nil)
    let loseKey: @Sendable () -> Void
    init(_ disk: Memory, loseKey: @escaping @Sendable () -> Void) {
        self.disk = disk
        self.loseKey = loseKey
    }

    func snapshot() throws -> [UUID: Data] {
        if blind.withLock({ $0 }) { throw Leak() }
        return try disk.snapshot()
    }
    func write(_ data: Data, id: UUID, new: Bool) throws {
        let plan = plan.withLock { $0 }
        if plan == .write { throw Leak() }
        try disk.write(data, id: id, new: new)
        onLanded.withLock { $0 }?()
        if plan == .blindWrite { blind.withLock { $0 = true } }
        if plan == .lostKey { loseKey() }
        if plan == .unconfirmed || plan == .blindWrite || plan == .lostKey { throw Leak() }
    }
    func remove(_ id: UUID) throws {
        let count = deletes.withLock { $0 += 1; return $0 }
        let plan = plan.withLock { $0 }
        if plan == .firstDelete || plan == .secondDelete && count == 2 { throw Leak() }
        try disk.remove(id)
        if plan == .reading, count == 2 { blind.withLock { $0 = true } }
    }
}

@Test func choiceTellsHowFarItWent() async throws {
    for plan in Breaking.Plan.allCases {
        let lab = try await Lab()
        let disk = Breaking(lab.disk) { lab.keys.withLock { $0.index[4] = .unavailableNow } }
        for index: UInt64 in 1...3 {
            if index > 1 {
                lab.keys.withLock {
                    $0.index[index - 1] = .unavailableNow
                    $0.index[index] = .available(Data(repeating: UInt8(9 - index), count: 32))
                    $0.activeIndex = index
                }
            }
            _ = try await lab.restart().put(lab.x, path, edit(index, "copy \(index)"))
        }
        lab.keys.withLock {
            for index: UInt64 in 1...2 { $0.index[index] = .available(Data(repeating: UInt8(9 - index), count: 32)) }
            // Only the record written by the choice uses this key.
            $0.index[4] = .available(Data(repeating: 5, count: 32))
            $0.activeIndex = 4
        }
        let store = lab.restart(disk)
        let seen = try await store.copies(lab.x, path: path).map(\.reference)
        try #require(seen.count == 3)
        let before = try lab.disk.snapshot()
        disk.plan.withLock { $0 = plan }
        do {
            let result = plan == .reading || plan == .secondDelete || plan == .firstDelete
                ? try await store.choose(lab.x, path: path, seen: seen, keeping: seen[0])
                : try await store.choose(lab.x, path: path, seen: seen, using: edit(1, "memory"))
            switch (plan, result) {
            case (.unconfirmed, .leftovers(let chosen, let copies, .storage)):
                #expect(copies.count == 4 && copies.contains { $0.reference.origin == chosen.origin })
            case (.firstDelete, .leftovers(_, let copies, .storage)): #expect(copies.count == 3)
            case (.secondDelete, .leftovers(_, let copies, .storage)): #expect(copies.count == 2)
            case (.reading, .unread(let chosen, .storage)):
                #expect(try lab.disk.snapshot().count == 1 && chosen.edit.revision == 4)
            case (.blindWrite, .unknown), (.lostKey, .unknown): #expect(try lab.disk.snapshot().count == 4)
            default: Issue.record("Wrong result for \(plan)")
            }
            #expect(try lab.disk.snapshot() != before)
        } catch {
            // An error is the proof that nothing changed.
            #expect(plan == .write && error as? DraftError == .storage)
            #expect(try lab.disk.snapshot() == before)
        }
    }
}

@Test func hiddenChoiceIsNotFinished() async throws {
    let lab = try await Lab()
    let disk = Breaking(lab.disk) {}
    _ = try await lab.restart().put(lab.x, path, edit(1, "one"))
    let store = lab.restart(disk)
    let seen = try await store.copies(lab.x, path: path).map(\.reference)
    // The index key goes away once the choice is written.
    disk.onLanded.withLock { $0 = { lab.keys.withLock { $0.index[1] = .unavailableNow } } }
    guard case .unread(_, .unavailableNow) = try await store.choose(lab.x, path: path, seen: seen, keeping: seen[0])
    else { Issue.record("A hidden copy is not a finished choice"); return }
}

@Test func unreadableCopyNamesItsOwnPath() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let generation = try await store.put(lab.x, alias, edit())
    let ref = try await store.beginSave(edit(), destination: path, host: host, sentHash: sent.sha256, generation: generation)
    try await store.markPublishing(ref, generation: generation)
    lab.keys.withLock { $0.content[1] = .unavailableNow }
    let through = try await store.pending(lab.x, destination: path)
    #expect(through.unreadable.count == 1 && through.own.isEmpty)
    #expect(try await store.pending(lab.x, destination: alias).own.count == 1)
}

@Test func anotherCopyIsNotTheChosenOne() async throws {
    let lab = try await Lab()
    let disk = Breaking(lab.disk) {}
    let second = Data(repeating: 7, count: 32)
    _ = try await lab.restart().put(lab.x, path, edit(1, "one"))
    let first = try #require(lab.keys.withLock { $0.index[1] })
    lab.keys.withLock {
        $0.index[1] = .unavailableNow
        $0.index[2] = .available(second)
        $0.activeIndex = 2
    }
    _ = try await lab.restart().put(lab.x, path, edit(1, "never seen"))
    lab.keys.withLock {
        $0.index[1] = first
        $0.index[2] = .unavailableNow
        $0.activeIndex = 1
    }
    let store = lab.restart(disk)
    let seen = try await store.copies(lab.x, path: path).map(\.reference)
    try #require(seen.count == 1)
    // The key of the chosen copy goes away as the key of another one returns.
    disk.onLanded.withLock { $0 = { lab.keys.withLock {
        $0.index[1] = .unavailableNow
        $0.index[2] = .available(second)
    } } }
    guard case .unread(let chosen, .unavailableNow) = try await store.choose(lab.x, path: path, seen: seen, keeping: seen[0])
    else { Issue.record("A copy nobody chose was taken as the choice"); return }
    #expect(chosen.edit.text == "one")
}

@Test func recordIsHeldWhileOnlyItsKeyIsMissing() async throws {
    let lab = try await Lab(), store = lab.restart()
    let opening = try await store.load(lab.x, path: path)
    #expect(try await !store.holds(opening.origin))
    try await store.store(edit(), generation: opening.generation)
    #expect(try await store.holds(opening.origin))
    let keys = lab.keys.withLock { $0 }
    lab.keys.withLock { $0.content[1] = .unavailableNow }
    #expect(try await store.holds(opening.origin))
    lab.keys.withLock { $0 = keys; $0.index[1] = .unavailableNow }
    #expect(try await store.holds(opening.origin))
    lab.keys.withLock { $0 = keys; $0.content[1] = .lost }
    #expect(try await !store.holds(opening.origin))
    lab.keys.withLock { $0 = keys }
    lab.disk.broken.withLock { $0 = true }
    await #expect(throws: DraftError.storage) { try await store.holds(opening.origin) }
    lab.disk.broken.withLock { $0 = false }
    lab.disk.flip(try #require(lab.disk.records.withLock { $0.keys.first }))
    #expect(try await !store.holds(opening.origin))
}
