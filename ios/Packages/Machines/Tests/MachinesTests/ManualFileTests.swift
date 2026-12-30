import Foundation
import Machines
import Testing

@Test func manualDamageRequiresProofAndPreservesOriginal() throws {
    let root = try recoveryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = ManualFile(root: root)
    let original = Data(repeating: 7, count: 32)
    try original.write(to: file.path)
    let damaged = ManualDamage(identity: original)
    for _ in 0..<3 {
        #expect(throws: StorageFailure.load) { try file.read { _ in throw StorageFailure.load } }
    }
    #expect(throws: damaged) { try file.read { _ in nil } }
    #expect(throws: damaged) { try file.read { _ in Data([1]) } }
    // Authentic, but nothing the list could have saved.
    for text in [#"["ok","ok"]"#, #"["not a name"]"#] {
        #expect(throws: damaged) { try file.read { _ in Data(text.utf8) } }
    }
    #expect(try file.read { _ in Data("[\"ok\"]".utf8) } == ["ok"])
    #expect(throws: TrustError.stale) {
        try file.replace(damaged, open: { _ in Data("[]".utf8) }, write: { Issue.record("stale") })
    }
    #expect(throws: StorageFailure.save) {
        try file.replace(damaged, open: { _ in nil }, write: { throw StorageFailure.save })
    }
    #expect(try Data(contentsOf: file.path) == original)
    try file.replace(damaged, open: { _ in nil }, write: { try Data([2]).write(to: file.path) })
    let folder = root.appendingPathComponent("manual-recovery")
    for item in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
        #expect(try Data(contentsOf: item) == original)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    #expect(throws: ManualDamage(identity: Data([2]))) { try file.read { _ in throw StorageFailure.load } }
}
