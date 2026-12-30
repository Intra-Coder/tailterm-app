import Foundation
import Testing
@testable import Drafts

@Test func unknownDoesNotBlockOrOverwrite() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    _ = try await store.put(lab.x)
    let original = try lab.disk.snapshot()
    let id = try #require(original.keys.first)
    lab.rotate()
    lab.keys.withLock { $0.index[1] = .unavailableNow }
    let fresh = lab.restart()
    #expect(try await fresh.pending(lab.x).unattributed.map(\.reason) == [.unavailableNow])
    await #expect(throws: DraftError.unavailableNow) { try await fresh.requestDiscard { _ in
        Issue.record("Offered temporary loss"); return true
    } }
    let new = try await fresh.put(lab.x, path, edit(5))
    #expect(try lab.disk.snapshot()[id] == original[id])
    lab.keys.withLock { $0.index[1] = .available(Data(repeating: 8, count: 32)) }
    await #expect(throws: DraftError.reconciliationRequired) { try await fresh.load(lab.x, path: path) }
    await #expect(throws: DraftError.stale) { try await fresh.store(edit(6), generation: new) }
    let copies = try await fresh.copies(lab.x, path: path)
    #expect(Set(copies.map { $0.edit.revision }) == [1, 5])
    #expect(try lab.disk.snapshot().count == 2)
}

@Test func attributedDamageAndMixedInventory() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let g = try await store.put(lab.x)
    _ = try await store.reserve(g)
    let id = try #require(try lab.disk.snapshot().keys.first)
    lab.disk.flip(id)
    let original = try lab.disk.snapshot()[id]
    lab.rotate()
    let fresh = lab.restart()
    await #expect(throws: DraftError.damaged) { try await fresh.load(lab.x, path: path) }
    let another = try await fresh.put(lab.x, alias)
    await #expect(throws: DraftError.damaged) { try await fresh.reserve(another) }
    for file in [path, target] {
        #expect(try await fresh.pending(lab.x, destination: file).unreadable.map(\.reason) == [.damaged])
    }
    let b = try await fresh.put(lab.x, other)
    _ = try await fresh.reserve(b, destination: other)
    let y = try await fresh.put(lab.y)
    _ = try await fresh.reserve(y)
    let mixed = try await fresh.pending(lab.x)
    #expect(mixed.pending.count == 1)
    #expect(mixed.unreadable.count == 1)
    #expect(mixed.unattributed.isEmpty)
    #expect(try lab.disk.snapshot()[id] == original)
    let consent = try await fresh.requestDiscard { $0.count == 1 }
    try await fresh.discardUnreadable(consent)
    #expect(try await fresh.pending(lab.y).pending.count == 1)
    #expect(try await fresh.pending(lab.x).pending.count == 1)
}

@Test func temporaryLossAndExactConsent() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let g = try await store.put(lab.x)
    _ = try await store.put(lab.y)
    let copy = try #require(try await store.copies(lab.x, path: path).first).reference.origin
    let original = try lab.disk.snapshot()
    lab.keys.withLock { $0.content[1] = .unavailableNow }
    await #expect(throws: DraftError.unavailableNow) { try await store.store(edit(2), generation: g) }
    await #expect(throws: DraftError.unavailableNow) { try await store.discard(copy, revision: 1, generation: g) }
    await #expect(throws: DraftError.unavailableNow) { try await store.load(lab.x, path: path) }
    await #expect(throws: DraftError.unavailableNow) { try await store.requestDiscard { _ in
        Issue.record("Offered temporary loss"); return true
    } }
    #expect(try lab.disk.snapshot() == original)
    lab.keys.withLock { $0.content[1] = .available(Data(repeating: 9, count: 32)) }
    #expect(try await store.load(lab.x, path: path).draft?.edit == edit())
    lab.keys.withLock { $0.content[1] = .lost }
    await #expect(throws: DraftError.lost) { try await store.load(lab.x, path: path) }
    await #expect(throws: DraftError.declined) { try await store.requestDiscard { _ in false } }
    let consent = try await store.requestDiscard { $0.count == 2 }
    await #expect(throws: DraftError.stale) { try await lab.restart().discardUnreadable(consent) }
    #expect(try lab.disk.snapshot() == original)
    let id = try #require(original.keys.first)
    lab.disk.flip(id)
    await #expect(throws: DraftError.stale) { try await store.discardUnreadable(consent) }
    let changed = try await store.requestDiscard { $0.count == 2 }
    lab.disk.records.withLock { $0[UUID()] = Data() }
    await #expect(throws: DraftError.stale) { try await store.discardUnreadable(changed) }
    let latest = try await store.requestDiscard { $0.count == 3 }
    try await store.discardUnreadable(latest)
    await #expect(throws: DraftError.stale) { try await store.discardUnreadable(latest) }
    #expect(try lab.disk.snapshot().isEmpty)
    lab.keys.withLock {
        $0.activeContent = 2
        $0.content[2] = .available(Data(repeating: 12, count: 32))
    }
    _ = try await store.put(lab.x)
    #expect(try await lab.restart().load(lab.x, path: path).draft?.edit == edit())
}

@Test func selectiveRemoval() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    _ = try await store.put(lab.y)
    let hidden = try lab.disk.snapshot()
    lab.rotate()
    lab.keys.withLock { $0.index[1] = .unavailableNow }
    let stale = try await store.put(lab.x)
    let neverWritten = try await store.load(lab.x, path: alias).generation
    _ = try await store.put(lab.x, other)
    _ = try await store.put(lab.y, other)
    let result = try await store.removeAll(lab.x)
    #expect(result.unattributed == 1)
    #expect(result.otherEpochs == 0)
    await #expect(throws: DraftError.stale) { try await store.store(edit(), generation: neverWritten) }
    await #expect(throws: DraftError.stale) { try await store.store(edit(2), generation: stale) }
    #expect(try lab.disk.snapshot().count == 2)
    for (id, bytes) in hidden { #expect(try lab.disk.snapshot()[id] == bytes) }
    lab.keys.withLock { $0.index[1] = .available(Data(repeating: 8, count: 32)) }
    for file in [path, other] {
        #expect(try await store.load(lab.y, path: file).draft?.edit == edit())
        #expect(try await store.load(lab.x, path: file).draft == nil)
    }
}

@Test func bindingAndTamper() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let g = try await store.put(lab.x)
    let first = try #require(try lab.disk.snapshot().values.first)
    try await store.store(edit(2), generation: g)
    let second = try #require(try lab.disk.snapshot().values.first)
    #expect(try Envelope(first).body.prefix(12) != Envelope(second).body.prefix(12))
    _ = try await store.put(lab.y, other)
    let saved = try lab.disk.snapshot()
    let ids = Array(saved.keys)
    #expect(try await lab.restart(installation: UUID()).pending(lab.x).unattributed.count == 2)
    lab.disk.records.withLock { $0 = [ids[0]: saved[ids[1]]!, ids[1]: saved[ids[0]]!] }
    #expect(try await store.pending(lab.x).unattributed.count == 2)
    try await store.removeAll(lab.x)
    #expect(try lab.disk.snapshot().count == 2)
    let one = try Envelope(saved[ids[0]]!)
    let two = try Envelope(saved[ids[1]]!)
    var modified = one
    modified.body = two.body
    lab.disk.records.withLock { $0 = saved; $0[ids[0]] = modified.bytes }
    #expect(try await store.unreadableCopies().map(\.reason) == [.damaged])
    modified = one
    modified.header = two.header
    lab.disk.records.withLock { $0[ids[0]] = modified.bytes }
    #expect(try await store.pending(lab.x).unattributed.count == 1)
    modified = one
    modified.signature[0] ^= 1
    lab.disk.records.withLock { $0[ids[0]] = modified.bytes }
    #expect(try await store.pending(lab.x).unattributed.count == 1)
}

@Test func refusesSharedKeys() async throws {
    let lab = try await Lab()
    lab.keys.withLock { $0.content[1] = $0.index[1] }
    await #expect(throws: DraftError.storage) { try await lab.restart().put(lab.x) }
    #expect(try lab.disk.snapshot().isEmpty)
}

@Test func recoveredIndexRequiresReopen() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    _ = try await store.put(lab.x)
    let original = try lab.disk.snapshot()
    lab.rotate()
    lab.keys.withLock { $0.index[1] = .unavailableNow }
    let empty = try await store.load(lab.x, path: path)
    #expect(empty.draft == nil)
    lab.keys.withLock { $0.index[1] = .available(Data(repeating: 8, count: 32)) }
    await #expect(throws: DraftError.stale) { try await store.store(edit(2), generation: empty.generation) }
    #expect(try lab.disk.snapshot() == original)
}

@Test func encryptedFramesHaveFreshNonces() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let g = try await store.load(lab.x, path: path).generation
    var nonces = Set<Data>()
    for revision: UInt64 in 1...8 {
        try await store.store(edit(revision), generation: g)
        let bytes = try #require(try lab.disk.snapshot().values.first)
        let envelope = try Envelope(bytes)
        let size = envelope.body.prefix(8).reduce(0) { ($0 << 8) | Int($1) }
        nonces.insert(Data(envelope.body.dropFirst(8).prefix(12)))
        nonces.insert(Data(envelope.body.dropFirst(8 + size).prefix(12)))
        assertPrivate(bytes)
    }
    #expect(nonces.count == 16)
}

@Test func resetDoesNotDependOnTrust() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let ref = try await store.reserve(store.put(lab.x))
    let g = try await store.load(lab.x, path: path).generation
    try await store.markPublishing(ref, generation: g)
    // Reset replaces trust only. Reconstruct the client from registration alone.
    let scope = Lab.scope(name, epoch: lab.x.persistentID)
    let reopened = lab.restart()
    let pending = try #require(try await reopened.pending(scope).pending.first)
    #expect(pending.id == ref.id)
    try await reopened.finishSave(pending, evidence: SaveEvidence(attempt: pending, result: .rejected))
    _ = try await reopened.reserve(reopened.load(scope, path: path).generation)
}

@Test func failedDiscardConsumesConsentWithoutLeaking() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    _ = try await store.put(lab.x)
    lab.disk.flip(try #require(try lab.disk.snapshot().keys.first))
    let copy = try lab.disk.snapshot()
    let consent = try await store.requestDiscard { _ in true }
    lab.disk.refuseDelete.withLock { $0 = true }
    do {
        try await store.discardUnreadable(consent)
        Issue.record("Unexpected deletion")
    } catch {
        #expect(error == .storage)
        assertPrivate(Data(String(reflecting: error).utf8))
    }
    await #expect(throws: DraftError.storage) { try await store.removeAll(lab.x) }
    lab.disk.refuseDelete.withLock { $0 = false }
    await #expect(throws: DraftError.stale) { try await store.discardUnreadable(consent) }
    #expect(try lab.disk.snapshot() == copy)
    try await store.removeAll(lab.x)
    #expect(try lab.disk.snapshot().isEmpty)
}

@Test func changedWhileAsking() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    _ = try await store.put(lab.x)
    let id = try #require(try lab.disk.snapshot().keys.first)
    lab.disk.flip(id)
    await #expect(throws: DraftError.stale) {
        try await store.requestDiscard { _ in
            lab.disk.flip(id)
            return true
        }
    }
    #expect(try await store.load(lab.x, path: path).draft?.edit == edit())
}

@Test func mixedLossPreservesTemporaryCopies() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    _ = try await store.put(lab.x)
    let first = try lab.disk.snapshot()
    lab.keys.withLock {
        $0.content[1] = .unavailableNow
        $0.activeContent = 2
        $0.content[2] = .available(Data(repeating: 11, count: 32))
    }
    _ = try await store.put(lab.y)
    lab.keys.withLock { $0.content[2] = .lost }
    let consent = try await store.requestDiscard { $0.map(\.reason) == [.lost] }
    try await store.discardUnreadable(consent)
    #expect(try lab.disk.snapshot() == first)
}

@Test func futureFormatIsNotDamage() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    _ = try await store.put(lab.x)
    let pair = try #require(try lab.disk.snapshot().first)
    var envelope = try Envelope(pair.value)
    var header = try #require(try JSONSerialization.jsonObject(with: envelope.header) as? [String: Any])
    header["version"] = 2
    envelope.header = try JSONSerialization.data(withJSONObject: header)
    var signed = Data()
    for field in [Data("draft-v1".utf8), Data(lab.installation.uuidString.utf8), envelope.header] {
        withUnsafeBytes(of: UInt64(field.count).bigEndian) { signed.append(contentsOf: $0) }
        signed.append(field)
    }
    envelope.signature = try Platform.mac(signed, key: Data(repeating: 8, count: 32))
    try lab.disk.write(envelope.bytes, id: pair.key, new: false)
    let before = try lab.disk.snapshot()
    #expect(try await store.unreadableCopies().map(\.reason) == [.newerFormat])
    await #expect(throws: DraftError.newerFormat) { try await store.load(lab.x, path: path) }
    await #expect(throws: DraftError.newerFormat) { try await store.requestDiscard { _ in true } }
    #expect(try lab.disk.snapshot() == before)
}

@Test func inventoryTellsLockFromDiskFailure() async throws {
    let lab = try await Lab()
    let locked = DraftStore(disk: lab.disk, installation: lab.installation) { throw DraftError.unavailableNow }
    await #expect(throws: DraftError.unavailableNow) { try await locked.pending(lab.x) }
    lab.disk.broken.withLock { $0 = true }
    await #expect(throws: DraftError.storage) { try await lab.restart().pending(lab.x) }
}
