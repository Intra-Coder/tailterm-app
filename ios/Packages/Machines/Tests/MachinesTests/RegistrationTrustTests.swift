import Foundation
import Machines
import Testing

struct RegistrationTrustTests {
    @Test func savedAutomaticConflictStillOffersIndependentConfirmation() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a]])
        _ = try await store.ticket(other)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([desk: [b]], from: other) }
        memory.failWrites = false
        try await store.publish([desk: [b]], from: other)

        let attempt = try await store.open(desk)
        #expect(try await store.snapshot().alerts[desk] == .conflict(other))
        await #expect(throws: TrustError.refreshRequired) { try await store.ticket(desk, a) }
        #expect(try await store.canRecoverSeed(attempt, key: a) == other)
        #expect(try await store.canRecoverSeed(attempt, key: b) == nil)
        let consent = try await store.requestSeedConfirmation(attempt, key: a) { $0.key == a.display }
        try await store.confirmSeed(consent)
        _ = try await store.ticket(desk, a)
    }

    @Test func unreadablePublicationSupersedesFailedAutomaticConflict() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a]])
        _ = try await store.ticket(other)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([desk: [b]], from: other) }
        memory.failWrites = false
        let attempt = try await store.open(desk)
        #expect(try await store.canRecoverSeed(attempt, key: a) == other)
        let earlier = try await store.requestSeedConfirmation(attempt, key: a) { _ in true }
        try await store.publish([:], bad: [desk])
        await #expect(throws: TrustError.stale) { try await store.confirmSeed(earlier) }
        #expect(try await store.canRecoverSeed(attempt, key: a) == nil)
        await #expect(throws: TrustError.stale) {
            let consent = try await store.requestSeedConfirmation(attempt, key: a) { _ in
                Issue.record("offered confirmation against an established warning")
                return true
            }
            try await store.confirmSeed(consent)
        }
        #expect(try await store.snapshot().alerts[desk] == .unreadable(first))
        await #expect(throws: TrustError.blocked) { try await store.check(desk, a) }
        try await store.publish([desk: [a, c]])
        try await store.check(desk, c)
    }

    @Test func removingEpochAloneCannotReleaseFailedRotation() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a, b]])
        let old = try await store.open(desk)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([desk: [b, c]]) }
        memory.failWrites = false
        try await store.invalidateForRemoval(old)
        #expect(try await store.open(desk).epoch != old.epoch)
        #expect(try await store.snapshot().needsRefresh.contains(desk))
        await #expect(throws: TrustError.blocked) { try await store.check(desk, a) }
        await #expect(throws: TrustError.refreshRequired) { try await store.ticket(desk, a) }
        try await store.publish([desk: [b, c]])
        await #expect(throws: TrustError.mismatch(a.display)) { try await store.check(desk, a) }
        try await store.check(desk, c)
    }

    @Test func failedNewerWriteRejectsOlderTicket() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a, b]])
        let old = try await store.ticket()
        let answer = try await DiscoveryCandidate(status([desk: [a, b]]), from: first, ticket: old)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([desk: [b, c]]) }
        memory.failWrites = false
        await #expect(throws: TrustError.stale) { try await store.commit(answer, ticket: old) }
        await #expect(throws: TrustError.blocked) { try await store.check(desk, a) }
    }

    @Test func blockedSourceCannotSpendPendingReplacement() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        _ = try await store.ticket(other)
        try await store.publish([desk: [a]])
        try await store.publish([desk: [b]])
        let consent = try await store.requestReplacement(store.open(desk)) { _ in true }
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([first: [c]], from: other) }
        memory.failWrites = false
        let before = try await store.snapshot()
        #expect(before.needsRefresh.contains(first))
        await #expect(throws: TrustError.stale) { try await store.replaceIdentity(consent) }
        #expect(try await store.snapshot() == before)
    }

    @Test func automaticAnswerCannotReplaceUnreadableWarning() async throws {
        let store = TrustStore(storage: TrustMemory())
        try await store.publish([desk: [a]])
        try await store.publish([:], bad: [desk])
        try await store.publish([desk: [c]], from: other)
        #expect(try await store.snapshot().alerts[desk] == .unreadable(first))
        await #expect(throws: TrustError.blocked) { try await store.check(desk, a) }
    }

    @Test(arguments: [true, false])
    func duplicateEpochOrUnnormalizedNameIsRejected(duplicate: Bool) async throws {
        let bytes = Memory<Data>()
        let epoch = UUID()
        let entries = duplicate ? ["desk": epoch, "mac": epoch] : ["DESK": epoch]
        let original = try JSONEncoder().encode(entries)
        try bytes.save(original)
        let store = TrustStore(storage: TrustMemory(), registrations: MachineRegistrations(store: bytes))
        await #expect(throws: TrustError.corrupt) { try await store.open(desk) }
        #expect(try bytes.load() == original)
    }
}

extension RegistrationTrustTests {
    @Test(arguments: [true, false])
    func recoveryIsPublicOnlyForSavedKeyAfterAutomaticConflict(automatic: Bool) async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a]])
        _ = try await store.ticket(other)
        let attempt = try await store.open(desk)
        #expect(try await store.canRecoverSeed(attempt, key: a) == nil)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) {
            try await store.publish([desk: [b]], from: automatic ? other : first)
        }
        memory.failWrites = false
        let writes = memory.writes
        #expect(try await store.canRecoverSeed(attempt, key: a) == (automatic ? other : nil))
        #expect(try await store.canRecoverSeed(attempt, key: b) == nil)
        #expect(memory.writes == writes)
        await #expect(throws: TrustError.refreshRequired) { try await store.ticket(desk, a) }
        if automatic {
            let consent = try await store.requestSeedConfirmation(attempt, key: a) { $0.key == a.display }
            try await store.confirmSeed(consent)
            #expect(try await store.canRecoverSeed(attempt, key: a) == nil)
            try await store.check(desk, a)
        } else {
            await #expect(throws: TrustError.stale) {
                try await store.requestSeedConfirmation(attempt, key: a) { _ in true }
            }
        }
        await store.close(scene: attempt.scene)
        await #expect(throws: TrustError.stale) { try await store.canRecoverSeed(attempt, key: a) }
    }
}
