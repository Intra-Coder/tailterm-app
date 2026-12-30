import Foundation
import Machines
import Synchronization
import Testing

struct RegistrationReadTests {
    @Test(arguments: [-1, 0, 1, 2, 3])
    func twoDistinctUnlockedReads(_ locked: Int) async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let count = Mutex(0)
        let store = TrustStore(adapter: TrustMemory(), directory: root, manual: Memory<[String]>(),
                               unlocked: { count.withLock { n in defer { n += 1 }; return n != locked } },
                               hasDrafts: { throw StorageFailure.load })
        #expect(await store.recoveryStatus().problem == .unavailableNow)
        await store.protectedDataDidChange(retry: true)
        let result = await store.recoveryStatus()
        #expect(result.problem == (locked == -1 ? .damaged(.trustAndRegistrations) : .unavailableNow))
    }

    @Test(arguments: [true, false])
    func noPromotionByPollingAndReadingReturns(_ duringQuestion: Bool) async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let manual = Memory<[String]>()
        let memory = TrustMemory()
        manual.failReads.withLock { $0 = true }
        let store = TrustStore(adapter: memory, directory: root, manual: manual, unlocked: { true },
                               hasDrafts: { true })
        for _ in 0..<4 { #expect(await store.recoveryStatus().problem == .unavailableNow) }
        await store.protectedDataDidChange(retry: true)
        #expect(await store.recoveryStatus().problem == .damaged(.trustAndRegistrations))
        await #expect(throws: TrustError.stale) {
            let consent = try await store.requestReset(scene: UUID()) { _ in
                if duringQuestion { manual.failReads.withLock { $0 = false } }
                return true
            }
            if duringQuestion { Issue.record("consent issued after read recovered") }
            manual.failReads.withLock { $0 = false }
            try await store.reset(consent)
        }
        #expect(memory.writes == 0)
    }

    @Test func trustReadFailureNeverBecomesDamage() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let memory = TrustMemory()
        memory.fault = .read
        let store = TrustStore(adapter: memory, directory: root, manual: Memory<[String]>(),
                               unlocked: { true }, hasDrafts: { false })
        for _ in 0..<3 {
            await store.protectedDataDidChange(retry: true)
            #expect(await store.recoveryStatus().problem == .unavailableNow)
        }
    }

    @Test(arguments: [true, false], ResetCheckpoint.allCases)
    func unreadableOriginalSurvivesUntilSwap(_ directory: Bool, _ stop: ResetCheckpoint) async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let memory = TrustMemory()
        let folder = root.appendingPathComponent("registrations")
        let path = directory ? folder.appendingPathComponent("epochs") : folder
        if directory { try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true) }
        let original = directory ? path.appendingPathComponent("original") : path
        try Data([18]).write(to: original)
        func reopen(_ fault: ResetCheckpoint? = nil) -> TrustStore {
            TrustStore(adapter: memory, directory: root, manual: Memory<[String]>(),
                       unlocked: { true }, hasDrafts: { false }) {
                if $0 == fault { throw StorageFailure.save }
            }
        }
        let first = reopen()
        #expect(await first.recoveryStatus().problem == .unavailableNow)
        let store = reopen(stop)
        #expect(await store.recoveryStatus().problem == .damaged(.trustAndRegistrations))
        let consent = try await store.requestReset(scene: UUID()) { _ in true }
        if stop == .afterSwap { try await store.reset(consent) }
        else {
            await #expect(throws: TrustError.writeFailed) { try await store.reset(consent) }
            #expect(try Data(contentsOf: original) == Data([18]))
            let retry = reopen()
            try await retry.reset(retry.requestReset(scene: UUID()) { _ in true })
        }
        #expect(await reopen().currentEpochs() == [:])
        let copies = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("recovery"),
                                                                  includingPropertiesForKeys: nil)
        #expect(copies.count == 1)
        let copy = try #require(copies.first)
        #expect(try Data(contentsOf: directory ? copy.appendingPathComponent("original") : copy) == Data([18]))
    }
}

extension RegistrationReadTests {
    @Test func interruptionAfterMoveKeepsSoleOriginal() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let memory = TrustMemory()
        try memory.replace(TrustSnapshot().encoded())
        let recovery = root.appendingPathComponent("recovery")
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: false)
        let id = UUID().uuidString
        let saved = recovery.appendingPathComponent(id)
        try Data([17]).write(to: saved)
        try Data(id.utf8).write(to: root.appendingPathComponent("registration-move"))
        let owner = TrustStore(adapter: memory, directory: root, manual: Memory<[String]>(),
                               unlocked: { true }, hasDrafts: { false })
        try await owner.reset(owner.requestReset(scene: UUID()) { $0.scope == .trustAndRegistrations })
        #expect(await owner.currentEpochs() == [:])
        #expect(try Data(contentsOf: saved) == Data([17]))
    }
}
