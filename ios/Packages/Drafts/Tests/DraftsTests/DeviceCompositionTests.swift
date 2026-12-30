import Foundation
import Machines
import Testing
import Drafts

@Test func deviceDraftCompositionReopensWithoutCache() async throws {
    let lab = try await Lab()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    func reopen() throws -> DraftStore {
        try DraftStore.open(directory: root, installation: lab.installation) {
            [(Data(repeating: 3, count: 32), Data(repeating: 4, count: 32))]
        }
    }
    let store = try reopen()
    let opening = try await store.load(lab.x, path: path)
    try await store.store(edit(), generation: opening.generation)
    let fresh = try reopen()
    #expect(try await fresh.load(lab.x, path: path).draft?.edit == edit())
    let locked = try DraftStore.open(directory: root, installation: lab.installation) { throw DraftError.unavailableNow }
    await #expect(throws: DraftError.unavailableNow) { try await locked.load(lab.x, path: path) }
    await #expect(throws: DraftError.unavailableNow) { try await locked.pending(lab.x) }
    #expect(try await fresh.load(lab.x, path: path).draft?.edit == edit())
}
