import Foundation
import Synchronization
import Testing
@testable import Drafts

/// Holds every write without sleeping. The system then cannot take the thread
/// for a blocked one and lend another, which would hide a store on the pool.
private final class SlowDisk: DraftDisk {
    let writing = Atomic(0)
    let free = Atomic(false)
    let late = Atomic(false)
    func snapshot() throws -> [UUID: Data] { [:] }
    func write(_ data: Data, id: UUID, new: Bool) throws {
        writing.add(1, ordering: .relaxed)
        let end = ContinuousClock.now + .seconds(10)
        while !free.load(ordering: .relaxed) {
            if ContinuousClock.now > end { return late.store(true, ordering: .relaxed) }
            sched_yield()
        }
    }
    func remove(_ id: UUID) throws {}
}

@Test func aSlowDiskLeavesTheRestOfTheAppRunning() async throws {
    let lab = try await Lab()
    let disk = SlowDisk()
    let cores = ProcessInfo.processInfo.activeProcessorCount
    let stores = (0..<cores).map { _ in lab.restart(disk) }
    try await withThrowingTaskGroup(of: Void.self) { group in
        for store in stores { group.addTask { _ = try await store.put(lab.x) } }
        // Every core has a store in the middle of a write, and this task still runs.
        while disk.writing.load(ordering: .relaxed) < cores { await Task.yield() }
        disk.free.store(true, ordering: .relaxed)
        try await group.waitForAll()
    }
    let late = disk.late.load(ordering: .relaxed)
    #expect(!late)
}

@Test func openingLeavesTheFolderToTheFirstTurn() async throws {
    let lab = try await Lab()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let keys = (index: Data(repeating: 8, count: 32), content: Data(repeating: 9, count: 32))
    let store = try DraftStore.open(directory: folder, installation: lab.installation) { [keys] }
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    _ = try await store.put(lab.x)
    #expect(try DraftFolder(folder).snapshot().count == 1)

    // A folder that fails is tried again in the next turn.
    let blocked = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: blocked) }
    try Data().write(to: blocked)
    let late = try DraftStore.open(directory: blocked, installation: lab.installation) { [keys] }
    await #expect(throws: DraftError.storage) { try await late.unreadableCopies() }
    try FileManager.default.removeItem(at: blocked)
    #expect(try await late.unreadableCopies().isEmpty)
}
