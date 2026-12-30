import Foundation
import Machines
import Testing

struct RecoveryTests {
    enum Condition: CaseIterable, Sendable { case valid, locked, damaged }

    @Test(arguments: Condition.allCases, Condition.allCases)
    func oneProblemAndOneScope(trust: Condition, registry: Condition) async throws {
        let memory = TrustMemory()
        let bytes = Memory<Data>()
        let store = TrustStore(storage: memory, registrations: MachineRegistrations(store: bytes))
        let attempt = try await store.open(desk)
        _ = try await store.ticket()
        if registry == .damaged { try bytes.save(Data([42])) }
        bytes.failReads.withLock { $0 = registry == .locked }
        if trust == .damaged { memory.fault = .authentication }
        if trust == .locked { memory.fault = .locked }
        let locked = trust == .locked || registry == .locked
        let scope: ResetScope = registry == .damaged ? .trustAndRegistrations : .trust
        let damaged = trust == .damaged || registry == .damaged
        let expected: RecoveryProblem? = locked ? .unavailableNow : damaged ? .damaged(scope) : nil
        let status = await store.recoveryStatus()
        #expect(status.problem == expected)
        if registry != .valid { #expect(await store.currentEpochs() == nil) }
        if locked || !damaged {
            await #expect(throws: locked ? TrustError.unavailableNow : .stale) {
                try await store.requestReset(scene: UUID()) { _ in Issue.record("unexpected question"); return true }
            }
        } else {
            await #expect(throws: TrustError.corrupt) { try await store.open(mac) }
            let consent = try await store.requestReset(scene: UUID()) { $0.scope == scope }
            try await store.reset(consent)
            let current = await store.recoveryStatus()
            #expect(current.problem == nil)
            #expect((current.revision != status.revision) == (registry == .damaged))
            #expect(await store.isCurrent(attempt.epoch, for: desk) == (registry == .valid))
            if registry == .damaged { #expect(await store.currentEpochs() == [:]) }
            #expect((try await store.open(desk).epoch == attempt.epoch) == (registry == .valid))
            await #expect(throws: TrustError.stale) { try await store.reset(consent) }
            await #expect(throws: TrustError.stale) { try await store.origin(of: a, for: attempt) }
        }
    }

    @Test func unlockRechecksAndStreamsWithoutReset() async throws {
        let bytes = Memory<Data>()
        let store = TrustStore(storage: TrustMemory(), registrations: MachineRegistrations(store: bytes))
        let original = try await store.open(desk)
        bytes.failReads.withLock { $0 = true }
        let stream = await store.recoveryStates()
        #expect(await firstWithinDeadline(stream)?.problem == .unavailableNow)
        #expect(await store.isCurrent(original.epoch, for: desk) == nil)
        bytes.failReads.withLock { $0 = false }
        await store.protectedDataDidChange()
        let next = await firstWithinDeadline(stream)
        #expect(next != nil && next?.problem == nil)
        #expect(await store.isCurrent(original.epoch, for: desk) == true)
    }

    @Test(arguments: ["scope", "bytes", "trust", "locked"], [true, false])
    func changingDamageRejectsConsent(_ cause: String, duringQuestion: Bool) async throws {
        let memory = TrustMemory()
        let bytes = Memory<Data>()
        let store = TrustStore(storage: memory, registrations: MachineRegistrations(store: bytes))
        _ = try await store.ticket()
        let good = try #require(try bytes.load())
        try bytes.save(Data([1]))
        memory.fault = .authentication
        let change: @Sendable () -> Void = {
            switch cause {
            case "scope": try? bytes.save(good)
            case "bytes": try? bytes.save(Data([2]))
            case "trust": memory.damageRevision = Data([2])
            default: bytes.failReads.withLock { $0 = true }
            }
        }
        let writes = memory.writes
        await #expect(throws: cause == "locked" ? TrustError.unavailableNow : .stale) {
            let consent = try await store.requestReset(scene: UUID()) { scope in
                if duringQuestion { change() }
                return scope.scope == .trustAndRegistrations
            }
            if duringQuestion { Issue.record("consent issued after evidence changed") }
            else { change() }
            try await store.reset(consent)
        }
        #expect(memory.writes == writes)
    }

    @Test(arguments: ["folder", "record", "marker", "manual", "draft", "manualError", "draftError", "clean"])
    func noEpochWithInstallationEvidence(_ trace: String) async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let memory = TrustMemory()
        let manual = Memory<[String]>()
        let drafts = Memory<Bool>()
        let store = TrustStore(adapter: memory, directory: root, manual: manual, hasDrafts: {
            try drafts.load() == true
        })
        if trace == "marker" || trace == "record" {
            _ = try await store.ticket()
            memory.fault = trace == "marker" ? .missingRecord : .missingMarker
        } else if trace != "clean" {
            _ = try await store.open(desk)
        }
        let folder = root.appendingPathComponent("registrations")
        if trace == "folder" { try FileManager.default.removeItem(at: folder.appendingPathComponent("epochs")) }
        if trace != "folder" && trace != "clean" { try FileManager.default.removeItem(at: folder) }
        if trace == "draftError" { drafts.failReads.withLock { $0 = true } }
        if trace == "draft" { try drafts.save(true) }
        if trace == "manual" { try manual.save(["desk"]) }
        if trace == "manualError" { manual.failReads.withLock { $0 = true } }
        if trace == "clean" {
            #expect(await store.currentEpochs() == [:])
            _ = try await store.open(desk)
            return
        }
        let temporary = trace.hasSuffix("Error")
        #expect(await store.recoveryStatus().problem == (temporary ? .unavailableNow : .damaged(.trustAndRegistrations)))
        #expect(await store.currentEpochs() == nil)
        await #expect(throws: temporary ? TrustError.unavailableNow : .corrupt) { try await store.open(mac) }
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("epochs").path))
        if !temporary {
            try await store.reset(store.requestReset(scene: UUID()) { $0.scope == .trustAndRegistrations })
            #expect(await store.currentEpochs() == [:])
            _ = try await store.open(mac)
        }
    }
}

func recoveryFolder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

extension RecoveryTests {
    @Test func failureAfterInvalidationCannotReviveAnOpeningOrTicket() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let memory = TrustMemory()
        let store = TrustStore(adapter: memory, directory: root, manual: Memory<[String]>(), hasDrafts: { false }) {
            if $0 == .beforeCopy { throw StorageFailure.save }
        }
        let old = try await store.open(first)
        let ticket = try await store.ticket()
        let answer = try await DiscoveryCandidate(emptyAnswer, from: first, ticket: ticket)
        let path = root.appendingPathComponent("registrations/epochs")
        let bytes = try Data(contentsOf: path)
        try Data([0]).write(to: path)
        let revision = await store.recoveryStatus().revision
        let firstConsent = try await store.requestReset(scene: UUID()) { _ in true }
        let second = try await store.requestReset(scene: UUID()) { _ in true }
        await #expect(throws: TrustError.writeFailed) { try await store.reset(firstConsent) }
        #expect(await store.recoveryStatus().revision == revision)
        await #expect(throws: TrustError.stale) { try await store.reset(second) }
        // Restore the exact previous bytes to isolate in-memory revocation.
        try bytes.write(to: path)
        await #expect(throws: TrustError.stale) { try await store.origin(of: a, for: old) }
        await #expect(throws: TrustError.stale) { try await store.commit(answer, ticket: ticket) }
    }
}

extension RecoveryTests {
    @Test func scopeChangeDuringQuestionPublishesNewProblem() async throws {
        let memory = TrustMemory()
        let bytes = Memory<Data>()
        let store = TrustStore(storage: memory, registrations: MachineRegistrations(store: bytes))
        _ = try await store.ticket()
        memory.fault = .authentication
        let stream = await store.recoveryStates()
        #expect(await firstWithinDeadline(stream)?.problem == .damaged(.trust))
        await #expect(throws: TrustError.stale) {
            try await store.requestReset(scene: UUID()) { _ in
                try? bytes.save(Data([42]))
                return true
            }
        }
        let status = try #require(await firstWithinDeadline(stream))
        #expect(status.problem == .damaged(.trustAndRegistrations))
        try await store.reset(store.requestReset(scene: UUID()) { $0.scope == .trustAndRegistrations })
        let success = try #require(await firstWithinDeadline(stream))
        #expect(success.problem == nil)
        #expect(success.revision != status.revision)
    }
}
