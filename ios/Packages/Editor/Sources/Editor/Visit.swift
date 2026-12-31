import Drafts
import Foundation
import Synchronization

public enum EditorOpen: Sendable {
    case opened(TextEditor), focus(UUID), refused(ReadFailure)
}

/// Shared across visits. Reserve both spellings in one critical section before
/// the first suspension. An old release cannot free a later opening.
final class Claim: Sendable {
    private struct Key: Hashable {
        let scope: DraftScope
        let path: Data
    }
    private struct Owner {
        let id: UUID
        let scene: UUID
        weak var editor: TextEditor?
    }
    private struct Registry {
        var owners: [Key: Owner] = [:]
        /// Sends without an answer yet. They outlive the editor that began them.
        var sends: [Key: Set<UUID>] = [:]
    }
    private static let registry = Mutex(Registry())
    private let keys: [Key]
    private let id = UUID()

    init(scope: DraftScope, path: Data, destination: Data) {
        keys = [path, destination].map { Key(scope: scope, path: $0) }
    }

    func acquire(scene: UUID) -> UUID? {
        Self.registry.withLock { registry in
            for key in keys {
                if let owner = registry.owners[key] { return owner.scene }
            }
            for key in keys { registry.owners[key] = Owner(id: id, scene: scene) }
            return nil
        }
    }

    func attach(_ editor: TextEditor) {
        Self.registry.withLock { registry in
            for key in keys where registry.owners[key]?.id == id { registry.owners[key]?.editor = editor }
        }
    }

    func beginSend() {
        Self.registry.withLock { registry in
            for key in keys { registry.sends[key, default: []].insert(id) }
        }
    }

    /// Another opening of this file still waits for the answer to its send. No
    /// key or disk can hide that.
    var besideASend: Bool {
        Self.registry.withLock { registry in keys.contains { registry.sends[$0]?.contains { $0 != id } == true } }
    }

    /// Editors opened over either spelling since this claim was released, except
    /// those already told. The send only ends when there is nobody left to tell.
    /// Each editor leaves the lock alive, because the end of one takes the lock too.
    func endSend(told: [TextEditor]) -> [TextEditor] {
        Self.registry.withLock { registry in
            var found: [TextEditor] = []
            for key in keys {
                guard let owner = registry.owners[key], owner.id != id, let editor = owner.editor,
                      !(told + found).contains(where: { $0 === editor }) else { continue }
                found.append(editor)
            }
            if found.isEmpty {
                for key in keys {
                    registry.sends[key]?.remove(id)
                    if registry.sends[key]?.isEmpty == true { registry.sends[key] = nil }
                }
            }
            return found
        }
    }

    func release() {
        Self.registry.withLock { registry in
            for key in keys where registry.owners[key]?.id == id { registry.owners[key] = nil }
        }
    }

    deinit { release() }
}

/// One instance for the lifetime of a File browser visit, shared by its editors.
public final class EditorVisit: Sendable, PrivateValue {
    let scope: DraftScope
    let drafts: DraftStore
    let reader: any TextReader
    let saver: any EditorSaver
    let clock: any EditorClock
    private let changed = Mutex(false)
    private let warned = Mutex(false)

    public init(scope: DraftScope, drafts: DraftStore, reader: any TextReader,
                saver: any EditorSaver, clock: (any EditorClock)? = nil) {
        self.scope = scope
        self.drafts = drafts
        self.reader = reader
        self.saver = saver
        self.clock = clock ?? ContinuousTimer()
    }

    public func identityChanged() { changed.withLock { $0 = true } }
    var mismatch: Bool { changed.withLock { $0 } }

    func firstWarning() -> Bool {
        warned.withLock {
            if $0 { return false }
            $0 = true
            return true
        }
    }

    public func inventory() async throws(DraftError) -> PendingInventory {
        try await drafts.pending(scope)
    }

    /// Reserve the file and return at once. Call load on the editor, which can
    /// be closed while the Machine has not answered.
    public func begin(path: Data, destination: Data, listedSize: UInt64?, scene: UUID) -> EditorOpen {
        guard [path, destination].allSatisfy({ $0.first == 47 && $0.last != 47 && !$0.contains(0) })
        else { return .refused(.failed) }
        let claim = Claim(scope: scope, path: path, destination: destination)
        if let owner = claim.acquire(scene: scene) { return .focus(owner) }
        do { try TextBuffer.check(listedSize) }
        catch { return .refused(error) }
        let editor = TextEditor(visit: self, claim: claim, path: path, destination: destination)
        claim.attach(editor)
        return .opened(editor)
    }

    /// begin and load. Returns only after the Machine answers.
    public func open(path: Data, destination: Data, listedSize: UInt64?, scene: UUID) async -> EditorOpen {
        let result = begin(path: path, destination: destination, listedSize: listedSize, scene: scene)
        if case .opened(let editor) = result { await editor.load() }
        return result
    }
}
