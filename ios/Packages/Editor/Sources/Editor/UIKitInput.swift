#if os(iOS)
import Drafts

extension TextEditor {
    // UIKit delivers edits synchronously on the main executor. Commit each edit
    // in that turn so an async close or copy choice cannot pass an accepted key.
    // The reader, saver and DraftStore still suspend on their own executors.
    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        MainActor.shared.unownedExecutor
    }

    /// The last reading remains available to inspect beside a local draft.
    public var lastReadText: String? { remote?.text }
}
extension EditorState {
    /// Compare a completed verification with the reading on screen.
    public var lastReadVersion: Version? { machine }
}
#endif
