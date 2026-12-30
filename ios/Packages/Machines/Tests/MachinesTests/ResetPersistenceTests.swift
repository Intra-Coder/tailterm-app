import Foundation
import Machines
import Testing
#if os(Linux)
import Glibc
#endif

/// No pins, keys or names are serialized. The fixture stores only an empty
/// record marker, an inaccessible marker, or a synthetic damage marker.
private final class DiskTrustFixture: TrustStorage {
    let path: URL
    let sample: Data
    init(_ root: URL, sample: Data = Data()) {
        path = root.appendingPathComponent("trust-fixture")
        self.sample = sample
    }
    private var fault: URL { path.appendingPathExtension("fail") }
    func prepare(_ state: TrustAdapterContract.Fixture) throws {
        switch state {
        case .missing:
            if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
        case .inaccessible: try Data([1]).write(to: path)
        case .damaged, .missingMarker, .lostKey, .foreign, .tampered: try Data([2]).write(to: path)
        case .valid: try replace(TrustSnapshot().encoded())
        case .differentDamage: try Data([4]).write(to: path)
        case .failNextWrite: try Data([1]).write(to: fault)
        case .failDirectorySync: try Data([2]).write(to: fault)
        }
    }
    func read() throws -> TrustContainer {
        let bytes: Data
        do { bytes = try Data(contentsOf: path) }
        catch CocoaError.fileReadNoSuchFile { bytes = Data() }
        if bytes == Data([1]) { throw StorageFailure.load }
        let record: TrustContainer.Record = bytes.isEmpty ? .missing :
            bytes == Data([5]) ? .verified(sample) : bytes == Data([3]) ? .verified(try TrustSnapshot().encoded()) : .damaged
        return TrustContainer(marker: !bytes.isEmpty, record: record, integrityKey: !bytes.isEmpty,
                              matchesInstallation: true, contentIdentity: bytes)
    }
    func replace(_ value: Data) throws {
        let empty = try TrustSnapshot().encoded()
        guard value == empty || value == sample else { throw StorageFailure.save }
        try DurableFile.replace(Data([value == empty ? 3 : 5]), at: path) { step, operation in
            if let mode = try? Data(contentsOf: fault),
               (mode == Data([1]) && step == .rename) || (mode == Data([2]) && step == .syncDirectory) {
                try FileManager.default.removeItem(at: fault)
                throw StorageFailure.save
            }
            try operation()
        }
    }
    func synchronize() throws { try DurableFile.synchronize(path.deletingLastPathComponent(), directory: true) }
    func discardOrphan() {}
}

private struct CacheMarker: MachineCacheStorage {
    let path: URL
    func save(_ value: MachineCache) throws { try Data([1]).write(to: path) }
    func load() throws -> MachineCache? {
        FileManager.default.fileExists(atPath: path.path) ? MachineCache(machines: [], source: nil) : nil
    }
    func remove() throws { if try load() != nil { try FileManager.default.removeItem(at: path) } }
}

struct ResetPersistenceTests {
    private func fixture(_ root: URL, stop: ResetCheckpoint? = nil, terminate: Bool = false) -> TrustStore {
        TrustStore(adapter: DiskTrustFixture(root), directory: root, manual: Memory<[String]>(),
                   cache: CacheMarker(path: root.appendingPathComponent("cache")), unlocked: { true }, hasDrafts: { false }) {
            guard $0 == stop else { return }
            #if os(Linux)
            if terminate { _exit(47) }
            #endif
            throw StorageFailure.save
        }
    }

    private func damage(_ root: URL, bytes: Data = Data([13])) throws {
        let folder = root.appendingPathComponent("registrations")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try bytes.write(to: folder.appendingPathComponent("epochs"))
        try DiskTrustFixture(root).prepare(.damaged)
    }

    @Test func adapterContractOnReopenedFiles() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = TrustStore(storage: TrustMemory())
        try await owner.publish([desk: [a, b]])
        try await owner.publish([desk: [c]], bad: [mac])
        let sample = try await owner.snapshot()
        try #require(!sample.pins.isEmpty && !sample.alerts.isEmpty && !sample.malformed.isEmpty)
        let bytes = try sample.encoded()
        try TrustAdapterContract.verify(sample: bytes, emptyRecord: TrustSnapshot().encoded(),
                                        prepare: DiskTrustFixture(root, sample: bytes).prepare,
                                        reopen: { DiskTrustFixture(root, sample: bytes) })
    }

    private func verifyReopen(_ root: URL, after step: ResetCheckpoint) async throws {
        let store = fixture(root)
        let committed = step == .afterSwap
        let archived = step.rawValue >= ResetCheckpoint.afterCopy.rawValue
        let cleared = step.rawValue >= ResetCheckpoint.afterTrust.rawValue
        let copies = root.appendingPathComponent("recovery")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: copies.path)) ?? []
        #expect(files.count == (archived ? 1 : 0))
        if let file = files.first { #expect(try Data(contentsOf: copies.appendingPathComponent(file)) == Data([13])) }
        let record = try DiskTrustFixture(root).read().record
        #expect(record == (cleared ? .verified(try TrustSnapshot().encoded()) : .damaged))
        if !committed {
            #expect(try Data(contentsOf: root.appendingPathComponent("registrations/epochs")) == Data([13]))
            #expect(await store.recoveryStatus().problem == .damaged(.trustAndRegistrations))
            await #expect(throws: TrustError.corrupt) { try await store.open(desk) }
            try await store.reset(store.requestReset(scene: UUID()) { $0.scope == .trustAndRegistrations })
        }
        #expect(await store.recoveryStatus().problem == nil)
        #expect(await store.currentEpochs() == [:])
        #expect(try FileManager.default.contentsOfDirectory(atPath: copies.path).count == 1)
    }

    @Test(arguments: ResetCheckpoint.allCases)
    func writeFaultLeavesARepeatableReset(_ step: ResetCheckpoint) async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try damage(root)
        let store = fixture(root, stop: step)
        let consent = try await store.requestReset(scene: UUID()) { $0.scope == .trustAndRegistrations }
        if step == .afterSwap {
            try await store.reset(consent)
        } else {
            await #expect(throws: TrustError.writeFailed) { try await store.reset(consent) }
            #expect(await store.recoveryStatus().problem == .damaged(.trustAndRegistrations))
        }
        await #expect(throws: TrustError.stale) { try await store.reset(consent) }
        try await verifyReopen(root, after: step)
    }

    @Test func quarantineKeepsOnlyMostRecentDamage() async throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = fixture(root)
        var previous: String?
        for byte: UInt8 in [14, 15] {
            try damage(root, bytes: Data([byte]))
            try await store.reset(store.requestReset(scene: UUID()) { _ in true })
            let folder = root.appendingPathComponent("recovery")
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(files.count == 1)
            let file = try #require(files.first)
            #expect(file != previous && UUID(uuidString: file) != nil)
            previous = file
            let path = folder.appendingPathComponent(file)
            #expect(try Data(contentsOf: path) == Data([byte]))
            #expect(try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int == 0o600)
        }
    }

    #if os(Linux)
    @Test func processDeathAtEveryBoundary() async throws {
        let env = ProcessInfo.processInfo.environment
        if let location = env["RECOVERY_ROOT"], let raw = env["RECOVERY_STEP"],
           let number = Int(raw), let step = ResetCheckpoint(rawValue: number) {
            let store = fixture(URL(fileURLWithPath: location), stop: step, terminate: true)
            try await store.reset(store.requestReset(scene: UUID()) { _ in true })
            Issue.record("did not stop at checkpoint")
            return
        }
        for shape in ["bytes", "file", "directory"] {
            for step in ResetCheckpoint.allCases {
                let root = try recoveryFolder()
                defer { try? FileManager.default.removeItem(at: root) }
                let cache = CacheMarker(path: root.appendingPathComponent("cache"))
                try cache.save(MachineCache(machines: [], source: nil))
                let folder = root.appendingPathComponent("registrations")
                if shape == "bytes" { try damage(root) }
                else {
                    if shape == "file" { try Data([18]).write(to: folder) }
                    else {
                        try FileManager.default.createDirectory(at: folder.appendingPathComponent("epochs"),
                                                                withIntermediateDirectories: true)
                    }
                    #expect(await fixture(root).recoveryStatus().problem == .unavailableNow)
                }
                let child = Process()
                child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                child.arguments = ["--testing-library", "swift-testing", "--filter", "processDeathAtEveryBoundary"]
                child.environment = ["RECOVERY_ROOT": root.path, "RECOVERY_STEP": String(step.rawValue),
                                     "LD_LIBRARY_PATH": env["LD_LIBRARY_PATH"] ?? "", "TMPDIR": root.path]
                child.standardOutput = FileHandle.nullDevice
                child.standardError = FileHandle.nullDevice
                try child.run()
                child.waitUntilExit()
                try #require(child.terminationStatus == 47)
                #expect(try (cache.load() == nil) == (step.rawValue >= ResetCheckpoint.beforeTrust.rawValue))
                if shape == "bytes" { try await verifyReopen(root, after: step) }
                else {
                    let reopen = fixture(root)
                    if step != .afterSwap {
                        #expect(await reopen.recoveryStatus().problem == .damaged(.trustAndRegistrations))
                        try await reopen.reset(reopen.requestReset(scene: UUID()) { _ in true })
                    }
                    #expect(await fixture(root).currentEpochs() == [:])
                }
            }
        }
    }
    #endif
}
