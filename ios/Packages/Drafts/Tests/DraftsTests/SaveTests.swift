import Foundation
import Testing
@testable import Drafts

@Test func localConclusionAndLateMark() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let g = try await store.load(lab.x, path: path).generation
    let ref = try await store.reserve(g)
    let restarted = lab.restart()
    let reserved = try #require(try await restarted.pending(lab.x).pending.first)
    #expect(ref == reserved)
    #expect(!ref.publishing)
    let tooEarly = SaveEvidence(attempt: ref, result: .published(sent))
    await #expect(throws: DraftError.stale) { try await restarted.finishSave(ref, evidence: tooEarly) }
    #expect(ref.host == host)
    #expect(ref.base == base)
    #expect(ref.original == path)
    #expect(ref.destination == target)
    #expect(ref.temporary == Data(("/.tailterm-save-" + ref.id.uuidString).utf8))
    #expect(ref.sentHash == sent.sha256)
    #expect(ref.revision == 1)
    lab.keys.withLock { $0.content[1] = .unavailableNow }
    await #expect(throws: DraftError.unavailableNow) { try await restarted.finishNotSent(ref) }
    lab.keys.withLock { $0.content[1] = .available(Data(repeating: 9, count: 32)) }
    try await restarted.finishNotSent(ref)
    await #expect(throws: DraftError.stale) { try await restarted.finishNotSent(ref) }
    let fresh = try await restarted.load(lab.x, path: path)
    #expect(fresh.draft?.edit == edit())
    #expect(fresh.draft?.pending == nil)
    await #expect(throws: DraftError.stale) { try await restarted.markPublishing(ref, generation: fresh.generation) }
    let second = try await restarted.reserve(fresh.generation)
    #expect(second.id != ref.id)
    try await restarted.finishNotSent(second)
    await #expect(throws: DraftError.stale) { try await restarted.markPublishing(second, generation: fresh.generation) }
}

@Test func uncertainAcrossRotation() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let g = try await store.put(lab.x)
    let ref = try await store.reserve(g)
    try await store.markPublishing(ref, generation: g)
    await #expect(throws: DraftError.stale) { try await store.markPublishing(ref, generation: g) }
    lab.rotate()
    let fresh = lab.restart()
    let pending = try #require(try await fresh.pending(lab.x).pending.first)
    #expect(pending.publishing)
    #expect(pending.id == ref.id)
    await #expect(throws: DraftError.pending) { try await fresh.finishNotSent(pending) }
    await #expect(throws: DraftError.stale) { try await fresh.finishNotSent(ref) }
    for file in [path, target] {
        #expect(try await fresh.pending(lab.x, destination: file).pending == [pending])
    }
    for file in [path, alias] {
        let open = try await fresh.load(lab.x, path: file)
        await #expect(throws: DraftError.pending) { try await fresh.reserve(open.generation) }
    }
    let otherFile = try await fresh.put(lab.x, other)
    let otherSave = try await fresh.reserve(otherFile, destination: other)
    #expect(try await fresh.pending(lab.x).pending.count == 2)
    try await fresh.finishNotSent(otherSave)
    let otherMachine = try await fresh.put(lab.y)
    _ = try await fresh.reserve(otherMachine)
}

@Test func publicationRechecksDestination() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let old = try await store.put(lab.x)
    let first = try await store.reserve(old)
    try await store.markPublishing(first, generation: old)
    lab.rotate()
    lab.keys.withLock { $0.index[1] = .unavailableNow }
    let g = try await store.put(lab.x, alias)
    let second = try await store.reserve(g)
    lab.keys.withLock { $0.index[1] = .available(Data(repeating: 8, count: 32)) }
    await #expect(throws: DraftError.pending) { try await store.markPublishing(second, generation: g) }
}

@Test func proofAndNewerEdit() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let g = try await store.put(lab.x)
    let ref = try await store.reserve(g)
    let copy = try #require(try await store.copies(lab.x, path: path).first).reference.origin
    await #expect(throws: DraftError.pending) { try await store.discard(copy, revision: 1, generation: g) }
    try await store.markPublishing(ref, generation: g)
    let published = try #require(try await store.pending(lab.x).pending.first)
    try await store.store(edit(2, "later"), generation: g)
    let before = try lab.disk.snapshot()
    let changedEpoch = try await Lab.scope(name)
    let proof = SaveEvidence(attempt: published, result: .published(sent))
    for mutation in 0..<6 {
        var wrong = published
        switch mutation {
        case 0: wrong.attempt.id = UUID()
        case 1: wrong.attempt.destination = other
        case 2: wrong.scope = changedEpoch
        case 3: wrong.attempt.revision += 1
        case 4: wrong.record = UUID()
        default: wrong.original = alias
        }
        let forged = SaveEvidence(attempt: wrong, result: .published(sent))
        await #expect(throws: DraftError.stale) { try await store.finishSave(published, evidence: forged) }
        await #expect(throws: DraftError.stale) { try await store.finishSave(wrong, evidence: forged) }
    }
    let mismatch = SaveEvidence(attempt: published, result: .published(base))
    await #expect(throws: DraftError.stale) { try await store.finishSave(published, evidence: mismatch) }
    #expect(try lab.disk.snapshot() == before)
    try await store.finishSave(published, evidence: proof)
    await #expect(throws: DraftError.stale) { try await store.finishSave(published, evidence: proof) }
    let fresh = try await lab.restart().load(lab.x, path: path)
    #expect(fresh.draft?.edit == edit(2, "later", over: sent))
    #expect(fresh.draft?.pending == nil)
}

@Test func definitiveResults() async throws {
    let lab = try await Lab()
    for success in [false, true] {
        let store = lab.restart()
        let g = try await store.load(lab.x, path: path).generation
        let reserved = try await store.reserve(g)
        try await store.markPublishing(reserved, generation: g)
        let ref = try #require(try await store.pending(lab.x).pending.first)
        let evidence = SaveEvidence(attempt: ref, result: success ? .published(sent) : .rejected)
        try await store.finishSave(ref, evidence: evidence)
        let fresh = try await lab.restart().load(lab.x, path: path)
        #expect(fresh.draft?.edit == (success ? nil : edit()))
        #expect(fresh.draft?.pending == nil)
    }
}

@Test func queuedAutosaveKeepsPublishedBase() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let g = try await store.put(lab.x)
    try await store.markPublishing(store.reserve(g), generation: g)
    let ref = try #require(try await store.pending(lab.x).pending.first)
    try await store.store(edit(2), generation: g)
    let queued = edit(3, "queued")
    try await store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(sent)))
    try await store.store(queued, generation: g)
    let reopened = try await lab.restart().load(lab.x, path: path)
    #expect(reopened.draft?.edit == edit(3, "queued", over: sent))
    await #expect(throws: DraftError.stale) {
        try await store.beginSave(edit(4), destination: target, host: host, sentHash: sent.sha256, generation: g)
    }
}
