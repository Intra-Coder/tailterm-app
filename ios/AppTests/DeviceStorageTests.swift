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
        return DeviceStorage(root: root, service: "test.tailterm.fixture." + UUID().uuidString, unlocked: { true })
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
        let base = try isolated()
        let armed = LockedFlag(false)
        let storage = DeviceStorage(root: base.root, service: base.vault.service, unlocked: { true },
                                    markerOperation: { step in
            if step == .syncDirectory && armed.value { armed.value = false; throw StorageFailure.save }
        })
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
        armed.value = true
        await #expect(throws: TrustError.writeFailed) { try await owner.verifySeed(attempt, key: key) { _ in true } }
        #expect(!FileManager.default.fileExists(atPath: storage.url("trust").path))
        let ticket = try await owner.verifySeed(attempt, key: key, retry: true) { _ in true }
        let raw = Data(key.bytes).base64EncodedString()
        let json = """
        {"Self":{},"Peer":{"x":{"DNSName":"sentinel.lab.ts.net.","OS":"linux","sshHostKeys":["ssh-ed25519 \(raw)"]},
          "y":{"DNSName":"bad.lab.ts.net.","OS":"linux","sshHostKeys":["broken"]}}}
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
        try await independentRepairs(storage, owner: owner)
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
    func independentRepairs(_ storage: DeviceStorage, owner: TrustStore) async throws {
        let manual = Data([13])
        let ledger = Data([17])
        try DurableFile.replace(manual, at: storage.url("manual"))
        try DurableFile.replace(ledger, at: storage.url("draft-ledger"))
        try DurableFile.replace(Data([9]), at: storage.url("trust"))
        let grant = try await owner.requestReset(scene: UUID()) {
            $0.scope == .trust && $0.manual == .damaged && $0.drafts == .damaged
        }
        try await owner.reset(grant)
        #expect(try Data(contentsOf: storage.url("manual")) == manual)
        #expect(try Data(contentsOf: storage.url("draft-ledger")) == ledger)
        let trust = try Data(contentsOf: storage.url("trust"))
        do { _ = try storage.manualNames.load(); Issue.record("missing damage") }
        catch let evidence as ManualDamage { try storage.manualNames.replace(evidence, with: "synthetic") }
        #expect(try Data(contentsOf: storage.url("trust")) == trust)
        #expect(try Data(contentsOf: storage.url("draft-ledger")) == ledger)
        let repaired = try Data(contentsOf: storage.url("manual"))
        try await storage.separateDrafts { true }
        #expect(try Data(contentsOf: storage.url("trust")) == trust)
        #expect(try Data(contentsOf: storage.url("manual")) == repaired)
    }

    func draftSurvivesBothResets(_ storage: DeviceStorage, owner: TrustStore, attempt: TrustAttempt) async throws {
        let scope = DraftScope(attempt)
        let path = Data("/example".utf8)
        let draft = try storage.drafts()
        let edit = Edit(text: "synthetic note", crlf: false, finalNewline: false,
                        base: Version(size: 0, seconds: nil, sha256: Data(repeating: 0, count: 32)), revision: 1)
        async let left = storage.drafts()
        async let right = storage.drafts()
        let windows = try await (left, right)
        #expect(windows.0 === draft && windows.1 === draft)
        let obsolete = try await windows.0.load(scope, path: path)
        let opening = try await windows.1.load(scope, path: path)
        await #expect(throws: DraftError.stale) {
            try await windows.0.store(edit, generation: obsolete.generation)
        }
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
            let consent = try await owner.requestReset(scene: UUID()) { $0.scope == scopeToReset }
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
        #expect(throws: DraftJournal.Damage.self) { try storage.reopen().drafts() }
        #expect(storage.draftStatus == .damaged)
        await #expect(throws: TrustError.declined) { try await storage.separateDrafts { false } }
        let previous = try JSONDecoder().decode(DraftLedger.self, from: ledger)
        try await storage.separateDrafts { true }
        #expect(storage.draftStatus == .intact)
        let next = try storage.drafts()
        #expect(next !== draft)
        await #expect(throws: DraftError.unavailableNow) { try await draft.load(scope, path: path) }
        let visit = try await next.load(scope, path: path)
        try await next.store(edit, generation: visit.generation)
        let fresh = try JSONDecoder().decode(DraftLedger.self, from: Data(contentsOf: storage.url("draft-ledger")))
        #expect(fresh.installation != previous.installation)
        #expect(try storage.vault.read(previous.installation.uuidString + ".1.content") != nil)
        let reopened = try storage.reopen().drafts()
        #expect(try await reopened.load(scope, path: path).draft?.edit == edit)
    }
}

private extension DeviceStorage {
    func reopen(fail: LockedFlag = LockedFlag(false), sync: LockedFlag = LockedFlag(false), fault: DurableFile.Step? = nil) -> DeviceStorage {
        DeviceStorage(root: root, service: vault.service, unlocked: unlocked, owners: DraftOwners(), operation: { step in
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

    @Test func anUnfinishedFolderIsFinishedByTheNextAttempt() throws {
        let base = try isolated()
        defer { clean(base) }
        let attempts = Mutex(0)
        func open() -> DeviceStorage {
            DeviceStorage(root: base.root, service: base.vault.service, unlocked: { true }, settling: {
                if attempts.withLock({ $0 += 1; return $0 }) == 1 { throw StorageFailure.save }
            })
        }
        let storage = open()
        #expect(throws: StorageFailure.save) { try storage.prepare() }
        #expect(FileManager.default.fileExists(atPath: base.root.path))
        try storage.prepare()
        try storage.prepare()
        #expect(attempts.withLock { $0 } == 2)
        // A process that ended in the middle leaves the same folder.
        try open().prepare()
        #expect(attempts.withLock { $0 } == 3)
    }

    /// Locking in the middle stops at the last moment before the file in use changes.
    @Test func lockingInTheMiddleOfAWriteChangesNothing() throws {
        let base = try isolated()
        defer { clean(base) }
        let unlocked = LockedFlag(true)
        let armed = LockedFlag(false)
        let lock: @Sendable (DurableFile.Step) -> Void = { step in
            if step == .syncFile && armed.value { armed.value = false; unlocked.value = false }
        }
        func open(preparing: @escaping @Sendable () -> Void = {}) -> DeviceStorage {
            DeviceStorage(root: base.root, service: base.vault.service, unlocked: { unlocked.value }, owners: DraftOwners(),
                          markerOperation: lock, settling: preparing, operation: lock)
        }
        let first = open(preparing: { unlocked.value = false })
        // The folder is still not ready, so the next attempt starts over.
        for _ in 0..<2 {
            #expect(throws: (any Error).self) { try first.prepare() }
            #expect(!unlocked.value)
            unlocked.value = true
        }

        // The mark of a new installation.
        armed.value = true
        #expect(throws: (any Error).self) { try open().read() }
        #expect(!unlocked.value && !FileManager.default.fileExists(atPath: base.url("installation").path))
        unlocked.value = true

        // The trust itself.
        let storage = open()
        try storage.replace(Data([1]))
        let bytes = try Data(contentsOf: base.url("trust"))
        armed.value = true
        #expect(throws: DurableFile.Failure.unchanged) { try storage.replace(Data([2])) }
        #expect(try Data(contentsOf: base.url("trust")) == bytes)
        unlocked.value = true
        #expect(try open().read().record == .verified(Data([1])))
    }

    /// An old mark beside a good trust file is damage. An interrupted reset does not make it good.
    @Test func anInterruptedResetNeverBringsTheOldIdentitiesBack() throws {
        let storage = try isolated()
        defer { clean(storage) }
        _ = try storage.read()
        let mark = try Data(contentsOf: storage.url("installation"))
        try storage.replace(Data([1]))
        try mark.write(to: storage.url("installation"))
        #expect(try storage.reopen().read().record == .damaged)
        #expect(throws: DurableFile.Failure.unchanged) { try storage.reopen(fault: .rename).replace(Data([2])) }
        #expect(try storage.reopen().read().record == .damaged)
        try storage.reopen().replace(Data([2]))
        #expect(try storage.reopen().read().record == .verified(Data([2])))
    }

    /// One slow storage per core, and the other tasks still run. Spinning, not sleeping, as the slow disks of Machines.
    @Test(arguments: [false, true])
    func aSlowSeparationLeavesTheRestOfTheAppRunning(_ afterTheAnswer: Bool) async throws {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let holding = Atomic(0), free = LockedFlag(false), late = LockedFlag(false)
        var devices: [(DeviceStorage, LockedFlag)] = []
        defer { for (device, _) in devices { clean(device) } }
        for _ in 0..<cores {
            let slow = LockedFlag(false)
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let device = DeviceStorage(root: root, service: "test.tailterm." + UUID().uuidString, unlocked: {
                guard slow.value else { return true }
                holding.add(1, ordering: .relaxed)
                let end = ContinuousClock.now + .seconds(10)
                while !free.value {
                    if ContinuousClock.now > end { late.value = true; break }
                    sched_yield()
                }
                slow.value = false
                return true
            }, owners: DraftOwners())
            try device.prepare()
            try Data([0]).write(to: device.url("draft-ledger"))
            slow.value = !afterTheAnswer
            devices.append((device, slow))
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (device, slow) in devices {
                group.addTask {
                    try await device.separateDrafts {
                        if afterTheAnswer { slow.value = true }
                        return true
                    }
                }
            }
            while holding.load(ordering: .relaxed) < cores { await Task.yield() }
            free.value = true
            try await group.waitForAll()
        }
        #expect(!late.value)
        for (device, _) in devices { #expect(device.draftStatus == .intact) }
    }

    /// What Options asks when it opens, with as many slow disks as threads that the tasks share: whether
    /// there are drafts, which ones, and once more to erase.
    @Test(.timeLimit(.minutes(1)), arguments: ["look", "open", "erase"])
    func readingForRemoverLeavesTheRestOfTheAppRunning(_ step: String) async throws {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let holding = Atomic(0), free = LockedFlag(false), late = LockedFlag(false)
        // How many readings go by before the slow one. Negative: none is slow.
        final class Turns: Sendable { let left = Mutex(-1) }
        var desks: [(device: DeviceStorage, trust: TrustStore, removal: Removal, turns: Turns)] = []
        defer { for desk in desks { clean(desk.device) } }
        for _ in 0..<cores {
            let turns = Turns()
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let device = DeviceStorage(root: root, service: "test.tailterm." + UUID().uuidString, unlocked: {
                let slow = turns.left.withLock { left in
                    defer { if left >= 0 { left -= 1 } }
                    return left == 0
                }
                guard slow else { return true }
                holding.add(1, ordering: .relaxed)
                let end = ContinuousClock.now + .seconds(10)
                while !free.value {
                    if ContinuousClock.now > end { late.value = true; break }
                    sched_yield()
                }
                return true
            }, owners: DraftOwners())
            let trust = TrustStore(adapter: device, directory: root, manual: DeviceStorage.Names(storage: device),
                                   cache: DeviceStorage.Cache(storage: device), unlocked: { true }, hasDrafts: device.hasDrafts)
            let files = PreferenceFiles(root: root.appendingPathComponent("preferences"), device: device)
            let list = MachineList(stores: files.machines(trust: trust), clock: Date.init, query: { _ in nil })
            try await list.addManual("lua")
            if step == "open" {
                let scope = DraftScope(try await trust.begin(for: #require(MachineID("lua")), scene: UUID()))
                let drafts = try device.drafts(), path = Data("/example".utf8)
                let visit = try await drafts.load(scope, path: path)
                try await drafts.store(Edit(text: "synthetic note", crlf: false, finalNewline: false,
                                            base: Version(size: 0, seconds: nil, sha256: Data(repeating: 0, count: 32)), revision: 1),
                                       generation: visit.generation)
            }
            #expect(try device.hasDrafts() == (step == "open"))
            try await desks.append((device, trust, trust.removal(of: #require(MachineID("lua"))), turns))
        }
        // To open the drafts, past the first question, whatever it reads.
        desks[0].turns.left.withLock { $0 = .max }
        _ = try desks[0].device.hasDrafts()
        let calls = step == "open" ? desks[0].turns.left.withLock { .max - $0 } : 0
        desks[0].turns.left.withLock { $0 = -1 }
        #expect(step != "open" || calls > 0)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (device, trust, removal, turns) in desks {
                group.addTask {
                    if step != "erase" { turns.left.withLock { $0 = calls } }
                    let read = try #require(await RemovalDrafts.read(removal, device: device, trust: trust))
                    #expect(read.texts == (step == "open" ? 1 : 0) && read.verifiable)
                    guard step == "erase" else { return }
                    turns.left.withLock { $0 = 0 }
                    try await read.erase()
                }
            }
            while holding.load(ordering: .relaxed) < cores { try await Task.sleep(for: .milliseconds(1)) }
            free.value = true
            try await group.waitForAll()
        }
        #expect(!late.value)
    }

    /// The trust, the list and the drafts have a queue each and one lock for the storage. None waits for the other inside it.
    @Test(.timeLimit(.minutes(1))) func theQueuesShareTheStorageWithoutStopping() async throws {
        let device = try isolated()
        defer { clean(device) }
        let trust = TrustStore(adapter: device, directory: device.root, manual: DeviceStorage.Names(storage: device),
                               cache: DeviceStorage.Cache(storage: device), unlocked: { true }, hasDrafts: device.hasDrafts)
        let files = PreferenceFiles(root: device.root.appendingPathExtension("preferences"), device: device)
        defer { try? FileManager.default.removeItem(at: files.root) }
        let list = MachineList(stores: files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        try await list.addManual("lua")
        let scope = DraftScope(try await trust.begin(for: #require(MachineID("lua")), scene: UUID()))
        let drafts = try device.drafts()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<8 {
                group.addTask { #expect(await trust.recoveryStatus().problem == nil) }
                group.addTask { try await list.addManual("m\(n)") }
                group.addTask {
                    let visit = try await drafts.load(scope, path: Data("/\(n)".utf8))
                    #expect(visit.draft == nil)
                }
                group.addTask { await trust.protectedDataDidChange() }
            }
            try await group.waitForAll()
        }
        #expect(await list.state.machines.count == 9)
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
    @Test func startupRetriesOnlyOnAvailableEvents() async {
        let tries = Mutex(0)
        var count: Int { tries.withLock { $0 } }
        // The folder is never created, so nothing here asks for the trust of the process.
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let composition = DeviceComposition(arguments: [], support: support, service: "test.tailterm." + UUID().uuidString)
        let events = DeviceEvents(available: { true }, composition: composition) {
            tries.withLock { $0 += 1 }
            throw StorageFailure.load
        }
        await events.start()
        await events.start()
        #expect(events.preparation == .unavailable(.other))
        #expect(!events.locked)
        #expect(count == 1)
        #expect(composition.availability.value)
        await events.changed(locking: true)?.value
        #expect(count == 1)
        #expect(events.locked)
        #expect(!composition.availability.value)
        await events.changed()?.value
        #expect(count == 2)
        events.retry()
        await events.start()
        #expect(count == 3)
    }
}

extension DeviceStorageTests {
    @Test(arguments: [true, false])
    func recoverOnlyDamagedManualFile(_ lostKey: Bool) throws {
        let storage = try isolated()
        defer { clean(storage) }
        _ = try storage.read()
        let names = storage.manualNames
        try names.save(["synthetic-original"])
        #expect(try storage.reopen().manualNames.load() == ["synthetic-original"])
        let path = storage.url("manual")
        if lostKey { try storage.vault.remove("local.manual") }
        else {
            var bytes = try Data(contentsOf: path)
            bytes[bytes.startIndex] ^= 1
            try DurableFile.replace(bytes, at: path)
        }
        let original = try Data(contentsOf: path)
        let marker = try Data(contentsOf: storage.url("installation"))
        do { _ = try names.load(); Issue.record("expected manual damage") }
        catch let evidence as ManualDamage {
            try names.replace(evidence, with: "synthetic-new")
            #expect(throws: TrustError.stale) { try names.replace(evidence, with: "late") }
        }
        let copy = try #require(try FileManager.default.contentsOfDirectory(at: storage.url("manual-recovery"),
                                                                        includingPropertiesForKeys: nil).first)
        #expect(try Data(contentsOf: copy) == original)
        #expect(try Data(contentsOf: storage.url("installation")) == marker)
        #expect(try storage.reopen().manualNames.load() == ["synthetic-new"])
    }
}
