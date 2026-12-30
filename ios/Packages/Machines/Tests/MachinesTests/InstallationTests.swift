import Foundation
import Machines
import Synchronization
import Testing

struct InstallationTests {
    @Test(arguments: InstallationPhase.allCases, [false, true])
    func installationMatrix(_ phase: InstallationPhase, _ record: Bool) {
        let expected: InstallationDecision
        switch (phase, record) {
        case (.never, false), (.writing, false): expected = .clean
        case (.writing, true): expected = .finish
        case (.written, true): expected = .open
        default: expected = .damage
        }
        #expect(InstallationDecision.decide(phase, record: record, traces: true) == expected)
    }

    @Test func missingMarkerRequiresProvedCleanRoot() throws {
        #expect(InstallationDecision.decide(nil, record: false, traces: false) == .initialize)
        #expect(InstallationDecision.decide(nil, record: true, traces: false) == .damage)
        #expect(InstallationDecision.decide(nil, record: false, traces: true) == .damage)
    }

    @Test func footprintIgnoresOnlyUnpublishedDrafts() throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("drafts")
        #expect(try !DraftFootprint.exists(in: folder))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(try !DraftFootprint.exists(in: folder))
        try Data().write(to: folder.appendingPathComponent("a.staging"))
        #expect(try !DraftFootprint.exists(in: folder))
        try Data([0]).write(to: folder.appendingPathComponent("a.draft"))
        #expect(try DraftFootprint.exists(in: folder))
        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        #expect(throws: (any Error).self) { try DraftFootprint.exists(in: folder) }
    }
}

extension InstallationTests {
    @Test func generationReservedBeforeKeyCreationAndNeverReused() throws {
        var ledger = DraftLedger()
        var saved = ledger
        var keys: [String: Data] = [:]
        var created: [String] = []
        func read(_ name: String) throws -> Data? { keys[name] }
        func create(_ name: String) throws -> Data {
            #expect(saved.last > 0)
            created.append(name)
            let key = Data(repeating: UInt8(created.count), count: 32)
            keys[name] = key
            return key
        }
        let first = try ledger.resolve(save: { saved = $0 }, read: read, create: create)
        #expect(first.count == 1)
        keys[created[0]] = nil
        let previous = saved
        #expect(throws: (any Error).self) {
            try ledger.resolve(save: { saved = $0 }, read: { _ in throw StorageFailure.load }, create: create)
        }
        #expect(saved == previous && created.count == 2)
        #expect(throws: (any Error).self) {
            try ledger.resolve(save: { saved = $0 }, read: read, create: { _ in throw StorageFailure.save })
        }
        #expect(saved.last == 2)
        var reopened = saved
        let result = try reopened.resolve(save: { saved = $0 }, read: read, create: create)
        #expect(saved.last == 3 && result.count == 3)
        #expect(result[0].index == nil && result[0].content == first[0].content)
        #expect(result[1].index == nil && result[1].content == nil)
        #expect(result[2].index != nil && result[2].content != nil)
        #expect(Set(created).count == created.count)
        #expect(saved.installation == previous.installation)
    }

    @Test func proofOfMissingKeyRequiresBothProtectedReads() throws {
        for failure in 0...2 {
            var reads = 0
            let probe = {
                defer { reads += 1 }
                if reads == failure { throw StorageFailure.load }
            }
            if failure == 2 {
                let key = try provenKey(probe: probe, query: { nil })
                #expect(key == nil)
            } else {
                #expect(throws: (any Error).self) { try provenKey(probe: probe, query: { nil }) }
            }
        }
        #expect(throws: (any Error).self) {
            try provenKey(probe: {}, query: { throw StorageFailure.load })
        }
    }
}
