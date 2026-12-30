import Editor
import SwiftUI
import UIKit

@MainActor
final class EditorInput: NSObject, UITextViewDelegate, NSTextStorageDelegate {
    let view = EditorTextView()
    private let editor: Editor.TextEditor
    private enum Delivery {
        case change(EditorInputChange)
        case compound
    }

    private var delivery: Delivery?
    private var displayedText: String?
    private var installingText = false
    private var repairAfterComposition = false
    private var proposal = 0
    private var pendingProposal: Int?
    var changed: ((EditorState) -> Void)?
    var save: (() -> Void)? {
        didSet { view.save = save }
    }

    init(editor: Editor.TextEditor) {
        self.editor = editor
        super.init()
        view.delegate = self
        view.textStorage.delegate = self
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
        guard view.markedTextRange == nil, pendingProposal == nil, delivery == nil else { return }
        let text = state.text ?? ""
        if repairAfterComposition {
            repairAfterComposition = false
            if let repair = EditorInputChange.difference(from: view.text, to: text) {
                repairView(range: NSRange(repair.range), with: repair.text)
            }
            displayedText = text
        } else if displayedText.map({ EditorInputChange.sameText($0, text) }) != true {
            installingText = true
            let selection = view.selectedRange
            view.text = text
            view.undoManager?.removeAllActions()
            let end = text.utf16.count
            let start = min(selection.location, end)
            view.selectedRange = NSRange(location: start, length: min(selection.length, end - start))
            displayedText = text
            installingText = false
        }
        if view.isEditable != state.canEdit { view.isEditable = state.canEdit }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        let current = editor.assumeIsolated { $0.state }
        guard current.canEdit, let before = current.text else { return false }
        if view.markedTextRange == nil, !repairAfterComposition,
           displayedText.map({ EditorInputChange.sameText($0, before) }) != true {
            display(current)
            return false
        }
        proposal &+= 1
        pendingProposal = proposal
        let thisProposal = proposal
        Task { [weak self] in
            // A proposal can be accepted by the delegate and abandoned by UIKit.
            // A delivered storage edit still waits for textViewDidChange.
            if self?.pendingProposal == thisProposal, self?.delivery == nil { self?.pendingProposal = nil }
        }
        return true
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing mask: NSTextStorage.EditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        // This delegate is attached only to the text view's main-thread storage.
        guard mask.contains(.editedCharacters), MainActor.assumeIsolated({ !installingText }) else { return }
        let change = EditorInputChange(editedRange: editedRange, delta: delta, storage: textStorage.mutableString)
        MainActor.assumeIsolated {
            if delivery == nil, let change {
                delivery = .change(change)
            } else {
                delivery = .compound
            }
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !installingText else { return }
        let delivered = delivery
        delivery = nil
        pendingProposal = nil
        let before = editor.assumeIsolated { $0.state }
        guard before.canEdit, let text = before.text else {
            displayedText = nil
            display(before)
            return
        }

        let change: EditorInputChange?
        if case .change(let actual) = delivered,
           !repairAfterComposition, displayedText.map({ EditorInputChange.sameText($0, text) }) == true {
            change = actual
        } else {
            change = EditorInputChange.difference(from: text, to: textView.text ?? "").map {
                EditorInputChange(range: NSRange($0.range), text: $0.text)
            }
        }

        guard let change else {
            displayedText = text
            return
        }
        let insertion = Editor.TextEditor.normalizedInsertion(change.text)
        let state = editor.assumeIsolated { editor in
            editor.replace(change.range.location..<NSMaxRange(change.range), with: insertion)
            return editor.state
        }
        if !EditorInputChange.sameText(change.text, insertion) {
            if view.markedTextRange != nil {
                repairAfterComposition = true
            } else if repairAfterComposition {
                display(state)
            } else {
                let range = NSRange(location: change.range.location, length: change.text.utf16.count)
                repairView(range: range, with: insertion)
            }
        }
        displayedText = state.text
        changed?(state)
        view.revealCaret()
    }

    func deliverPendingInput() {
        if delivery != nil { textViewDidChange(view) }
    }

    private func repairView(range: NSRange, with text: String) {
        installingText = true
        defer { installingText = false }
        let caret = view.selectedRange
        view.textStorage.replaceCharacters(in: range, with: text)
        let shift = text.utf16.count - range.length
        let location = caret.location >= NSMaxRange(range) ? caret.location + shift : caret.location
        let end = view.textStorage.length
        let start = min(max(0, location), end)
        view.selectedRange = NSRange(location: start, length: min(caret.length, end - start))
    }

    #if DEBUG
    func pasteExampleWithoutProposal() {
        // Exercise delivery from TextKit with no shouldChange callback.
        UIPasteboard.general.setItems([["public.utf8-plain-text": "primeira\r\nsegunda\r\n"]], options: [.localOnly: true])
        view.delegate = nil
        view.paste(nil)
        view.delegate = self
        textViewDidChange(view)
    }
    #endif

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

    override func paste(_ sender: Any?) {
        guard let text = UIPasteboard.general.string else {
            super.paste(sender)
            return
        }
        // Normalize before UIKit registers the undo range.
        insertText(Editor.TextEditor.normalizedInsertion(text))
    }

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
