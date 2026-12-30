import Foundation
import Machines
import Testing

struct EpochTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test func manualAndReportedAreDurableBeforeFirstVisit() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let registrations = MachineRegistrations(directory: root)
        var stores = Stores().storage
        stores.registrations = registrations
        let list = MachineList(stores: stores, clock: Date.init) { _ in nil }
        try await list.addManual(" DESK.lab.TS.net. ")
        let trust = TrustStore(storage: TrustMemory(), registrations: registrations)
        try await trust.publish([mac: [a]])
        let disk = MachineRegistrations(directory: root)
        let manual = try #require(try disk.lookup(desk))
        let reported = try #require(try disk.lookup(mac))
        #expect(manual.persistentID != reported.persistentID)
        let restarted = TrustStore(storage: TrustMemory(), registrations: disk)
        #expect(try await restarted.open(desk).epoch == manual)
        #expect(try await restarted.open(mac).epoch == reported)
        #expect(String(describing: manual) == "<private>")
        #expect(String(reflecting: manual) == "<private>")
        #expect(Mirror(reflecting: manual).children.isEmpty)
        #expect(!String(reflecting: [manual]).contains(manual.persistentID.uuidString))
    }

    @Test func diskEpochSurvivesResetButNotReadmission() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let memory = TrustMemory()
        let store = TrustStore(storage: memory, registrations: MachineRegistrations(directory: root))
        try await store.publish([desk: [a]])
        let old = try await store.open(desk)
        memory.fault = .authentication
        try await store.reset(store.requestReset(scene: UUID()) { _ in true })
        let restarted = TrustStore(storage: TrustMemory(), registrations: MachineRegistrations(directory: root))
        let after = try await restarted.open(desk)
        #expect(after.epoch.persistentID == old.epoch.persistentID)
        try await restarted.invalidateForRemoval(after)
        await #expect(throws: TrustError.stale) { try await restarted.origin(of: a, for: after) }
        #expect(try MachineRegistrations(directory: root).lookup(desk) == nil)
        let next = try await restarted.open(desk)
        await #expect(throws: TrustError.stale) { try await restarted.origin(of: a, for: after) }
        #expect(next.epoch.persistentID != old.epoch.persistentID)
        #expect(try MachineRegistrations(directory: root).lookup(desk) == next.epoch)
    }

    @Test func unreadableRegistryNeverBecomesAbsence() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TrustStore(storage: TrustMemory(), registrations: MachineRegistrations(directory: root))
        let original = try await store.open(desk)
        let file = root.appendingPathComponent("registrations/epochs")
        let bytes = try Data(contentsOf: file)
        try Data([0, 1, 2]).write(to: file)
        await #expect(throws: TrustError.corrupt) { try await store.open(desk) }
        #expect(try Data(contentsOf: file) == Data([0, 1, 2]))
        try FileManager.default.removeItem(at: file)
        await #expect(throws: TrustError.corrupt) { try await store.open(mac) }
        try bytes.write(to: file)
        #expect(try await store.open(desk).epoch == original.epoch)
    }

    @Test func failedRegistrationAndRemovalNeverReturnNewEpoch() async throws {
        let bytes = Memory<Data>()
        let registry = MachineRegistrations(store: bytes)
        let store = TrustStore(storage: TrustMemory(), registrations: registry)
        bytes.failWrites.withLock { $0 = true }
        await #expect(throws: TrustError.writeFailed) { try await store.open(desk) }
        #expect(try bytes.load() == nil)
        var stores = Stores().storage
        stores.registrations = registry
        let list = MachineList(stores: stores, clock: Date.init) { _ in nil }
        await #expect(throws: TrustError.writeFailed) { try await list.addManual("desk") }
        #expect(await list.state.machines.isEmpty)
        bytes.failWrites.withLock { $0 = false }
        let old = try await store.open(desk)
        _ = try await store.ticket()
        bytes.failWrites.withLock { $0 = true }
        await #expect(throws: TrustError.writeFailed) { try await store.invalidateForRemoval(old) }
        await #expect(throws: TrustError.writeFailed) { try await store.publish([mac: [a]]) }
        #expect(try await store.snapshot().machines.isEmpty)
        bytes.failWrites.withLock { $0 = false }
        bytes.failReads.withLock { $0 = true }
        await #expect(throws: TrustError.unavailableNow) { try await store.open(desk) }
        bytes.failReads.withLock { $0 = false }
        #expect(try await store.open(desk).epoch == old.epoch)
    }
}

#if os(Linux)
extension EpochTests {
    @Test func epochCrossesProcessBoundary() async throws {
        let environment = ProcessInfo.processInfo.environment
        if let location = environment["MACHINES_TEST_ROOT"] {
            let root = URL(fileURLWithPath: location)
            let store = TrustStore(storage: TrustMemory(), registrations: MachineRegistrations(directory: root))
            let id = try await store.open(desk).epoch.persistentID
            try withUnsafeBytes(of: id.uuid) { try Data($0).write(to: root.appendingPathComponent("expected")) }
            return
        }
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--testing-library", "swift-testing", "--filter", "epochCrossesProcessBoundary"]
        child.environment = ["MACHINES_TEST_ROOT": root.path, "LD_LIBRARY_PATH": environment["LD_LIBRARY_PATH"] ?? ""]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        child.waitUntilExit()
        try #require(child.terminationStatus == 0)
        let expected = try Data(contentsOf: root.appendingPathComponent("expected"))
        let restarted = TrustStore(storage: TrustMemory(), registrations: MachineRegistrations(directory: root))
        let actual = try await restarted.open(desk).epoch.persistentID
        #expect(withUnsafeBytes(of: actual.uuid) { Data($0) == expected })
    }
}
#endif
