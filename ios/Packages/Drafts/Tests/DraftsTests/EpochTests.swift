import Foundation
@testable import Machines
import Testing
@testable import Drafts

private func publish(_ lab: Lab, _ scope: DraftScope, file: Data = path) async throws -> PendingRef {
    let store = lab.restart()
    let g = try await store.put(scope, file)
    try await store.markPublishing(store.reserve(g), generation: g)
    return try #require(try await store.pending(scope).pending.first)
}

@Test func previousEpochBlocksBothTransitions() async throws {
    let lab = try await Lab()
    _ = try await publish(lab, lab.x)
    let current = try await Lab.scope(name)
    let store = lab.restart()
    #expect(try await store.load(current, path: path).draft == nil)
    #expect(try await store.pending(current).pending.isEmpty)
    for (file, destination) in [(path, other), (target, other), (alias, target), (alias, path)] {
        #expect(try await store.isBlocked(current, path: file, destination: destination))
        let g = try await store.load(current, path: file).generation
        let before = try lab.disk.snapshot()
        await #expect(throws: DraftError.pending) { try await store.reserve(g, destination: destination) }
        #expect(try lab.disk.snapshot() == before)
    }
    let different = try await store.put(current, other)
    _ = try await store.reserve(different, destination: other)
    _ = try await store.reserve(store.put(lab.y))
    lab.rotate()
    lab.keys.withLock { $0.index[1] = .unavailableNow }
    let live = try await store.put(current, alias)
    let reserved = try await store.reserve(live)
    lab.keys.withLock { $0.index[1] = .available(Data(repeating: 8, count: 32)) }
    let before = try lab.disk.snapshot()
    await #expect(throws: DraftError.pending) { try await store.markPublishing(reserved, generation: live) }
    #expect(try lab.disk.snapshot() == before)
    try await store.finishNotSent(reserved)
}

@Test func keptDraftsAreNeverReattached() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let original = try await store.put(lab.x)
    _ = try await store.put(lab.y, other, edit(5, ""))
    let newX = try await Lab.scope(name)
    let newY = try await Lab.scope(lab.y.machine.name)
    let current = [newX.machine: newX.epoch, newY.machine: newY.epoch]
    #expect(try await store.savedDrafts(current: [lab.x.machine: lab.x.epoch, lab.y.machine: lab.y.epoch]).isEmpty)
    await #expect(throws: DraftError.unavailableNow) { try await store.savedDrafts(current: nil) }
    let saved = try await store.savedDrafts(current: current)
    #expect(saved.count == 2)
    let one = try #require(saved.first { $0.machine == lab.x.machine })
    #expect(one.path == path && one.text == text && one.phase == .local)
    #expect(saved.first { $0.machine == lab.y.machine }?.text == "")
    #expect(try await store.load(newX, path: path).draft == nil)
    #expect(try await store.load(newY, path: other).draft == nil)
    let remainder = try await store.removeAll(newX)
    #expect(remainder.otherEpochs == 1)
    #expect(try await lab.restart().savedDrafts(current: [:]).count == 2)
    try await store.store(edit(2, "more"), generation: original)
    let before = try lab.disk.snapshot()
    await #expect(throws: DraftError.stale) { try await store.discardSaved(one, current: { current }) { _ in true } }
    let latest = try #require(try await store.savedDrafts(current: current).first { $0.machine == newX.machine })
    await #expect(throws: DraftError.declined) { try await store.discardSaved(latest, current: { current }) { _ in false } }
    await #expect(throws: DraftError.unavailableNow) { try await store.discardSaved(latest, current: { nil }) { _ in true } }
    #expect(try lab.disk.snapshot() == before)
    try await store.discardSaved(latest, current: { current }) { $0.text == "more" }
    #expect(try await lab.restart().savedDrafts(current: current).map(\.text) == [""])
    await #expect(throws: DraftError.stale) { try await store.store(edit(4), generation: original) }
    lab.disk.broken.withLock { $0 = true }
    await #expect(throws: DraftError.storage) { try await store.savedDrafts(current: current) }
}

@Test func erasedTextKeepsUncertainty() async throws {
    for erase in [true, false] {
        let lab = try await Lab()
        let sentRef = try await publish(lab, lab.x)
        let current = try await Lab.scope(name)
        let known = [current.machine: current.epoch]
        let store = lab.restart()
        let old = try #require(try await store.savedDrafts(current: known).first)
        #expect(old.phase == .uncertain && old.destination == target && old.temporary == sentRef.temporary)
        if erase { try await store.discardSaved(old, current: { known }) { _ in true } }
        let fresh = lab.restart()
        let kept = try #require(try await fresh.savedDrafts(current: known).first)
        #expect(kept.text == (erase ? nil : text))
        #expect(kept.phase == .uncertain && kept.temporary == sentRef.temporary)
        if erase {
            await #expect(throws: DraftError.stale) { try await fresh.discardSaved(kept, current: { known }) { _ in true } }
        }
        let g = try await fresh.put(current, alias)
        await #expect(throws: DraftError.pending) { try await fresh.reserve(g) }
        let visitor = MachineStanding(current)
        let proof = PreviousVerification(copy: kept.reference, visitor: visitor, path: alias, destination: target,
                                         attempt: sentRef.id, outcome: erase ? .verified : .abandonedAfterFailedCheck)
        let wrong = PreviousVerification(copy: kept.reference, visitor: visitor, path: alias, destination: target,
                                         attempt: UUID(), outcome: .verified)
        let choice = RecordedChoice(verification: proof)
        let before = try lab.disk.snapshot()
        await #expect(throws: DraftError.stale) { try await fresh.finishPrevious(wrong, choice: choice) }
        await #expect(throws: DraftError.stale) { try await fresh.finishPrevious(wrong, choice: RecordedChoice(verification: wrong)) }
        #expect(try lab.disk.snapshot() == before)
        lab.disk.refuseWrite.withLock { $0 = true }
        await #expect(throws: DraftError.storage) { try await fresh.finishPrevious(proof, choice: choice) }
        #expect(try await lab.restart().isBlocked(current, path: alias, destination: target))
        lab.disk.refuseWrite.withLock { $0 = false }
        try await fresh.finishPrevious(proof, choice: choice)
        await #expect(throws: DraftError.stale) { try await fresh.finishPrevious(proof, choice: choice) }
        // Nobody knows whether it was saved, so it is still here and still says so.
        let left = try await lab.restart().savedDrafts(current: known)
        #expect(left.map(\.text) == [erase ? nil : text])
        #expect(left.allSatisfy { $0.phase == .uncertain && $0.temporary == sentRef.temporary })
        _ = try await fresh.reserve(g)
    }
}

@Test func revalidateDuringSavedDiscard() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let g = try await store.put(lab.x)
    let shown = try #require(try await store.savedDrafts(current: [:]).first)
    await #expect(throws: DraftError.stale) {
        try await store.discardSaved(shown, current: { [:] }) { _ in
            do { try await store.store(edit(2, "edited while asking"), generation: g) }
            catch { return false }
            return true
        }
    }
    #expect(try await lab.restart().savedDrafts(current: [:]).first?.text == "edited while asking")
}
