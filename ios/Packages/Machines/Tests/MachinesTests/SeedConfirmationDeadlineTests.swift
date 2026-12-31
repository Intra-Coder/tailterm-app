import Foundation
@testable import Machines
import Synchronization
import Testing

/// Uses TrustMemory for the disk and clock, with the shared synthetic IDs and keys from TrustTests.
struct SeedConfirmationDeadlineTests {
    private final class InlineTaskExecutor: TaskExecutor {
        func enqueue(_ job: consuming ExecutorJob) {
            UnownedJob(job).runSynchronously(on: asUnownedTaskExecutor())
        }
    }

    private func duringConfirmationRead(
        _ memory: TrustMemory, _ action: @escaping @Sendable () -> Void
    ) {
        // After the tap comes the read that issues the consent, then the read that consumes it.
        memory.onRead.withLock { $0 = { memory.onRead.withLock { $0 = action } } }
    }

    @Test func aDeadlineDuringConfirmationReadKeepsNothingAndAllowsAnotherQuestion() async throws {
        let memory = TrustMemory(), store = TrustStore(storage: memory)
        let attempt = try await store.open(first)
        let deadline = memory.instant + .seconds(30)
        let disk = try memory.read().record
        let state = await store.state()
        await #expect(throws: TrustError.cancelled) {
            try await store.verifySeed(attempt, key: a, unless: { memory.instant >= deadline }) { _ in
                duringConfirmationRead(memory) { memory.advance() }
                return true
            }
        }
        #expect(memory.instant >= deadline)
        #expect(memory.writes == 0)
        #expect(try memory.read().record == disk)
        #expect(await store.state() == state)
        #expect(await store.pendingSeed == nil)
        #expect(try await store.origin(of: a, for: attempt) == nil)

        let next = try await store.open(first)
        await #expect(throws: TrustError.declined) {
            try await store.verifySeed(next, key: a) { prompt in
                #expect(prompt.machine == first && prompt.key == a.display)
                return false
            }
        }
    }

    @Test func aDeadlineDuringTheWriteKeepsTheKeyAndReturnsATicket() async throws {
        let memory = TrustMemory(), store = TrustStore(storage: memory)
        let attempt = try await store.open(first)
        let deadline = memory.instant + .seconds(30)
        memory.onReplace.withLock { $0 = { memory.advance() } }

        let ticket = try await store.verifySeed(attempt, key: a, unless: { memory.instant >= deadline }) { _ in true }
        #expect(memory.instant >= deadline)
        #expect(memory.writes == 1)
        #expect(try await store.origin(of: a, for: attempt)?.confirmedSeed == true)
        #expect(try await TrustStore(storage: memory).snapshot().pins[first]?[a]?.confirmedSeed == true)

        let answer = try await DiscoveryCandidate(status([:]), from: first, ticket: ticket)
        try await store.commit(answer, ticket: ticket)
    }

    @Test(arguments: [false, true], [false, true])
    func closingOrCancellingDuringConfirmationReadKeepsNothing(closeScene: Bool, firstRead: Bool) async throws {
        let memory = TrustMemory(), store = TrustStore(storage: memory)
        let scene = UUID()
        let attempt = try await store.open(first, scene)
        let closing = Mutex<Task<Void, Never>?>(nil)
        let confirmation = Task {
            try await store.verifySeed(attempt, key: a) { _ in
                let stop: @Sendable () -> Void = {
                    if closeScene {
                        // Start closing here. Its actor work can only run after this read.
                        let close = Task(executorPreference: InlineTaskExecutor()) {
                            await store.close(scene: scene)
                        }
                        closing.withLock { $0 = close }
                    } else {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
                if firstRead { memory.onRead.withLock { $0 = stop } }
                else { duringConfirmationRead(memory, stop) }
                return true
            }
        }
        let expected: TrustError = closeScene ? .stale : .cancelled
        await #expect(throws: expected) { try await confirmation.value }
        await closing.withLock { $0 }?.value
        #expect(memory.writes == 0)
        #expect(await store.state() == .absent)

        let next = try await store.open(first)
        if firstRead {
            await #expect(throws: TrustError.retryRequired) {
                try await store.verifySeed(next, key: a) { _ in false }
            }
        }
        await #expect(throws: TrustError.declined) {
            try await store.verifySeed(next, key: a, retry: firstRead) { _ in false }
        }
    }

    @Test func savingSeedsDuringConfirmationReadKeepsNothing() async throws {
        let memory = TrustMemory(), seeds = Memory<[String]>()
        try seeds.save([first.name])
        let store = TrustStore(storage: memory)
        let attempt = try await store.open(first)
        let changed = [first.name, other.name]
        await #expect(throws: TrustError.stale) {
            try await store.verifySeed(attempt, key: a) { _ in
                duringConfirmationRead(memory) {
                    #expect(throws: Never.self) {
                        try store.settlement.savingSeeds { () throws(StorageFailure) in
                            try seeds.write(changed)
                        }
                    }
                }
                return true
            }
        }
        #expect(try seeds.load() == changed)
        #expect(memory.writes == 0)
        #expect(await store.state() == .absent)
    }

    @Test func independentConfirmationCanFinishItsReadWithoutALoginDeadline() async throws {
        let memory = TrustMemory(), store = TrustStore(storage: memory)
        _ = try await store.ticket()
        _ = try await store.ticket(other)
        let attempt = try await store.open(other)
        let consent = try await store.requestSeedConfirmation(attempt, key: a) { _ in true }
        // The consent is valid when consumed. The login clock has no part in this confirmation.
        let before = memory.instant
        memory.onRead.withLock { $0 = { memory.advance() } }

        try await store.confirmSeed(consent)
        #expect(memory.instant > before)
        #expect(try await store.origin(of: a, for: attempt)?.confirmedSeed == true)
    }
}
