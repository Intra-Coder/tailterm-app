import Foundation
import Machines
import Testing

struct DraftRepairTests {
    @Test(arguments: DraftJournal.Step.allCases)
    func interruptedSeparationPreservesEveryByte(_ stop: DraftJournal.Step) async throws {
        let root = try recoveryFolder()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let journal = DraftJournal(root: root)
        try fm.createDirectory(at: journal.folder, withIntermediateDirectories: false)
        try Data([1]).write(to: journal.folder.appendingPathComponent("one.draft"))
        try Data([2]).write(to: journal.folder.appendingPathComponent("two.staging"))
        let old = try #require(try journal.damage())
        try Data([3]).write(to: journal.path)
        #expect(throws: TrustError.stale) { try journal.separate(old) }
        let damage = try #require(try journal.damage())
        #expect(throws: StorageFailure.save) {
            try journal.separate(damage) { if $0 == stop { throw StorageFailure.save } }
        }
        let reopened = DraftJournal(root: root)
        let next = try reopened.open()
        #expect(try reopened.open() == next)
        #expect(try reopened.hasTraces())
        let owner = TrustStore(adapter: TrustMemory(), directory: root, manual: Memory<[String]>(),
                               unlocked: { true }, hasDrafts: { try reopened.hasTraces() })
        try await owner.reset(owner.requestReset(scene: UUID()) { $0.scope == .trustAndRegistrations })
        let archive = root.appendingPathComponent("draft-recovery").appendingPathComponent(next.installation.uuidString)
        #expect(try Data(contentsOf: archive.appendingPathComponent("ledger")) == Data([3]))
        #expect(try Data(contentsOf: archive.appendingPathComponent("drafts/one.draft")) == Data([1]))
        #expect(try Data(contentsOf: archive.appendingPathComponent("drafts/two.staging")) == Data([2]))
        #expect(try !DraftFootprint.exists(in: journal.folder))
        #expect(throws: TrustError.stale) { try reopened.separate(damage) }
    }

    @Test func listingFailureNeverGrantsSeparation() throws {
        let root = try recoveryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = DraftJournal(root: root)
        try Data([1]).write(to: journal.folder)
        #expect(throws: StorageFailure.load) { try journal.damage() }
        #expect(throws: StorageFailure.load) { try journal.open() }
        #expect(!FileManager.default.fileExists(atPath: journal.path.path))
    }
}
