import Foundation
import Machines
import Testing

struct TrustConsentTests {
    @Test(arguments: ["restart", "expiry", "scene", "removal", "publication", "failure", "sourceKey"])
    func consentBoundToExactPublication(_ event: String) async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a], other: [a]])
        try await store.publish([desk: [b]], from: other)
        let scene = UUID()
        let attempt = try await store.open(desk, scene)
        let consent = try await store.requestReplacement(attempt) { _ in true }
        var consumer = store
        switch event {
        case "restart": consumer = TrustStore(storage: memory)
        case "expiry": memory.advance()
        case "scene": await store.close(scene: scene)
        case "removal": try await store.invalidateForRemoval(attempt)
        case "publication": try await store.publish([desk: [b, c]], from: other)
        case "sourceKey": try await store.publish([other: [c]])
        default: memory.failWrites = true
        }
        let writes = memory.writes
        await #expect(throws: event == "failure" ? TrustError.writeFailed : .stale) {
            try await consumer.replaceIdentity(consent)
        }
        memory.failWrites = false
        await #expect(throws: TrustError.stale) { try await consumer.replaceIdentity(consent) }
        #expect(memory.writes == writes)
    }

    @Test func restartRequiresFreshPublicationAndChangingItDuringQuestionRefuses() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a]])
        try await store.publish([desk: [b]])
        let restarted = TrustStore(storage: memory)
        #expect(try await restarted.snapshot().alerts[desk] == .replacement(first))
        let attempt = try await restarted.open(desk)
        await #expect(throws: TrustError.refreshRequired) {
            try await restarted.requestReplacement(attempt) { _ in Issue.record("cache prompted"); return true }
        }
        try await restarted.publish([desk: [b]])
        await #expect(throws: TrustError.declined) { try await restarted.requestReplacement(attempt) { _ in false } }
        await #expect(throws: TrustError.stale) {
            try await restarted.requestReplacement(attempt) { _ in
                try? await restarted.publish([desk: [c]])
                return true
            }
        }
        await #expect(throws: TrustError.blocked) { try await restarted.check(desk, c) }
    }

    @Test(arguments: ["failure", "change", "closed", "restart", "expired"])
    func automaticConsentCannotBeTransferred(_ event: String) async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        try await store.publish([desk: [a, b]], from: other)
        let scene = UUID()
        let attempt = try await store.open(desk, scene)
        let seed = try await store.requestSeedConfirmation(store.open(other, scene), key: a) { _ in true }
        let identity = try await store.requestIdentityConfirmation(attempt, key: a) { _ in true }
        var consumer = store
        switch event {
        case "change": try await store.publish([desk: [a, c], other: [a, c]])
        case "closed": await store.close(scene: scene)
        case "restart": consumer = TrustStore(storage: memory)
        case "expired": memory.advance()
        default: memory.failWrites = true
        }
        let writes = memory.writes
        let expected = event == "failure" ? TrustError.writeFailed : .stale
        await #expect(throws: expected) { try await consumer.confirmIdentity(identity) }
        await #expect(throws: expected) { try await consumer.confirmSeed(seed) }
        memory.failWrites = false
        await #expect(throws: TrustError.stale) { try await consumer.confirmIdentity(identity) }
        await #expect(throws: TrustError.stale) { try await consumer.confirmSeed(seed) }
        #expect(memory.writes == writes)
    }
}

extension TrustConsentTests {
    @Test func identityChangeDuringTouchCannotPromoteNewSet() async throws {
        let store = TrustStore(storage: TrustMemory())
        _ = try await store.ticket()
        try await store.publish([desk: [a, b]], from: other)
        let attempt = try await store.open(desk)
        await #expect(throws: TrustError.stale) {
            try await store.requestIdentityConfirmation(attempt, key: a) { _ in
                try? await store.publish([desk: [a, c]])
                return true
            }
        }
        #expect(try await store.origin(of: a, for: attempt)?.touched == false)
        #expect(try await store.origin(of: c, for: attempt)?.allowsRemoteScreen == true)
        await #expect(throws: TrustError.mismatch(b.display)) { try await store.check(desk, b) }
    }

    @Test func sourceOrAttemptInvalidatedBetweenQuestionAndTouch() async throws {
        let store = TrustStore(storage: TrustMemory())
        _ = try await store.ticket()
        _ = try await store.ticket(other)
        let attempt = try await store.open(other)
        await #expect(throws: TrustError.stale) {
            try await store.requestSeedConfirmation(attempt, key: a) { _ in
                try? await store.invalidateForRemoval(attempt)
                return true
            }
        }
        let after = try await store.open(other)
        #expect(after.epoch != attempt.epoch)
        #expect(try await store.origin(of: a, for: after)?.established == false)
    }

    @Test func resetNeedsTheSameLiveDecision() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        memory.fault = .lostKey
        let scene = UUID()
        let consent = try await store.requestReset(scene: scene) { _ in true }
        await store.close(scene: scene)
        await #expect(throws: TrustError.stale) { try await store.reset(consent) }
        let second = try await store.requestReset(scene: UUID()) { _ in true }
        memory.fault = nil
        await #expect(throws: TrustError.stale) { try await store.reset(second) }
        memory.fault = .lostKey
        await #expect(throws: TrustError.stale) { try await store.reset(second) }
        let approved = try await store.requestReset(scene: UUID()) { _ in true }
        try await store.reset(approved)
        await #expect(throws: TrustError.stale) { try await store.reset(approved) }
        await #expect(throws: TrustError.declined) {
            try await store.verifySeed(store.open(first), key: a) { _ in false }
        }
    }
}
