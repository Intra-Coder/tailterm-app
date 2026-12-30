import Foundation
import Machines
import Testing

struct PublishedTests {
    @Test(arguments: [true, false])
    func automaticPublicationResumesWithOnlySync(explicit: Bool) async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        _ = try await store.ticket(other)
        memory.failAfterPublish = true
        await #expect(throws: TrustError.published) { try await store.publish([desk: [b]], from: other) }
        let count = memory.writes
        #expect(memory.syncs == 0)
        #expect(await store.state() == .unavailableNow)
        #expect(await store.recoveryStatus().problem == .synchronizationPending)
        await #expect(throws: TrustError.published) { try await store.open(desk) }
        memory.failAfterPublish = false
        if explicit { await store.protectedDataDidChange(retry: true) }
        let syncs = memory.syncs
        try await store.check(desk, b)
        #expect(memory.syncs == syncs + (explicit ? 0 : 1))
        #expect(memory.writes == count)
        #expect(try await store.snapshot().needsRefresh.isEmpty)
    }

    @Test(arguments: [true, false])
    func successfulResetReleasesOnlySeed(afterRename: Bool) async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        _ = try await store.ticket(other)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([first: [b]], from: other) }
        memory.failWrites = false
        await #expect(throws: TrustError.refreshRequired) { try await store.ticket() }
        memory.fault = .authentication
        let consent = try await store.requestReset(scene: UUID()) { $0.scope == .trust }
        memory.failAfterPublish = afterRename
        if afterRename {
            await #expect(throws: TrustError.published) { try await store.reset(consent) }
            #expect(memory.syncs == 0)
            #expect(await store.state() == .unavailableNow)
            memory.failAfterPublish = false
        } else { try await store.reset(consent) }
        let count = memory.writes
        await store.protectedDataDidChange(retry: true)
        #expect(await store.recoveryStatus().problem == nil)
        #expect(try await store.snapshot().needsRefresh.isEmpty)
        #expect(memory.writes == count)
        _ = try await store.ticket()
    }

    @Test func orphanFailureHasOneVisibleReason() async throws {
        let memory = TrustMemory()
        memory.orphan = true
        memory.failWrites = true
        let store = TrustStore(storage: memory)
        #expect(await store.state() == .unavailableNow)
        #expect(await store.recoveryStatus().problem == .orphanKey)
        await #expect(throws: TrustError.unavailableNow) { try await store.requestReset(scene: UUID()) { _ in true } }
        memory.failWrites = false
        #expect(await store.recoveryStatus().problem == nil)
        #expect(!memory.orphan)
    }

    @Test func oldReadMarkerCannotPromoteIsolatedFailure() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("registration-read")
        let hidden = root.appendingPathComponent("hidden")
        let lock = Memory<Bool>()
        let fail = Memory<Bool>()
        func open() -> TrustStore {
            TrustStore(adapter: TrustMemory(), directory: root, manual: Memory<[String]>(),
                       unlocked: { (try? lock.load()) != true }, hasDrafts: {
                if try fail.load() == true { throw StorageFailure.load }
                return false
            })
        }
        try fail.save(true)
        #expect(await open().recoveryStatus().problem == .unavailableNow)
        try FileManager.default.moveItem(at: marker, to: hidden)
        try lock.save(true)
        let second = open()
        #expect(await second.recoveryStatus().problem == .unavailableNow)
        try FileManager.default.moveItem(at: hidden, to: marker)
        try lock.save(false)
        try fail.save(false)
        #expect(await second.recoveryStatus().problem == nil)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        try fail.save(true)
        #expect(await open().recoveryStatus().problem == .unavailableNow)
    }

    @Test func consentCannotMoveDifferentUnreadableOriginal() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("registrations")
        try Data([1]).write(to: url)
        let memory = TrustMemory()
        let owner = TrustStore(adapter: memory, directory: root, manual: Memory<[String]>(),
                               unlocked: { true }, hasDrafts: { false })
        #expect(await owner.recoveryStatus().problem == .unavailableNow)
        await owner.protectedDataDidChange(retry: true)
        let consent = try await owner.requestReset(scene: UUID()) { _ in true }
        try Data([2, 3]).write(to: url, options: .atomic)
        await #expect(throws: TrustError.unavailableNow) { try await owner.reset(consent) }
        #expect(memory.writes == 0)
        #expect(try Data(contentsOf: url) == Data([2, 3]))
    }

    @Test func interruptedWriteCleansOnlyOwnStaging() throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("epochs")
        let stale = root.appendingPathComponent(UUID().uuidString + ".staging")
        let unrelated = root.appendingPathComponent("other.staging")
        try Data([2]).write(to: unrelated)
        try Data([2]).write(to: stale)
        #expect(throws: DurableFile.Failure.unchanged) {
            try DurableFile.replace(Data([1]), at: path) { step, execute in
                try execute()
                if step == .write { throw StorageFailure.save }
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["other.staging"])
    }
}

extension PublishedTests {
    @Test func rereadRetainsUnrelatedFailedRotation() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a, b]])
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([desk: [b, c]]) }
        memory.failWrites = false
        memory.failAfterPublish = true
        await #expect(throws: TrustError.published) { try await store.publish([mac: [a]]) }
        memory.failAfterPublish = false
        try await store.check(mac, a)
        await #expect(throws: TrustError.blocked) { try await store.check(desk, a) }
    }

    @Test func interruptedMarkerDeletionDoesNotCountAsFailure() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("registration-read")
        try Data().write(to: marker)
        let store = TrustStore(adapter: TrustMemory(), directory: root, manual: Memory<[String]>(),
                               unlocked: { true }, hasDrafts: { throw StorageFailure.load })
        #expect(await store.recoveryStatus().problem == .unavailableNow)
        await store.protectedDataDidChange(retry: true)
        #expect(await store.recoveryStatus().problem == .damaged(.trustAndRegistrations))
    }
}

extension PublishedTests {
    @Test func unrelatedDiskRecordCannotReleaseFailedRotation() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a, b]])
        let old = try await store.snapshot().encoded()
        memory.failAfterPublish = true
        await #expect(throws: TrustError.published) { try await store.publish([desk: [b, c]]) }
        memory.failAfterPublish = false
        try memory.replace(old)
        await #expect(throws: TrustError.blocked) { try await store.check(desk, a) }
    }
}

extension PublishedTests {
    @Test func quarantinePointerSurvivesFailedDirectoryBarrier() throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("registrations")
        let marker = root.appendingPathComponent("registration-move")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data([1]).write(to: marker)
        #expect(throws: DurableFile.Failure.published) {
            try DurableFile.finishRegistrationMove(in: root) { directory in
                if directory.lastPathComponent == "registrations" { throw StorageFailure.save }
            }
        }
        #expect(try Data(contentsOf: marker) == Data([1]))
        var directories: [String] = []
        try DurableFile.finishRegistrationMove(in: root) { directory in
            directories.append(directory.lastPathComponent)
            #expect(FileManager.default.fileExists(atPath: marker.path) == (directories.count <= 2))
        }
        #expect(directories == ["registrations", root.lastPathComponent, root.lastPathComponent])
    }
}
