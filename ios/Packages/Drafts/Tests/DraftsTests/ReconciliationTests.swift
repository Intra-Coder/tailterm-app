import Foundation
@testable import Machines
import Testing
@testable import Drafts

private enum Phase { case none, reserved, publishing }

private func makeCopy(_ store: DraftStore, _ scope: DraftScope, _ value: Edit, _ phase: Phase,
                      destination: Data = target) async throws -> DraftGeneration {
    let g = try await store.put(scope, path, value)
    if phase != .none {
        let ref = try await store.beginSave(value, destination: destination, host: host,
                                             sentHash: sent.sha256, generation: g)
        if phase == .publishing { try await store.markPublishing(ref, generation: g) }
    }
    return g
}

// The same rotation and restored index as unknownDoesNotBlockOrOverwrite.
private func duplicate(_ lab: Lab, _ first: Phase = .none, _ second: Phase = .none,
                       disk: (any DraftDisk)? = nil) async throws -> (DraftStore, DraftGeneration) {
    _ = try await makeCopy(lab.restart(disk), lab.x, edit(), first)
    lab.rotate()
    lab.keys.withLock { $0.index[1] = .unavailableNow }
    let fresh = lab.restart(disk)
    let g = try await makeCopy(fresh, lab.x, edit(5, "new", over: sent), second, destination: other)
    lab.keys.withLock { $0.index[1] = .available(Data(repeating: 8, count: 32)) }
    return (fresh, g)
}

private func choose(_ store: DraftStore, _ scope: DraftScope, _ copies: [Draft],
                    _ revision: UInt64, text: String? = nil) async throws -> DraftOpen {
    let selected = try #require(copies.first { $0.edit.revision == revision })
    return try await store.reconcile(scope, path: path, seen: copies.map(\.reference),
                                     keeping: selected.reference, continuation: text)
}

@Test func chooseAndResume() async throws {
    for keep: UInt64 in [1, 5] {
        let lab = try await Lab()
        let (store, _) = try await duplicate(lab)
        await #expect(throws: DraftError.reconciliationRequired) { try await store.load(lab.x, path: path) }
        let copies = try await store.copies(lab.x, path: path)
        #expect(Set(copies.map { $0.edit.revision }) == [1, 5])
        let selected = try #require(copies.first { $0.edit.revision == keep })
        let opening = try await choose(store, lab.x, copies, keep)
        let expected = edit(6, selected.edit.text, over: selected.edit.base)
        #expect(opening.draft?.edit == expected)
        #expect(try lab.disk.snapshot().keys.map { $0 } == [selected.reference.record])
        let restarted = lab.restart()
        let loaded = try await restarted.load(lab.x, path: path)
        #expect(loaded.draft?.edit == expected)
        try await restarted.store(edit(7), generation: loaded.generation)
        let attempt = try await restarted.beginSave(edit(7), destination: target, host: host,
                                                   sentHash: sent.sha256, generation: loaded.generation)
        let next = lab.restart()
        try await next.finishNotSent(attempt)
        let fresh = try await next.load(lab.x, path: path)
        try await next.discard(fresh.origin, revision: 7, generation: fresh.generation)
        #expect(try await lab.restart().load(lab.x, path: path).draft == nil)
    }
}

@Test func choiceFailuresAreRetryable() async throws {
    for failingWrite in [true, false] {
        let lab = try await Lab()
        let (store, _) = try await duplicate(lab, .publishing)
        let copies = try await store.copies(lab.x, path: path)
        let original = try lab.disk.snapshot()
        lab.disk.refuseWrite.withLock { $0 = failingWrite }
        lab.disk.refuseDelete.withLock { $0 = !failingWrite }
        await #expect(throws: DraftError.storage) { try await choose(store, lab.x, copies, 5) }
        if failingWrite { #expect(try lab.disk.snapshot() == original) }
        let fresh = lab.restart()
        let retry = try await fresh.copies(lab.x, path: path)
        #expect(Set(retry.map { $0.edit.revision }) == (failingWrite ? [1, 5] : [1, 6]))
        #expect(try await fresh.pending(lab.x).pending.count == 1)
        if !failingWrite {
            let stale = try #require(copies.compactMap(\.pending).first)
            await #expect(throws: DraftError.stale) {
                try await fresh.finishSave(stale, evidence: SaveEvidence(attempt: stale, result: .rejected))
            }
        }
        lab.disk.refuseWrite.withLock { $0 = false }
        lab.disk.refuseDelete.withLock { $0 = false }
        _ = try await choose(fresh, lab.x, retry, 1)
        #expect(try await fresh.load(lab.x, path: path).draft?.edit.text == text)
        #expect(try await fresh.pending(lab.x).pending.count == 1)
    }
}

@Test func staleChoices() async throws {
    for change in ["rewrite", "remove", "appear", "lock"] {
        let lab = try await Lab()
        let (store, _) = try await duplicate(lab)
        let copies = try await store.copies(lab.x, path: path)
        let id = try #require(copies.first { $0.edit.revision == 1 }?.reference.record)
        switch change {
        case "rewrite":
            // Same record, edit and revision, different authenticated bytes.
            let codec = Records(installation: lab.installation, keys: lab.keys.withLock { $0 })
            let raw = try #require(try lab.disk.snapshot()[id])
            let value = try #require(try codec.inspect(id, raw).payload)
            let changed = try codec.seal(value, identity: Identity(lab.x, path), id: id)
            try lab.disk.write(changed, id: id, new: false)
        case "remove": try lab.disk.remove(id)
        case "appear":
            let third = Memory()
            _ = try await lab.restart(third).put(lab.x, path, edit(8))
            let extra = try #require(try third.snapshot().first)
            try lab.disk.write(extra.value, id: extra.key, new: true)
        default: lab.keys.withLock { $0.index[1] = .unavailableNow }
        }
        let expected = try lab.disk.snapshot()
        await #expect(throws: DraftError.stale) { try await choose(store, lab.x, copies, 5) }
        await #expect(throws: DraftError.stale) {
            try await store.reconcile(lab.x, path: path, seen: copies.map(\.reference), using: independent())
        }
        #expect(try lab.disk.snapshot() == expected)
    }
}

@Test func publishingFollowsChoice() async throws {
    for keep: UInt64 in [1, 5] {
        for success in [true, false] {
            let lab = try await Lab()
            let (store, _) = try await duplicate(lab, .publishing)
            let old = try #require(try await store.pending(lab.x).pending.first)
            let copies = try await store.copies(lab.x, path: path)
            let selected = try #require(copies.first { $0.edit.revision == keep })
            _ = try await choose(store, lab.x, copies, keep)
            let restarted = lab.restart()
            let ref = try #require(try await restarted.pending(lab.x, destination: target).pending.first)
            #expect(ref != old)
            #expect(ref.id == old.id && ref.publishing && ref.revision == old.revision)
            #expect(ref.original == old.original && ref.destination == old.destination && ref.temporary == old.temporary)
            #expect(ref.base == old.base && ref.sentHash == old.sentHash && ref.host == old.host)
            await #expect(throws: DraftError.stale) {
                try await restarted.finishSave(old, evidence: SaveEvidence(attempt: old, result: .rejected))
            }
            let aliasGeneration = try await restarted.put(lab.x, alias)
            await #expect(throws: DraftError.pending) { try await restarted.reserve(aliasGeneration) }
            let version = Version(size: 24, seconds: 123, sha256: sent.sha256)
            let proof = SaveEvidence(attempt: ref, result: success ? .published(version) : .rejected)
            try await restarted.finishSave(ref, evidence: proof)
            let fresh = try await lab.restart().load(lab.x, path: path)
            #expect(fresh.draft?.edit == edit(6, selected.edit.text, over: success && keep == 1 ? version : selected.edit.base))
            #expect(fresh.draft?.pending == nil)
        }
    }
}

@Test func reservationsDoNotBecomePublications() async throws {
    let lab = try await Lab()
    let (store, g) = try await duplicate(lab, .reserved, .reserved)
    let copies = try await store.copies(lab.x, path: path)
    let refs = try await store.pending(lab.x).pending
    #expect(refs.count == 2)
    let chosen = try await choose(store, lab.x, copies, 5)
    #expect(chosen.draft?.pending == nil)
    #expect(try await lab.restart().pending(lab.x).pending.isEmpty)
    for ref in refs {
        await #expect(throws: DraftError.stale) { try await store.markPublishing(ref, generation: g) }
        await #expect(throws: DraftError.stale) { try await store.markPublishing(ref, generation: chosen.generation) }
    }
}

@Test func resolveExactAttemptBeforeChoice() async throws {
    for publishing in [true, false] {
        let lab = try await Lab()
        let (store, g) = try await duplicate(lab, publishing ? .publishing : .reserved, .publishing)
        let copies = try await store.copies(lab.x, path: path)
        let before = try lab.disk.snapshot()
        let ref = try #require(copies.first { $0.edit.revision == 1 }?.pending)
        if publishing {
            await #expect(throws: DraftError.pending) { try await choose(store, lab.x, copies, 5) }
            #expect(try lab.disk.snapshot() == before)
            try await store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .rejected))
        } else {
            try await store.finishNotSent(ref)
        }
        let remaining = try await store.pending(lab.x).pending
        #expect(remaining.map(\.destination) == [other])
        await #expect(throws: DraftError.stale) { try await choose(store, lab.x, copies, 5) }
        // Temporarily hide the older copy. Completing its attempt must not redirect g.
        let updated = try await store.copies(lab.x, path: path)
        let first = try #require(updated.first { $0.edit.revision == 1 })
        let bytes = try #require(try lab.disk.snapshot()[first.reference.record])
        try lab.disk.remove(first.reference.record)
        try await store.store(edit(6), generation: g)
        try lab.disk.write(bytes, id: first.reference.record, new: true)
        let latest = try await store.copies(lab.x, path: path)
        _ = try await choose(store, lab.x, latest, 1)
        #expect(try await store.pending(lab.x).pending.map(\.id) == remaining.map(\.id))
    }
}

@Test func threeCopiesAndContinuation() async throws {
    let lab = try await Lab()
    let (store, g) = try await duplicate(lab)
    let third = Memory()
    _ = try await lab.restart(third).put(lab.x, path, edit(17))
    let extra = try #require(try third.snapshot().first)
    try lab.disk.write(extra.value, id: extra.key, new: true)
    let copies = try await store.copies(lab.x, path: path)
    #expect(copies.count == 3)
    let result = try await choose(store, lab.x, copies, 5, text: "in memory")
    #expect(result.generation != g)
    #expect(try lab.disk.snapshot().count == 1)
    await #expect(throws: DraftError.stale) { try await store.store(edit(20), generation: g) }
    let restored = try await lab.restart().load(lab.x, path: path)
    #expect(restored.draft?.edit == edit(18, "in memory", over: sent))
    try await store.store(edit(19), generation: result.generation)
}

@Test func quarantineDuringChoice() async throws {
    let lab = try await Lab()
    let (store, _) = try await duplicate(lab)
    let copies = try await store.copies(lab.x, path: path)
    let id = try #require(copies.first?.reference.record)
    lab.disk.flip(id)
    let damaged = try lab.disk.snapshot()
    await #expect(throws: DraftError.damaged) { try await choose(store, lab.x, copies, 5) }
    #expect(try lab.disk.snapshot() == damaged)
    lab.disk.flip(id)
    _ = try await store.put(lab.y)
    _ = try await store.put(lab.x, other)
    let unknown = UUID()
    try lab.disk.write(Data([1, 2, 3]), id: unknown, new: true)
    let outside = try lab.disk.snapshot().filter { !damaged.keys.contains($0.key) }
    _ = try await choose(store, lab.x, copies, 5)
    for (record, bytes) in outside { #expect(try lab.disk.snapshot()[record] == bytes) }
}

#if os(Linux)
import Glibc

@Test func interruptedChoice() async throws {
    let lab = try await Lab()
    let env = ProcessInfo.processInfo.environment
    if let folder = env["DRAFT_CHOICE_ROOT"] {
        let installation = try #require(UUID(uuidString: env["DRAFT_INSTALLATION"] ?? ""))
        let epoch = try #require(UUID(uuidString: env["DRAFT_EPOCH"] ?? ""))
        let scope = Lab.scope(name, epoch: epoch)
        lab.rotate()
        let disk = try DraftFolder(URL(fileURLWithPath: folder)) { phase in
            if String(describing: phase) == env["DRAFT_STOP"] { _ = kill(getpid(), SIGKILL) }
        }
        let store = lab.restart(disk, installation: installation)
        let copies = try await store.copies(scope, path: path)
        if env["DRAFT_MEMORY"] == "1" {
            _ = try await store.reconcile(scope, path: path, seen: copies.map(\.reference), using: independent())
        } else {
            _ = try await choose(store, scope, copies, 5)
        }
        Issue.record("Missed interruption")
        return
    }

    for memory in [false, true] {
        for phase in WriteStep.allCases { try await interrupt(phase, memory: memory, env: env) }
    }
}

private func interrupt(_ phase: WriteStep, memory: Bool, env: [String: String]) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let local = try await Lab()
    let disk = try DraftFolder(root)
    _ = try await duplicate(local, .publishing, disk: disk)
    let before = try disk.snapshot()
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--testing-library", "swift-testing", "--filter", "interruptedChoice"]
    child.environment = ["DRAFT_MEMORY": memory ? "1" : "0", "DRAFT_CHOICE_ROOT": root.path, "DRAFT_EPOCH": local.x.persistentID.uuidString,
                         "DRAFT_INSTALLATION": local.installation.uuidString, "DRAFT_STOP": String(describing: phase),
                         "LD_LIBRARY_PATH": env["LD_LIBRARY_PATH"] ?? "", "TMPDIR": FileManager.default.temporaryDirectory.path]
    child.standardOutput = FileHandle.nullDevice
    try child.run()
    child.waitUntilExit()
    #expect(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL)
    if !phase.published { #expect(try disk.snapshot() == before) }
    let fresh = local.restart(try DraftFolder(root))
    let copies = try await fresh.copies(local.x, path: path)
    let texts: Set<String> = memory && phase.published ? [text, "new", "independent"] : [text, "new"]
    #expect(Set(copies.map { $0.edit.text }) == texts)
    let pending = try await fresh.pending(local.x).pending
    #expect(pending.count == 1)
    if phase.published {
        let ref = try #require(pending.first)
        try await fresh.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .rejected))
        #expect(try await fresh.pending(local.x).pending.isEmpty)
    }
    let current = try await fresh.copies(local.x, path: path)
    if memory {
        _ = try await fresh.reconcile(local.x, path: path, seen: current.map(\.reference), using: independent())
        let loaded = try await fresh.load(local.x, path: path)
        #expect(loaded.draft?.edit == independent(phase.published ? 22 : 21))
    } else {
        _ = try await choose(fresh, local.x, current, 1)
        #expect(try await fresh.load(local.x, path: path).draft?.edit.text == text)
    }
}
#endif

@Test func unrelatedPublicationPreservesConflict() async throws {
    for chooseFirst in [true, false] {
        let lab = try await Lab()
        let (store, _) = try await duplicate(lab, .none, .publishing)
        let remote = Version(size: 12, seconds: 42, sha256: sent.sha256)
        if chooseFirst { _ = try await choose(store, lab.x, store.copies(lab.x, path: path), 1) }
        let ref = try #require(try await store.pending(lab.x).pending.first)
        try await store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(remote)))
        if !chooseFirst {
            // One copy is a valid choice, so check that the conclusion kept both.
            let kept = try await store.copies(lab.x, path: path)
            #expect(Set(kept.map(\.edit.text)) == [text, "new"])
        }
        if !chooseFirst { _ = try await choose(store, lab.x, store.copies(lab.x, path: path), 1) }
        let loaded = try await lab.restart().load(lab.x, path: path)
        let stored = try #require(loaded.draft?.edit)
        #expect(stored.text == text)
        #expect(stored.base == base)
        #expect(stored.base.sha256 != remote.sha256)
    }
}

@Test func recoveredShadowStaysFinished() async throws {
    let lab = try await Lab()
    let (store, _) = try await duplicate(lab, .publishing)
    let copies = try await store.copies(lab.x, path: path)
    let original = try #require(copies.first { $0.pending != nil })
    lab.disk.refuseDelete.withLock { $0 = true }
    await #expect(throws: DraftError.storage) { try await choose(store, lab.x, copies, 5) }
    lab.disk.refuseDelete.withLock { $0 = false }
    lab.keys.withLock { $0.index[1] = .unavailableNow }
    let fresh = lab.restart()
    let ref = try #require(try await fresh.pending(lab.x).pending.first)
    let evidence = SaveEvidence(attempt: ref, result: .published(sent))
    lab.disk.refuseWrite.withLock { $0 = true }
    await #expect(throws: DraftError.storage) { try await fresh.finishSave(ref, evidence: evidence) }
    #expect(try await fresh.pending(lab.x).pending == [ref])
    lab.disk.refuseWrite.withLock { $0 = false }
    try await fresh.finishSave(ref, evidence: evidence)
    let chosen = try await fresh.load(lab.x, path: path)
    try await fresh.discard(chosen.origin, revision: 6, generation: chosen.generation)
    lab.keys.withLock { $0.index[1] = .available(Data(repeating: 8, count: 32)) }
    let restarted = lab.restart()
    #expect(try await restarted.pending(lab.x).pending.isEmpty)
    let unhidden = try await restarted.load(lab.x, path: path)
    #expect(unhidden.draft?.edit == original.edit)
    #expect(unhidden.draft?.pending == nil)
    #expect(unhidden.draft?.reference != original.reference)
    let g = try await restarted.put(lab.x, alias)
    _ = try await restarted.reserve(g)
}

private func independent(_ revision: UInt64 = 20) -> Edit {
    Edit(text: "independent", crlf: false, finalNewline: true,
         base: Version(size: 45, seconds: 213, sha256: Data(repeating: 6, count: 32)), revision: revision)
}

@Test func independentChoice() async throws {
    for revision: UInt64 in [2, 20, .max] {
        let lab = try await Lab()
        let (store, _) = try await duplicate(lab, .publishing, .reserved)
        let seen = try await store.copies(lab.x, path: path).map(\.reference)
        let memory = independent(revision)
        let before = try lab.disk.snapshot()
        if revision == .max {
            await #expect(throws: DraftError.invalid) {
                try await store.reconcile(lab.x, path: path, seen: seen, using: memory)
            }
            #expect(try lab.disk.snapshot() == before)
            continue
        }
        lab.disk.refuseWrite.withLock { $0 = true }
        await #expect(throws: DraftError.storage) { try await store.reconcile(lab.x, path: path, seen: seen, using: memory) }
        #expect(try lab.disk.snapshot() == before)
        lab.disk.refuseWrite.withLock { $0 = false }
        let result = try await store.reconcile(lab.x, path: path, seen: seen, using: memory)
        let expected = independent(max(revision, 5) + 1)
        #expect(result.draft?.edit == expected)
        let attempt = try #require(result.draft?.pending)
        #expect(attempt.base == base && attempt.sentHash == sent.sha256 && attempt.publishing)
        let reopened = lab.restart()
        try await reopened.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: .published(sent)))
        #expect(try await reopened.load(lab.x, path: path).draft?.edit == expected)
    }
}

@Test func independentChoiceRechecksCopies() async throws {
    let lab = try await Lab()
    let (store, _) = try await duplicate(lab, .publishing, .publishing)
    let seen = try await store.copies(lab.x, path: path).map(\.reference)
    let before = try lab.disk.snapshot()
    await #expect(throws: DraftError.pending) { try await store.reconcile(lab.x, path: path, seen: seen, using: independent()) }
    try #require(try lab.disk.snapshot() == before)
    let item = try #require(seen.first)
    lab.disk.flip(item.record)
    let damaged = try lab.disk.snapshot()
    await #expect(throws: DraftError.damaged) { try await store.reconcile(lab.x, path: path, seen: seen, using: independent()) }
    #expect(try lab.disk.snapshot() == damaged)
    lab.disk.flip(item.record)
    let pending = try #require(try await store.pending(lab.x).pending.first)
    try await store.finishSave(pending, evidence: SaveEvidence(attempt: pending, result: .rejected))
    let changed = try lab.disk.snapshot()
    await #expect(throws: DraftError.stale) { try await store.reconcile(lab.x, path: path, seen: seen, using: independent()) }
    #expect(try lab.disk.snapshot() == changed)
}

@Test func publicationProofBeforeClearingShadows() async throws {
    let lab = try await Lab()
    let (store, _) = try await duplicate(lab, .publishing)
    let copies = try await store.copies(lab.x, path: path)
    let shadow = try #require(copies.first { $0.pending != nil })
    lab.disk.refuseDelete.withLock { $0 = true }
    await #expect(throws: DraftError.storage) { try await choose(store, lab.x, copies, 5) }
    lab.disk.refuseDelete.withLock { $0 = false }
    let ref = try #require(try await store.pending(lab.x).pending.first)
    let before = try lab.disk.snapshot()
    await #expect(throws: DraftError.stale) {
        try await store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(base)))
    }
    #expect(try lab.disk.snapshot() == before)
    lab.disk.blockedRecord.withLock { $0 = shadow.reference.record }
    let proof = SaveEvidence(attempt: ref, result: .published(sent))
    await #expect(throws: DraftError.storage) { try await store.finishSave(ref, evidence: proof) }
    #expect(try lab.disk.snapshot() == before)
    #expect(try await lab.restart().pending(lab.x).pending == [ref])
    lab.disk.blockedRecord.withLock { $0 = nil }
    try await store.finishSave(ref, evidence: proof)
    #expect(try await lab.restart().pending(lab.x).pending.isEmpty)
}

@Test func markCannotUseAnotherOpening() async throws {
    let lab = try await Lab()
    let (store, g) = try await duplicate(lab, .reserved)
    let copies = try await store.copies(lab.x, path: path)
    let reserved = try #require(copies.compactMap(\.pending).first)
    let second = try #require(copies.first { $0.pending == nil })
    try lab.disk.remove(second.reference.record)
    let before = try lab.disk.snapshot()
    await #expect(throws: DraftError.stale) { try await store.markPublishing(reserved, generation: g) }
    #expect(try lab.disk.snapshot() == before)
}

@Test func combineReservationAndPublication() async throws {
    for keep: UInt64 in [1, 5] {
        let lab = try await Lab()
        let (store, _) = try await duplicate(lab, .reserved, .publishing)
        let copies = try await store.copies(lab.x, path: path)
        let marked = try #require(copies.first { $0.edit.revision == 5 }?.pending)
        let result = try await choose(store, lab.x, copies, keep)
        #expect(result.draft?.pending?.id == marked.id)
        #expect(try await lab.restart().pending(lab.x).pending.map(\.id) == [marked.id])
    }
}

@Test func independentChoiceWithOneCopy() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    _ = try await makeCopy(store, lab.x, edit(), .publishing)
    let seen = try await store.copies(lab.x, path: path).map(\.reference)
    let opening = try await store.reconcile(lab.x, path: path, seen: seen, using: independent())
    let ref = try #require(opening.draft?.pending)
    try await store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(sent)))
    #expect(try await lab.restart().load(lab.x, path: path).draft?.edit == independent(21))
}

private func interruptedTransfer(_ lab: Lab) async throws -> DraftStore {
    let (store, _) = try await duplicate(lab, .publishing)
    let copies = try await store.copies(lab.x, path: path)
    lab.disk.refuseDelete.withLock { $0 = true }
    await #expect(throws: DraftError.storage) { try await choose(store, lab.x, copies, 5) }
    lab.disk.refuseDelete.withLock { $0 = false }
    return lab.restart()
}

@Test func repeatedTransferKeepsOrigin() async throws {
    let lab = try await Lab()
    let store = try await interruptedTransfer(lab)
    _ = try await choose(store, lab.x, store.copies(lab.x, path: path), 6)
    let ref = try #require(try await store.pending(lab.x).pending.first)
    let published = Version(size: 12, seconds: 42, sha256: sent.sha256)
    try await store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(published)))
    #expect(try await store.load(lab.x, path: path).draft?.edit.base == sent)
}

@Test func previousChoiceCoversAllShadows() async throws {
    let lab = try await Lab()
    let store = try await interruptedTransfer(lab)
    let current = try await Lab.scope(name)
    let chosen = try #require(try await store.copies(lab.x, path: path).first { $0.edit.revision == 6 })
    let ref = try #require(chosen.pending)
    let proof = PreviousVerification(copy: chosen.reference, visitor: MachineStanding(current), path: path, destination: target,
                                     attempt: ref.id, outcome: .verified)
    try await store.finishPrevious(proof, choice: RecordedChoice(verification: proof))
    #expect(try await !store.isBlocked(current, path: path, destination: target))
    #expect(try await store.pending(lab.x).pending.map(\.id) == [ref.id])

    // In the Machine and epoch it was sent from, no copy of the attempt stays in the way either.
    let same = try await Lab()
    let again = try await interruptedTransfer(same)
    var own = MachineStanding(same.x)
    own.isDisputed = true
    let shown = try #require(try await again.blocking(own, path: path, destination: target).first)
    let decided = PreviousVerification(copy: shown.reference, visitor: own, path: path, destination: target,
                                       attempt: shown.attempt, outcome: .verified)
    try await again.finishPrevious(decided, choice: RecordedChoice(verification: decided))
    #expect(try await again.blocking(own, path: path, destination: target).isEmpty)
    #expect(try await again.copies(same.x, path: path).map(\.pending?.id) == [nil, nil])
}

@Test func publishedShadowKeepsItsOwnBase() async throws {
    let lab = try await Lab()
    let store = try await interruptedTransfer(lab)
    let ref = try #require(try await store.pending(lab.x).pending.first)
    let published = Version(size: 12, seconds: 42, sha256: sent.sha256)
    try await store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(published)))
    let copies = try await store.copies(lab.x, path: path)
    #expect(copies.first { $0.edit.revision == 1 }?.edit.base == published)
    #expect(copies.first { $0.edit.revision == 6 }?.edit.base == sent)
}

@Test func tamperedReceiptIsIsolated() async throws {
    let lab = try await Lab()
    let store = try await interruptedTransfer(lab)
    lab.keys.withLock { $0.index[1] = .unavailableNow }
    let ref = try #require(try await store.pending(lab.x).pending.first)
    try await store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(sent)))
    let marker = try #require(try lab.disk.snapshot().first { $0.value.first == 123 })
    var json = try #require(try JSONSerialization.jsonObject(with: marker.value) as? [String: Any])
    json["tag"] = Data(repeating: 0, count: 32).base64EncodedString()
    try lab.disk.write(JSONSerialization.data(withJSONObject: json), id: marker.key, new: false)
    lab.keys.withLock { $0.index[1] = .available(Data(repeating: 8, count: 32)) }
    #expect(try await store.pending(lab.y).pending.isEmpty)
    #expect(try await store.pending(lab.x).pending.map(\.id) == [ref.id])
    #expect(try await store.unreadableCopies().map(\.reason) == [.damaged])
    let grant = try await store.requestDiscard { $0.map(\.id) == [marker.key] }
    try await store.discardUnreadable(grant)
    #expect(try await store.pending(lab.x).pending.count == 1)
}

@Test func stableChoiceOrder() async throws {
    let lab = try await Lab()
    let (store, _) = try await duplicate(lab)
    let ids = try lab.disk.snapshot().keys.sorted { $0.uuidString < $1.uuidString }
    for _ in 0..<4 {
        #expect(try await store.copies(lab.x, path: path).map(\.reference.record) == ids)
        #expect(try await store.savedDrafts(current: [:]).map(\.reference.record) == ids)
    }
}
