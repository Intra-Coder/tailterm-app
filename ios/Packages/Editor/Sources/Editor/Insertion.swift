#if os(iOS)
extension TextEditor {
    /// Match the package's insertion format before UIKit records its undo range.
    public nonisolated static func normalizedInsertion(_ text: String) -> String {
        normalized(text)
    }
}
#endif
