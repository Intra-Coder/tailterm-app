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
    private static let owners = Mutex<[Key: (id: UUID, scene: UUID)]>([:])
    private let keys: [Key]
    private let id = UUID()

    init(scope: DraftScope, path: Data, destination: Data) {
        keys = [path, destination].map { Key(scope: scope, path: $0) }
    }

    func acquire(scene: UUID) -> UUID? {
        Self.owners.withLock { owners in
            for key in keys {
                if let owner = owners[key] { return owner.scene }
            }
            for key in keys { owners[key] = (id, scene) }
            return nil
        }
    }

    func release() {
        Self.owners.withLock { owners in
            for key in keys where owners[key]?.id == id { owners[key] = nil }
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

    public func open(path: Data, destination: Data, listedSize: UInt64?, scene: UUID) async -> EditorOpen {
        guard [path, destination].allSatisfy({ $0.first == 47 && $0.last != 47 && !$0.contains(0) })
        else { return .refused(.failed) }
        let claim = Claim(scope: scope, path: path, destination: destination)
        if let owner = claim.acquire(scene: scene) { return .focus(owner) }
        do { try TextBuffer.check(listedSize) }
        catch { return .refused(error) }
        let editor = TextEditor(visit: self, claim: claim, path: path, destination: destination)
        await editor.start()
        return .opened(editor)
    }
}
