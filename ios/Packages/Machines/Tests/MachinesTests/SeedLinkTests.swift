import Foundation
@testable import Machines
import Synchronization
import Testing

private let short = MachineID("first")!
private let homonym = MachineID("first.other.ts.net")!

@Suite struct SeedLinkTests {
    private func confirm(_ seed: MachineID, in store: TrustStore) async throws {
        _ = try await store.ticket(seed)
        try await store.confirmSeed(store.requestSeedConfirmation(store.open(seed), key: a) { _ in true })
    }

    @Test func onlyAnotherConfirmedSeedWithTheSameKeyLinks() async throws {
        let site = Site(), store = site.store()
        _ = try await store.ticket(short)
        // What a Seed says about itself.
        try await store.commit("{\"Self\":{\"DNSName\":\"\(first.name).\",\"sshHostKeys\":[\"\(a.algorithm) \(Data(a.bytes).base64EncodedString())\"]}}", from: short)
        try await store.commit(answer([(first.name, nil, [a])]), from: short)
        #expect(try await store.snapshot().links.isEmpty)
        // A Seed that nobody confirmed.
        try await store.commit(answer([(first.name, nil, [a])]), from: other)
        #expect(try await store.snapshot().links.isEmpty)
        try await confirm(other, in: store)
        // Another key, another name and two of the same name.
        try await store.commit(answer([(homonym.name, nil, [b])]), from: other)
        try await store.commit(answer([(mac.name, nil, [a])]), from: other)
        try await store.commit(answer([(first.name, nil, [a]), (homonym.name, nil, [a])]), from: other)
        #expect(try await store.snapshot().links.isEmpty)
        try await store.commit(answer([(first.name, nil, [a])]), from: other)
        #expect(try await store.snapshot().links == [short: first])
        #expect(try await site.store().snapshot().links == [short: first])
        #expect(try await store.origin(of: a, for: store.open(short))?.publishedBy == other)
    }

    @Test func linkedSeedIsBlockedAndReleasedByTheOther() async throws {
        let site = Site(), store = site.store()
        _ = try await store.ticket(short)
        try await confirm(other, in: store)
        try await store.commit(answer([(first.name, nil, [a])]), from: other)
        try await store.commit(answer([(first.name, nil, [b])]), from: other)
        await #expect(throws: TrustError.blocked) { try await store.ticket(short) }
        // The linked Seed cannot release itself through its full name.
        try await store.commit(answer([(first.name, nil, [a, c])]), from: other)
        _ = try await store.ticket(short, c)
        try await store.commit(answer([(first.name, nil, [b, c])]), from: short, key: c)
        await #expect(throws: TrustError.mismatch(b.display)) { try await store.check(first, b) }
    }

    /// The search began, and the link changed before the Seed showed its key.
    @Test(arguments: [false, true]) func linkEndsASearchThatHasNoKeyYet(_ asking: Bool) async throws {
        let site = Site(), store = site.store()
        _ = try await store.ticket(short)
        try await confirm(other, in: store)
        if asking {
            // Its key was removed on purpose, so this Seed waits for a touch.
            try await store.commit(answer([]), from: other)
            try await store.remove(store.removal(of: desk)) { _, _ in }
        }
        let late = try await store.open(asking ? desk : mac)
        @Sendable func link() async throws { try await store.commit(answer([(first.name, nil, [a])]), from: other) }
        if !asking { try await link() }
        // Whom each key belongs to right before the answer.
        let pins = try await Mutex(store.snapshot().pins)
        await #expect(throws: TrustError.stale) {
            try await store.verifySeed(late, key: a) { _ in
                try? await link()
                if let now = try? await store.snapshot().pins { pins.withLock { $0 = now } }
                return true
            }
        }
        #expect(try await store.snapshot().links == [short: first])
        // The person compared this very key, so the Seed of the question keeps it, and no other Machine
        // gains it. The search that had already ended, without a question, keeps none.
        var kept = pins.withLock { $0 }
        #expect(kept[asking ? desk : mac] == nil)
        if asking { kept[desk] = [a: TrustOrigin(touched: true, confirmedSeed: true)] }
        #expect(try await store.snapshot().pins == kept)
        _ = try await store.ticket(asking ? desk : mac)
    }

    @Test func linkEndsTheSearchInProgress() async throws {
        let site = Site(), stores = site.stores(), store = stores.trust
        _ = try await store.ticket(short)
        try await confirm(other, in: store)
        // The key b does not link, a does, and the second time there is nothing new.
        for (keys, changes) in [([b], false), ([a, b], true), ([a, b], false)] {
            let before = stores.cache.revision
            let asked = try await store.ticket(other)
            let late = try await store.ticket(mac)
            let answered = try await DiscoveryCandidate(answer([(desk.name, nil, [a])]), from: mac, ticket: late)
            try await store.commit(DiscoveryCandidate(answer([(first.name, nil, keys)]), from: other, ticket: asked), ticket: asked)
            #expect((stores.cache.revision != before) == changes)
            if changes {
                await #expect(throws: TrustError.stale) { try await store.commit(answered, ticket: late) }
            } else { try await store.commit(answered, ticket: late) }
        }
    }
}
