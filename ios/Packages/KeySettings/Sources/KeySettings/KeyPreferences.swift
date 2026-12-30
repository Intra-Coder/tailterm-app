import Foundation
import Machines

/// The keys as they are stored, one for the process. The store is synchronous.
/// Nothing can suspend between comparing the revision and replacing the keys.
public actor KeyPreferences {
    private let queue = DiskQueue("tailterm.keys")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private struct Stored: Codable {
        let layout: String
        let physical: Bool
    }

    public struct Selection: Sendable {
        public var editor = KeyEditor()
        public var physical = false
        public internal(set) var damaged = false
        var revision: Data?

        public init() {}
    }

    private let store: any MachineStore<Data>
    public init(store: any MachineStore<Data>) { self.store = store }

    public func load() throws -> Selection {
        var selection = Selection()
        guard let data = try store.load() else { return selection }
        selection.revision = data
        guard let value = try? JSONDecoder().decode(Stored.self, from: data) else {
            selection.damaged = true
            return selection
        }
        let layout = KeyLayout(stored: value.layout)
        selection.editor = KeyEditor(saved: layout)
        selection.physical = value.physical
        selection.damaged = layout.encoded != value.layout
        return selection
    }

    /// Whether the store holds something else than what this selection started from.
    public func changed(since selection: Selection) throws -> Bool { try store.load() != selection.revision }

    public func save(_ layout: String, physical: Bool, replacing selection: Selection = Selection()) throws {
        guard try !changed(since: selection) else { throw StorageFailure.save }
        try store.save(JSONEncoder().encode(Stored(layout: layout, physical: physical)))
    }
}
