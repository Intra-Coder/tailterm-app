import Foundation
@testable import Machines
import Synchronization
import Testing

private final class Heard: Sendable {
    let events = Mutex<[String]>([])
    /// Reads until a removal of `mac`, which the test makes last.
    func listen(_ stream: AsyncStream<TrustEvent>) async -> [String] {
        for await event in stream {
            switch event {
            case .reset: events.withLock { $0.append("reset") }
            case .removed(let id):
                if id == mac { return events.withLock { $0 } }
                events.withLock { $0.append("removed \(id.label)") }
            case .replaced(let id, let keys): events.withLock { $0.append("replaced \(id.label) \(keys == [c])") }
            }
        }
        return []
    }
}

@Suite struct TrustEventTests {
    @Test func onlyTheOwnersDecisionsAreEventsAndOnlyOnceTheyTookEffect() async throws {
        let memory = TrustMemory(), store = TrustStore(storage: memory)
        let stream = await store.events()
        // Accepting, publishing and a publication that nobody confirmed are not events.
        try await store.acceptIfUnpinned(b, for: store.open(desk)) { _ in true }
        try await store.publish([desk: [b]])
        try await store.publish([desk: [c]])
        var consent = try await store.requestReplacement(store.open(desk)) { _ in true }
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.replaceIdentity(consent) }
        memory.failWrites = false
        try await store.publish([desk: [c]])
        consent = try await store.requestReplacement(store.open(desk)) { _ in true }
        try await store.replaceIdentity(consent)
        try await store.invalidateForRemoval(store.open(desk))
        let stale = try await store.open(other)
        // Damage alone is not an event, its reset is.
        memory.fault = .authentication
        _ = await store.state()
        let reset = try await store.requestReset(scene: UUID()) { _ in true }
        try await store.reset(reset)
        await #expect(throws: TrustError.stale) { try await store.invalidateForRemoval(stale) }
        try await store.invalidateForRemoval(store.open(mac))
        #expect(await Heard().listen(stream) == ["replaced desk true", "removed desk", "reset"])
    }

    @Test func eachObserverHearsFromItsOwnBeginningAndLeavesAlone() async throws {
        let store = TrustStore(storage: TrustMemory())
        let early = await store.events()
        try await store.invalidateForRemoval(store.open(desk))
        let late = await store.events()
        let leaving = Task { [events = await store.events()] in for await _ in events {} }
        leaving.cancel()
        await leaving.value
        while await store.eventObservers.count > 2 { await Task.yield() }
        try await store.invalidateForRemoval(store.open(mac))
        #expect(await Heard().listen(early) == ["removed desk"])
        #expect(await Heard().listen(late) == [])
    }

    @Test func anObserverHearsBeforeTheOperationReturnsAndInTheSameOrder() async throws {
        let store = TrustStore(storage: TrustMemory()), another = TrustStore(storage: TrustMemory())
        let stream = await store.events()
        let heard = Mutex<[MachineID]>([]), once = Mutex(0), leaving = Mutex<TrustObservation?>(nil)
        let observation = store.observe { event in
            if case .removed(let id) = event { heard.withLock { $0.append(id) } }
        }
        // It may leave from inside its own call.
        let first = store.observe { _ in
            once.withLock { $0 += 1 }
            leaving.withLock { $0 }?.cancel()
        }
        leaving.withLock { $0 = first }
        #expect(TrustObservation.count(for: store) == 2 && TrustObservation.count(for: another) == 0)
        try await another.invalidateForRemoval(another.open(desk))
        #expect(heard.withLock { $0 } == [])
        try await store.invalidateForRemoval(store.open(desk))
        #expect(heard.withLock { $0 } == [desk])
        try await store.invalidateForRemoval(store.open(other))
        #expect(heard.withLock { $0 } == [desk, other] && once.withLock { $0 } == 1)
        observation.cancel()
        observation.cancel()
        #expect(TrustObservation.count(for: store) == 0)
        try await store.invalidateForRemoval(store.open(mac))
        #expect(heard.withLock { $0 } == [desk, other])
        // The stream delivers what it always did.
        #expect(await Heard().listen(stream) == ["removed desk", "removed other"])
    }

    @Test func whoLeavesDuringANoticeIsNotCalled() async throws {
        let store = TrustStore(storage: TrustMemory()), heard = Mutex<[String]>([])
        let second = Mutex<TrustObservation?>(nil)
        let first = store.observe { _ in
            heard.withLock { $0.append("first") }
            second.withLock { $0 }?.cancel()
        }
        second.withLock { $0 = store.observe { _ in heard.withLock { $0.append("second") } } }
        let third = store.observe { _ in heard.withLock { $0.append("third") } }
        try await store.invalidateForRemoval(store.open(desk))
        #expect(heard.withLock { $0 } == ["first", "third"])
        first.cancel()
        third.cancel()
    }

    /// Joining and leaving from other threads while the store speaks.
    @Test(.timeLimit(.minutes(1))) func observersComeAndGoWhileEventsAreSent() async throws {
        let store = TrustStore(storage: TrustMemory()), heard = Mutex(0)
        let steady = store.observe { _ in heard.withLock { $0 += 1 } }
        await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask { for _ in 0..<200 { store.observe { _ in }.cancel() } }
            }
            group.addTask { for _ in 0..<50 { try await store.invalidateForRemoval(store.open(desk)) } }
        }
        #expect(heard.withLock { $0 } == 50)
        steady.cancel()
        #expect(TrustObservation.count(for: store) == 0)
    }
}
