import Foundation
import Synchronization
import Testing
@testable import Drafts

@Test func oneDraftWriterForTwoWindows() async throws {
    let lab = try await Lab()
    let owners = DraftOwners()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let count = Mutex(0)
    let open: @Sendable () throws -> DraftStore = {
        try owners.open(directory: root, installation: lab.installation) { _ in
            count.withLock { $0 += 1 }
            return lab.restart(try DraftFolder(root))
        }
    }
    async let left = open()
    async let right = open()
    let (a, b) = try await (left, right)
    #expect(a === b)
    #expect(count.withLock { $0 } == 1)
    _ = try await a.put(lab.x)
    let older = try await a.load(lab.x, path: path).generation
    let current = try await b.load(lab.x, path: path).generation
    async let accepted = b.store(edit(2, "current"), generation: current)
    await #expect(throws: DraftError.stale) { try await a.store(edit(3, "old window"), generation: older) }
    _ = try await accepted
    #expect(try await b.load(lab.x, path: path).draft?.edit == edit(2, "current"))
}

@Test func openingAnotherWindowKeepsActiveDraftStaging() async throws {
    let lab = try await Lab()
    let owners = DraftOwners()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let writer = try owners.open(directory: root, installation: lab.installation) { _ in
        lab.restart(try DraftFolder(root) { step in
            if step == .partial {
                _ = try owners.open(directory: root, installation: lab.installation) { _ in
                    lab.restart(try DraftFolder(root))
                }
            }
        })
    }
    _ = try await writer.put(lab.x)
    #expect(try await writer.load(lab.x, path: path).draft?.edit == edit())
}

@Test func editorMovesToFreshWriterAndKeepsKnownUncertainty() async throws {
    let lab = try await Lab()
    let owners = DraftOwners()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let id = Mutex(lab.installation)
    let open: @Sendable () throws -> DraftStore = {
        try owners.open(directory: directory, installation: id.withLock { $0 }) { installation in
            try DraftStore.open(directory: directory, installation: installation) {
                guard installation == id.withLock({ $0 }) else { throw DraftError.unavailableNow }
                return [(Data(repeating: 3, count: 32), Data(repeating: 4, count: 32))]
            }
        }
    }
    let old = try open()
    let visit = try await old.load(lab.x, path: path)
    let editor = (text: edit(5, "in memory"), uncertain: true)
    var events = owners.changes(directory: directory).makeAsyncIterator()
    let next = UUID()
    try await owners.separate(directory: directory) { id.withLock { $0 = next }; return next }
    #expect(await events.next() == next)
    let fresh = try open()
    #expect(fresh !== old)
    await #expect(throws: DraftError.unavailableNow) { try await old.store(editor.text, generation: visit.generation) }
    let visitAfterRepair = try await fresh.resumeAfterSeparation(lab.x, path: path, edit: editor.text,
                                                                 knownUncertain: editor.uncertain)
    #expect(try await fresh.load(lab.x, path: path).draft?.edit == editor.text)
    #expect(visitAfterRepair.saveBlocked)
    await #expect(throws: DraftError.stale) {
        try await fresh.resumeAfterSeparation(lab.x, path: path, edit: edit(6), knownUncertain: false)
    }
}

/// The process stopped a separation in the middle, and the next opening finishes it. The other windows know.
@Test func finishingASeparationTellsTheOtherWindows() async throws {
    struct Stopped: Error {}
    let lab = try await Lab()
    let owners = DraftOwners()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let id = Mutex(lab.installation)
    let open: @Sendable () throws -> DraftStore = {
        try owners.open(directory: root, installation: id.withLock { $0 }) { _ in lab.restart(try DraftFolder(root)) }
    }
    let old = try open()
    let told = Mutex<[UUID]>([])
    let events = owners.changes(directory: root)
    let listening = Task { for await id in events { told.withLock { $0.append(id) } } }
    defer { listening.cancel() }
    let next = UUID()
    await #expect(throws: Stopped.self) {
        try await owners.separate(directory: root) { id.withLock { $0 = next }; throw Stopped() }
    }
    #expect(try open() !== old)
    for _ in 0..<1000 where told.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(1)) }
    #expect(try open() !== old)
    try await Task.sleep(for: .milliseconds(20))
    #expect(told.withLock { $0 } == [next])
}

/// The second window is refused, and the first one keeps writing.
@Test func aRefusedResumeLeavesTheFirstWindowAlone() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let first = try await store.resumeAfterSeparation(lab.x, path: path, edit: edit(5, "first"), knownUncertain: false)
    await #expect(throws: DraftError.stale) {
        try await store.resumeAfterSeparation(lab.x, path: path, edit: edit(6, "second"), knownUncertain: false)
    }
    try await store.store(edit(7, "first again"), generation: first.generation)
    #expect(try await store.load(lab.x, path: path).draft?.edit == edit(7, "first again"))
}
