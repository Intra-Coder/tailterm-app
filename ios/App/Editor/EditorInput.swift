import Editor
import SwiftUI
import UIKit

@MainActor
final class EditorInput: NSObject, UITextViewDelegate {
    let view = EditorTextView()
    private let editor: Editor.TextEditor
    private var replacement: (NSRange, String)?
    var changed: ((EditorState) -> Void)?
    var save: (() -> Void)? {
        didSet { view.save = save }
    }

    init(editor: Editor.TextEditor) {
        self.editor = editor
        super.init()
        view.delegate = self
        view.isEditable = false
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.adjustsFontForContentSizeCategory = true
        view.keyboardDismissMode = .interactive
        view.contentInsetAdjustmentBehavior = .never
        view.alwaysBounceVertical = true
        view.backgroundColor = .secondarySystemBackground
        view.textColor = .label
        view.accessibilityLabel = "Texto do arquivo"
        view.accessibilityIdentifier = "editor.text"
    }

    func display(_ state: EditorState) {
        let text = state.text ?? ""
        if !view.text.utf8.elementsEqual(text.utf8) {
            let selection = view.selectedRange
            view.text = text
            view.undoManager?.removeAllActions()
            let end = text.utf16.count
            let start = min(selection.location, end)
            view.selectedRange = NSRange(location: start, length: min(selection.length, end - start))
        }
        if view.isEditable != state.canEdit { view.isEditable = state.canEdit }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        let current = editor.assumeIsolated { $0.state }
        guard current.canEdit, let before = current.text else { return false }
        guard textView.text.utf8.elementsEqual(before.utf8) else {
            display(current)
            return false
        }
        replacement = (range, text)
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        let proposed = textView.text ?? ""
        let suggested = replacement
        replacement = nil
        let state = editor.assumeIsolated { editor in
            guard let before = editor.state.text else { return editor.state }
            if let (range, insertion) = suggested,
               range.location <= before.utf16.count, NSMaxRange(range) <= before.utf16.count,
               (before as NSString).replacingCharacters(in: range, with: insertion).utf8.elementsEqual(proposed.utf8) {
                editor.replace(range.location..<NSMaxRange(range), with: insertion)
            } else if let difference = Self.difference(from: before, to: proposed) {
                editor.replace(difference.range, with: difference.text)
            }
            return editor.state
        }
        if let text = state.text, !text.utf8.elementsEqual(proposed.utf8) {
            // The package may normalize line endings in the inserted run.
            // Keep the text system's undo history for that same input.
            let caret = textView.selectedRange
            if let difference = Self.difference(from: proposed, to: text) {
                textView.textStorage.replaceCharacters(
                    in: NSRange(difference.range), with: difference.text
                )
                let shift = difference.text.utf16.count - difference.range.count
                let location = caret.location >= difference.range.upperBound ? caret.location + shift : caret.location
                let start = min(max(0, location), text.utf16.count)
                textView.selectedRange = NSRange(location: start, length: min(caret.length, text.utf16.count - start))
            }
        }
        changed?(state)
        view.revealCaret()
    }

    // Undo, dictation and marked input can arrive without a matching delegate
    // proposal. Find the changed run on scalar boundaries, not Character boundaries.
    private nonisolated static func difference(from old: String, to new: String) -> (range: Range<Int>, text: String)? {
        let left = old.unicodeScalars
        let right = new.unicodeScalars
        var a = left.startIndex
        var b = right.startIndex
        var start = 0
        while a < left.endIndex, b < right.endIndex, left[a] == right[b] {
            start += left[a].value > 0xFFFF ? 2 : 1
            left.formIndex(after: &a)
            right.formIndex(after: &b)
        }
        if a == left.endIndex, b == right.endIndex { return nil }
        var x = left.endIndex
        var y = right.endIndex
        var end = old.utf16.count
        while x > a, y > b {
            let previous = left.index(before: x)
            let other = right.index(before: y)
            guard left[previous] == right[other] else { break }
            x = previous
            y = other
            end -= left[x].value > 0xFFFF ? 2 : 1
        }
        return (start..<end, String(right[b..<y]))
    }
}

final class EditorTextView: UITextView {
    var save: (() -> Void)?
    private var lastSize: CGSize = .zero
    var restoreFocusOnAttach = false

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil && isFirstResponder { restoreFocusOnAttach = true }
        super.willMove(toWindow: newWindow)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restoreFocus()
    }

    func restoreFocus() {
        guard restoreFocusOnAttach, window != nil, isEditable else { return }
        if becomeFirstResponder() { restoreFocusOnAttach = false }
    }

    override var keyCommands: [UIKeyCommand]? {
        let command = UIKeyCommand(input: "s", modifierFlags: .command, action: #selector(saveFile))
        command.discoverabilityTitle = "Salvar"
        return (super.keyCommands ?? []) + [command]
    }

    @objc private func saveFile() { save?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        if !isDragging && !isTracking { revealCaret() }
    }

    func revealCaret() {
        guard isFirstResponder, selectedRange.location != NSNotFound else { return }
        scrollRangeToVisible(selectedRange)
    }
}

/// The session owns the text view. A new layout only moves it to a new host.
struct EditorInputHost: UIViewRepresentable {
    let input: EditorInput
    let compact: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ host: UIView, context: Context) {
        let view = input.view
        let font = Self.font(typeSize)
        if view.font != font { view.font = font }
        let inset = Self.verticalInset(compact: compact)
        let margins = UIEdgeInsets(top: inset, left: 12, bottom: inset, right: 12)
        if view.textContainerInset != margins { view.textContainerInset = margins }
        guard view.superview !== host else { return }
        if view.isFirstResponder { view.restoreFocusOnAttach = true }
        host.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        view.restoreFocus()
    }

    static func minimumHeight(_ size: DynamicTypeSize, compact: Bool) -> CGFloat {
        2 * ceil(font(size).lineHeight) + 2 * verticalInset(compact: compact) + 2
    }

    private static func font(_ size: DynamicTypeSize) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        return UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .monospacedSystemFont(ofSize: 17, weight: .regular), compatibleWith: traits
        )
    }

    private static func verticalInset(compact: Bool) -> CGFloat { compact ? 3 : 12 }
}
