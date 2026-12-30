import Foundation
import Security
import Synchronization
@testable import Machines
import Drafts
import Testing
@testable import Tailterm

/// All test cases own a distinct synthetic Keychain service and directory.
struct DeviceStorageTests {
    #if DEBUG && targetEnvironment(simulator)
    private final class Requests: Sendable {
        let complete = Mutex<Set<UInt64>>([])
    }
    private let requests = Requests()
    private var observe: @Sendable (UInt64, Bool) -> Void {
        { [requests] inode, complete in
            requests.complete.withLock { ids in
                if complete { ids.insert(inode) } else { ids.remove(inode) }
            }
        }
    }
    #endif
    private func isolated() throws -> DeviceStorage {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return DeviceStorage(root: root, service: "test.tailterm." + UUID().uuidString, unlocked: { true })
    }

    private func clean(_ storage: DeviceStorage) {
        try? storage.vault.remove()
        try? FileManager.default.removeItem(at: storage.root)
    }

    @Test func encryptedTrustContract() async throws {
        #if DEBUG && targetEnvironment(simulator)
        try await DurableFile.$protectionRequest.withValue(observe) { try await exerciseContract() }
        #else
        try await exerciseContract()
        #endif
    }

    private func exerciseContract() async throws {
        let storage = try isolated()
        defer { clean(storage) }
        _ = try storage.drafts()
        // Its own trust: the one of the process belongs to PreferenceTests.
        let owner = TrustStore(adapter: storage, directory: storage.root, manual: DeviceStorage.Names(storage: storage),
                               cache: DeviceStorage.Cache(storage: storage), unlocked: storage.unlocked,
                               hasDrafts: storage.hasDrafts)
        let id = try #require(MachineID("source"))
        let attempt = try await owner.begin(for: id, scene: UUID())
        let prefix: [UInt8] = [0,0,0,11] + Array("ssh-ed25519".utf8) + [0,0,0,32]
        let key = try #require(HostKeyBlob(prefix + Array(repeating: 3, count: 32)))
        let ticket = try await owner.verifySeed(attempt, key: key) { _ in true }
        let raw = Data(key.bytes).base64EncodedString()
        let json = """
        {"Self":{},"Peer":{"x":{"DNSName":"sentinel.lab.","OS":"linux","sshHostKeys":["ssh-ed25519 \(raw)"]},
          "y":{"DNSName":"bad.lab.","OS":"linux","sshHostKeys":["broken"]}}}
        """
        try await owner.commit(DiscoveryCandidate(json, from: id, ticket: ticket), ticket: ticket)
        let next = try await owner.verifySeed(attempt, key: key) { _ in true }
        let mismatch = Data(prefix + Array(repeating: 4, count: 32)).base64EncodedString()
        let updated = json.replacingOccurrences(of: raw, with: mismatch)
        try await owner.commit(DiscoveryCandidate(updated, from: id, ticket: next), ticket: next)
        guard case .present(let snapshot) = await owner.state(),
              case .verified(let sample) = try storage.reopen().read().record else {
            Issue.record("missing authenticated snapshot")
            return
        }
        #expect(!snapshot.alerts.isEmpty && !snapshot.pins.isEmpty && !snapshot.malformed.isEmpty)
        let epochs = try Data(contentsOf: storage.url("registrations/epochs"))
        #expect(epochs.range(of: Data("sentinel".utf8)) == nil)
        #expect(epochs.range(of: Data("source".utf8)) == nil)
        let opened = try storage.reopen().openRegistrations(epochs)
        let reopenedEpochs = try #require(opened)
        #expect(reopenedEpochs.range(of: Data("sentinel".utf8)) != nil)
        let url = storage.url("trust")
        let bytes = try Data(contentsOf: url)
        #expect(bytes.range(of: Data("sentinel".utf8)) == nil)
        #expect(bytes.range(of: Data(key.bytes)) == nil)
        try await draftSurvivesBothResets(storage, owner: owner, attempt: attempt)
        let fail = LockedFlag(false)
        let sync = LockedFlag(false)
        try TrustAdapterContract.verify(sample: sample, emptyRecord: Data([7]), prepare: { fixture in
            try storage.prepare(fixture, fail: fail, sync: sync)
        }, reopen: { storage.reopen(fail: fail, sync: sync) })
    }

    @Test func replacementsProtectEveryNewFileAndSignalPostRename() throws {
        #if DEBUG && targetEnvironment(simulator)
        try DurableFile.$protectionRequest.withValue(observe) { try exerciseReplacements() }
        #else
        try exerciseReplacements()
        #endif
    }

    private func exerciseReplacements() throws {
        let storage = try isolated()
        defer { clean(storage) }
        for byte: UInt8 in [1, 2] {
            #if DEBUG && targetEnvironment(simulator)
            requests.complete.withLock { $0.removeAll() }
            #endif
            try storage.replace(Data([byte]))
            try checkProtection(storage.url("trust"))
            // The marker is unchanged on subsequent trust-only writes.
            if byte == 1 { try checkProtection(storage.url("installation")) }
        }
        let failing = storage.reopen(fault: .syncDirectory)
        #expect(throws: DurableFile.Failure.published) { try failing.replace(Data([3])) }
        #expect(try storage.reopen().read().record == .verified(Data([3])))
    }

    private func checkProtection(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #if DEBUG && targetEnvironment(simulator)
        // The simulator need not report or enforce an iOS protection class.
        // Match the request to the actual inode published by rename.
        let inode = try #require((attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
        let requested = requests.complete.withLock { $0.contains(inode) }
        #expect(requested)
        print("Simulator reports complete protection: \(attributes[.protectionKey] as? FileProtectionType == .complete)")
        #else
        #expect(attributes[.protectionKey] as? FileProtectionType == .complete)
        #endif
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
}

private extension DeviceStorageTests {
    func draftSurvivesBothResets(_ storage: DeviceStorage, owner: TrustStore, attempt: TrustAttempt) async throws {
        let scope = DraftScope(attempt)
        let path = Data("/example".utf8)
        let draft = try storage.drafts()
        let edit = Edit(text: "synthetic note", crlf: false, finalNewline: false,
                        base: Version(size: 0, seconds: nil, sha256: Data(repeating: 0, count: 32)), revision: 1)
        let opening = try await draft.load(scope, path: path)
        try await draft.store(edit, generation: opening.generation)
        let ledger = try Data(contentsOf: storage.url("draft-ledger"))
        // The text and key generations remain usable even when the trust
        // container itself cannot be read, independently of a later reset.
        let trust = storage.url("trust")
        try FileManager.default.removeItem(at: trust)
        try FileManager.default.createDirectory(at: trust, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try storage.read() }
        let independent = try storage.reopen().drafts()
        #expect(try await independent.load(scope, path: path).draft?.edit == edit)
        try FileManager.default.removeItem(at: trust)
        for scopeToReset in [ResetScope.trust, .trustAndRegistrations] {
            try Data([1]).write(to: storage.url("trust"))
            if scopeToReset == .trustAndRegistrations {
                try Data([1]).write(to: storage.url("registrations/epochs"))
            }
            let consent = try await owner.requestReset(scene: UUID()) { $0 == scopeToReset }
            try await owner.reset(consent)
            #expect(try Data(contentsOf: storage.url("draft-ledger")) == ledger)
            let reopened = try storage.reopen().drafts()
            #expect(try await reopened.load(scope, path: path).draft?.edit == edit)
            try checkProtection(storage.url("registrations/epochs"))
            if scopeToReset == .trustAndRegistrations {
                let copies = try FileManager.default.contentsOfDirectory(at: storage.url("recovery"),
                                                                          includingPropertiesForKeys: nil)
                try checkProtection(#require(copies.first))
            }
        }
        try FileManager.default.removeItem(at: storage.url("draft-ledger"))
        #expect(throws: (any Error).self) { try storage.reopen().drafts() }
    }
}

private extension DeviceStorage {
    func reopen(fail: LockedFlag = LockedFlag(false), sync: LockedFlag = LockedFlag(false), fault: DurableFile.Step? = nil) -> DeviceStorage {
        DeviceStorage(root: root, service: vault.service, unlocked: unlocked, operation: { step in
            if step == .syncDirectory && sync.value {
                sync.value = false
                throw StorageFailure.save
            }
            if (step == .rename && fail.value) || step == fault { throw StorageFailure.save }
        })
    }

    func prepare(_ fixture: TrustAdapterContract.Fixture, fail: LockedFlag, sync: LockedFlag) throws {
        if fixture == .failNextWrite { fail.value = true; return }
        fail.value = false
        if fixture == .failDirectorySync { sync.value = true; return }
        if fixture == .differentDamage {
            // Keep the installation and key unchanged so that an identity
            // derived from the marker alone fails the contract.
            try Data([3]).write(to: url("trust"))
            return
        }
        try? FileManager.default.removeItem(at: root)
        try vault.remove()
        switch fixture {
        case .missing: break
        case .inaccessible: try Data([0]).write(to: root)
        case .valid: try replace(Data([1]))
        case .damaged, .differentDamage:
            try replace(Data([1]))
            try Data([fixture == .damaged ? 2 : 3]).write(to: url("trust"))
        case .missingMarker:
            try replace(Data([1]))
            try FileManager.default.removeItem(at: url("installation"))
        case .lostKey:
            try replace(Data([1]))
            try vault.remove()
        case .foreign:
            try replace(Data([1]))
            let old = try Data(contentsOf: url("trust"))
            try FileManager.default.removeItem(at: root)
            try replace(Data([2]))
            try old.write(to: url("trust"))
        case .tampered:
            try replace(Data([1]))
            var bytes = try Data(contentsOf: url("trust"))
            bytes[bytes.count - 1] ^= 1
            try bytes.write(to: url("trust"))
        case .failNextWrite, .failDirectorySync: break
        }
    }
}

extension DeviceStorageTests {
    @Test func reinstallAndMissingMarkerLeaveDifferentEvidence() throws {
        let adapter = try isolated()
        defer { clean(adapter) }
        let old = try adapter.vault.create("orphan")
        #expect(old.count == 32)
        _ = try adapter.drafts()
        #expect(try adapter.vault.read("orphan") == nil)
        #expect(try adapter.reopen().read().record == .missing)
        try adapter.replace(Data([4]))
        try FileManager.default.removeItem(at: adapter.url("trust"))
        #expect(try adapter.reopen().read().record == .damaged)
        try FileManager.default.removeItem(at: adapter.url("installation"))
        #expect(try adapter.reopen().read().record == .damaged)
    }

    @Test func keychainClassIsLocalAndUnlockedOnly() throws {
        let storage = try isolated()
        defer { clean(storage) }
        try storage.replace(Data([8]))
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: storage.vault.service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny, kSecReturnAttributes as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        try #require(status == errSecSuccess)
        let attributes = try #require(result as? [String: Any])
        #expect(attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        #expect(attributes[kSecAttrSynchronizable as String] as? Bool != true)
    }

    @Test func lockedStorageDoesNotCreateAnInstallation() throws {
        let base = try isolated()
        defer { clean(base) }
        let locked = DeviceStorage(root: base.root, service: base.vault.service, unlocked: { false })
        #expect(throws: (any Error).self) { try locked.read() }
        #expect(throws: (any Error).self) { try locked.drafts() }
        #expect(!FileManager.default.fileExists(atPath: base.root.path))
    }
}

extension DeviceStorageTests {
    @MainActor
    @Test func startupRetriesOnlyOnAvailableEvents() {
        var count = 0
        // The folder is never created, so nothing here asks for the trust of the process.
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let composition = DeviceComposition(arguments: [], support: support, service: "test.tailterm." + UUID().uuidString)
        let events = DeviceEvents(available: { true }, composition: composition) {
            count += 1
            throw StorageFailure.load
        }
        events.start()
        events.start()
        #expect(count == 1)
        #expect(composition.availability.value)
        events.changed(locking: true)
        #expect(count == 1)
        #expect(!composition.availability.value)
        events.changed()
        #expect(count == 2)
        events.retry()
        #expect(count == 3)
    }
}
