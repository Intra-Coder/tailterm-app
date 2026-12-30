import Foundation
import Synchronization
import Testing
@testable import Drafts

@Test func registrationReturnsDuringDiscard() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    _ = try await store.put(lab.x)
    let saved = try #require(try await store.savedDrafts(current: [:]).first)
    let active = Mutex(false)
    await #expect(throws: DraftError.stale) {
        try await store.discardSaved(saved, current: {
            active.withLock { $0 } ? [lab.x.machine: lab.x.epoch] : [:]
        }, confirm: { _ in active.withLock { $0 = true }; return true })
    }
    #expect(try await store.load(lab.x, path: path).draft?.edit == edit())
}

@Test func oldUnreadableRemainder() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    _ = try await store.put(lab.x)
    let current = try await Lab.scope(name)
    _ = try await store.put(current)
    lab.keys.withLock { $0.content[1] = .lost }
    let remainder = try await store.removeAll(current)
    #expect(remainder.unattributed == 1 && remainder.otherEpochs == 0)
    #expect(try await store.unreadableCopies().count == 1)
}

@Test func rejectLinkedFolder() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let target = root.appendingPathComponent("target")
    let link = root.appendingPathComponent("link")
    try manager.createDirectory(at: target, withIntermediateDirectories: true)
    try manager.setAttributes([.posixPermissions: 0o750], ofItemAtPath: target.path)
    try manager.createSymbolicLink(at: link, withDestinationURL: target)
    #expect(throws: DraftError.storage) { try DraftFolder(link) }
    #expect(try manager.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o750)
}

@Test func recoveryComparesSentBytes() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let original = edit(1, "a\nb")
    let generation = try await store.put(lab.x, path, original)
    let hash = try Platform.digest(Data("a\r\nb".utf8))
    let ref = try await store.beginSave(original, destination: target, host: host, sentHash: hash, generation: generation)
    try await store.markPublishing(ref, generation: generation)
    #expect(try await store.savedDrafts(current: [:]).first?.differsFromSent == false)
    try await store.store(edit(2, "later"), generation: generation)
    #expect(try await store.savedDrafts(current: [:]).first?.differsFromSent == true)
    try await store.store(edit(3, "a\nb"), generation: generation)
    #expect(try await store.savedDrafts(current: [:]).first?.differsFromSent == false)
}
