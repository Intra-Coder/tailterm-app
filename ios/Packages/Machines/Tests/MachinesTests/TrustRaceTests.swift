import Foundation
import Machines
import Synchronization
import Testing

private actor Touch {
    private let ready = AsyncStream<Void>.makeStream()
    private var decision: CheckedContinuation<Bool, Never>?

    func ask() async -> Bool {
        await withCheckedContinuation {
            decision = $0
            ready.continuation.yield()
        }
    }

    func wait() async { for await _ in ready.stream { return } }
    func answer(_ yes: Bool = true) { decision?.resume(returning: yes); decision = nil }
}

struct TrustRaceTests {
    @Test func firstSeedIsSeparateFromManualAndRefusalStopsDiscovery() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.acceptIfUnpinned(a, for: store.open(first)) { _ in true }
        let restarted = TrustStore(storage: memory)
        let ownerScene = UUID()
        let gate = Touch()
        let owner = Task {
            try await restarted.verifySeed(restarted.open(first, ownerScene), key: a) { prompt in
                #expect(prompt.machine == first && prompt.key == a.display)
                return await gate.ask()
            }
        }
        await gate.wait()
        await #expect(throws: TrustError.waitingForDecision) { try await restarted.ticket(other) }
        #expect(await restarted.pendingSeed?.machine == first)
        #expect(await restarted.pendingSeed?.scene == ownerScene)
        await gate.answer(false)
        await #expect(throws: TrustError.declined) { try await owner.value }
        #expect(await restarted.pendingSeed == nil)
        await #expect(throws: TrustError.retryRequired) { try await restarted.ticket(other) }
        _ = try await restarted.verifySeed(restarted.open(other), key: b, retry: true) { _ in true }
        let again = TrustStore(storage: memory)
        _ = try await again.verifySeed(again.open(other), key: b) { _ in false }
        await #expect(throws: TrustError.mismatch(a.display)) { try await again.ticket(other, a) }
        _ = try await again.ticket(first)
        #expect(try await again.snapshot().pins[first]?[a]?.established == false)
    }

    /// The login ends during the last look at the record, right before the question.
    @Test func anEndDuringTheLastReadAsksNobody() async throws {
        let reads = Mutex(0), last = Mutex(0), ended = Mutex(false), asked = Mutex(0)
        for counting in [true, false] {
            let memory = TrustMemory(), store = TrustStore(storage: memory)
            let attempt = try await store.open(first)
            reads.withLock { $0 = 0 }
            memory.reading.withLock { $0 = {
                let count = reads.withLock { $0 += 1; return $0 }
                if !counting, count == last.withLock({ $0 }) { ended.withLock { $0 = true } }
            } }
            let refused = await #expect(throws: TrustError.self) {
                try await store.verifySeed(attempt, key: a, unless: { ended.withLock { $0 } }) { _ in
                    if counting { last.withLock { $0 = reads.withLock { $0 } } } else { asked.withLock { $0 += 1 } }
                    return false
                }
            }
            #expect(refused == (counting ? .declined : .cancelled))
            guard !counting else { continue }
            #expect(ended.withLock { $0 } && asked.withLock { $0 } == 0)
            // Nobody refused, so the next one asks without a new request.
            _ = try await store.verifySeed(attempt, key: a) { _ in true }
        }
    }

    @Test func automaticSeedsCannotPromoteEachOtherOrThemselves() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a]])
        try await store.publish([other: [a, b], mac: [a]], from: other)
        try await store.publish([other: [a]], from: mac)
        try await store.publish([:], from: other)
        let again = TrustStore(storage: memory)
        try await again.publish([desk: [b]], from: other)
        let result = try await again.snapshot()
        #expect(result.pins[other]?.count == 1)
        #expect(result.pins[other]?[a]?.established == false)
        #expect(result.pins[mac]?[a]?.established == false)
        #expect(result.alerts[desk] == .conflict(other))
        await #expect(throws: TrustError.blocked) { try await again.check(desk, a) }
        await #expect(throws: TrustError.refreshRequired) {
            try await again.requestReplacement(again.open(desk)) { _ in true }
        }
        let old = try await again.ticket(other)
        try await again.publish([other: [a], desk: [a]])
        #expect(try await again.snapshot().pins[other]?[a]?.established == true)
        let answer = try await DiscoveryCandidate(emptyAnswer, from: other, ticket: old)
        await #expect(throws: TrustError.stale) { try await again.commit(answer, ticket: old) }
        try await again.check(desk, a)
    }

    @Test func onlyNewTicketAfterSeedPromotionCanReplaceReinstalledSeed() async throws {
        let store = TrustStore(storage: TrustMemory())
        _ = try await store.ticket()
        await #expect(throws: TrustError.mismatch(b.display)) { try await store.ticket(first, b) }
        let old = try await store.ticket(other)
        let consent = try await store.requestSeedConfirmation(store.open(other), key: a) { _ in true }
        try await store.confirmSeed(consent)
        await #expect(throws: TrustError.stale) { try await store.confirmSeed(consent) }
        let answer = try await DiscoveryCandidate(status([first: [b]]), from: other, ticket: old)
        await #expect(throws: TrustError.stale) { try await store.commit(answer, ticket: old) }
        try await store.publish([first: [b]], from: other)
        let replacement = try await store.requestReplacement(store.open(first)) { _ in true }
        try await store.replaceIdentity(replacement)
        _ = try await store.ticket(first, b)
    }

    @Test(arguments: [false, true])
    func differentKeysOnlyFirstWins(reverse: Bool) async throws {
        let store = TrustStore(storage: TrustMemory())
        let gate = Touch()
        let winner = reverse ? a : b
        let loser = reverse ? b : a
        let delayed = Task {
            try await store.acceptIfUnpinned(loser, for: store.open(desk)) { _ in await gate.ask() }
        }
        await gate.wait()
        try await store.acceptIfUnpinned(winner, for: store.open(desk)) { _ in true }
        await gate.answer()
        await #expect(throws: TrustError.mismatch(loser.display)) { try await delayed.value }
        try await store.check(desk, winner)
    }

    @Test(arguments: [false, true])
    func sameKeySharesOneQuestionAndWaitIsCancellable(cancel: Bool) async throws {
        let store = TrustStore(storage: TrustMemory())
        let gate = Touch()
        let joined = AsyncStream<Void>.makeStream()
        let owner = Task {
            try await store.acceptIfUnpinned(a, for: store.open(desk)) { _ in await gate.ask() }
        }
        await gate.wait()
        let waiter = Task {
            try await store.acceptIfUnpinned(a, for: store.open(desk), waiting: { _ in joined.continuation.yield() }) {
                _ in Issue.record("duplicate question"); joined.continuation.yield(); return false
            }
        }
        for await _ in joined.stream { break }
        if cancel {
            waiter.cancel()
            await #expect(throws: TrustError.cancelled) { try await waiter.value }
            #expect(await store.state() == .absent)
        }
        await gate.answer()
        try await owner.value
        if !cancel { try await waiter.value }
    }

    @Test(arguments: ["publication", "removal", "reset", "scene", "cancel"])
    func suspendedTouchRechecksLiveState(_ event: String) async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        let gate = Touch()
        let scene = UUID()
        let attempt = try await store.open(desk, scene)
        let delayed = Task { try await store.acceptIfUnpinned(a, for: attempt) { _ in await gate.ask() } }
        await gate.wait()
        switch event {
        case "publication": try await store.publish([desk: [b]])
        case "removal": try await store.invalidateForRemoval(attempt)
        case "reset":
            _ = try await store.ticket()
            memory.fault = .authentication
            try await store.reset(store.requestReset(scene: UUID()) { _ in true })
        case "scene": await store.close(scene: scene)
        default: delayed.cancel()
        }
        let writes = memory.writes
        await gate.answer()
        let expected: TrustError = event == "publication" ? .mismatch(a.display) : event == "cancel" ? .cancelled : .stale
        await #expect(throws: expected) { try await delayed.value }
        #expect(memory.writes == writes)
    }

    @Test func failedManualWriteAsksAgain() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) {
            try await store.acceptIfUnpinned(a, for: store.open(desk)) { _ in true }
        }
        memory.failWrites = false
        await #expect(throws: TrustError.declined) { try await store.check(desk, a) }
    }
}

extension TrustRaceTests {
    @Test(arguments: ["close", "remove", "cancel"])
    func discardedQuestionReleasesOtherWindow(_ reason: String) async throws {
        let store = TrustStore(storage: TrustMemory())
        let ownerScene = UUID()
        let attempt = try await store.open(desk, ownerScene)
        let gate = Touch()
        let joined = AsyncStream<UUID>.makeStream()
        let finished = AsyncStream<TrustError>.makeStream()
        let owner = Task { try await store.acceptIfUnpinned(a, for: attempt) { _ in await gate.ask() } }
        await gate.wait()
        let waiter = Task {
            let second = try await store.open(desk)
            do throws(TrustError) {
                try await store.acceptIfUnpinned(a, for: second, waiting: { joined.continuation.yield($0) }) {
                    _ in Issue.record("duplicate question"); return false
                }
            } catch { finished.continuation.yield(error) }
        }
        #expect(await firstWithinDeadline(joined.stream) == ownerScene)
        switch reason {
        case "close": await store.close(scene: ownerScene)
        case "remove": try await store.invalidateForRemoval(attempt)
        default: owner.cancel()
        }
        await gate.answer()
        _ = await owner.result
        #expect(await firstWithinDeadline(finished.stream) == .stale)
        waiter.cancel()
    }
}
