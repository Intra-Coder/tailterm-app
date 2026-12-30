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
    private var deliveringUndo = false
    private var deliveringNormalizedPaste = false
    var expectsUserReplacement: (() -> Bool)?
    var changed: ((EditorState) -> Void)?
    var save: (() -> Void)? {
        didSet { view.save = save }
    }

    init(editor: Editor.TextEditor) {
        self.editor = editor
        super.init()
        view.delegate = self
        view.textStorage.delegate = self
        view.insertPastedText = { [weak self] in self?.paste($0) }
        view.prepareInput = { [weak self] in self?.prepareInput() }
        let events = NotificationCenter.default
        events.addObserver(self, selector: #selector(undoOrRedoFinished(_:)),
                           name: .NSUndoManagerDidUndoChange, object: nil)
        events.addObserver(self, selector: #selector(undoOrRedoFinished(_:)),
                           name: .NSUndoManagerDidRedoChange, object: nil)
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
        if mustInstallUserReplacement(text) {
            install(text, endingComposition: true)
            if view.isEditable != state.canEdit { view.isEditable = state.canEdit }
            return
        }
        guard !installingText, view.markedTextRange == nil, pendingProposal == nil, delivery == nil else { return }
        if repairAfterComposition {
            repairAfterComposition = false
            if let repair = EditorInputChange.difference(from: view.text, to: text) {
                repairView(range: NSRange(repair.range), with: repair.text)
            }
            displayedText = text
        } else if !displays(text) {
            install(text, endingComposition: false)
        }
        if view.isEditable != state.canEdit { view.isEditable = state.canEdit }
    }

    private func displays(_ text: String) -> Bool {
        displayedText.map { EditorInputChange.sameText($0, text) } == true
    }

    private func prepareInput() {
        guard !installingText, expectsUserReplacement?() == true else { return }
        let state = editor.assumeIsolated { $0.state }
        if mustInstallUserReplacement(state.text ?? "") { display(state) }
    }

    private func mustInstallUserReplacement(_ text: String) -> Bool {
        !installingText && expectsUserReplacement?() == true && !displays(text)
    }

    private func install(_ text: String, endingComposition: Bool) {
        installingText = true
        defer { installingText = false }
        if endingComposition {
            // Callbacks from unmarking belong to the old document and must not reach the actor.
            view.unmarkText()
            pendingProposal = nil
            delivery = nil
            repairAfterComposition = false
        }
        let selection = view.selectedRange
        view.text = text
        view.undoManager?.removeAllActions()
        let end = text.utf16.count
        let start = min(selection.location, end)
        view.selectedRange = NSRange(location: start, length: min(selection.length, end - start))
        displayedText = text
    }

    func removeDocument() {
        install("", endingComposition: true)
        view.isEditable = false
        view.resignFirstResponder()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard !installingText else { return false }
        let current = editor.assumeIsolated { $0.state }
        let before = current.text ?? ""
        if mustInstallUserReplacement(before) {
            display(current)
            return false
        }
        guard current.canEdit, current.text != nil else { return false }
        if view.markedTextRange == nil, !repairAfterComposition, !displays(before) {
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
        if !deliveringUndo, view.undoManager?.isUndoing == true || view.undoManager?.isRedoing == true { return }
        let before = editor.assumeIsolated { $0.state }
        if mustInstallUserReplacement(before.text ?? "") {
            display(before)
            return
        }
        let delivered = delivery
        delivery = nil
        pendingProposal = nil
        guard before.canEdit, let text = before.text else {
            displayedText = nil
            display(before)
            return
        }

        let change: EditorInputChange?
        if case .change(let actual) = delivered, !repairAfterComposition, displays(text) {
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
        let inEditorFormat = deliveringUndo || deliveringNormalizedPaste
        let insertion = inEditorFormat ? change.text : Editor.TextEditor.normalizedInsertion(change.text)
        let packageText = change.packageText(alreadyNormalized: inEditorFormat)
        let state = editor.assumeIsolated { editor in
            editor.replace(change.range.location..<NSMaxRange(change.range), with: packageText)
            return editor.state
        }
        if !EditorInputChange.sameText(change.text, insertion) {
            if view.markedTextRange != nil {
                repairAfterComposition = true
            } else if repairAfterComposition {
                display(state)
            } else {
                let range = NSRange(location: change.range.location, length: change.text.utf16.count)
                repairInUndoGroup(range: range, with: insertion)
            }
        }
        displayedText = state.text
        changed?(state)
        view.revealCaret()
    }

    @objc private func undoOrRedoFinished(_ notification: Notification) {
        guard let manager = view.undoManager, (notification.object as? UndoManager) === manager else { return }
        deliveringUndo = true
        defer { deliveringUndo = false }
        deliverPendingInput()
    }

    private func repairInUndoGroup(range: NSRange, with text: String) {
        let old = view.textStorage.mutableString.substring(with: range)
        let inverse = NSRange(location: range.location, length: text.utf16.count)
        // Undo restores UIKit's original range before UIKit reverses its insertion.
        view.undoManager?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.repairInUndoGroup(range: inverse, with: old)
                target.delivery = .compound
            }
        }
        repairView(range: range, with: text)
    }

    private func paste(_ raw: String) {
        deliveringNormalizedPaste = true
        defer { deliveringNormalizedPaste = false }
        view.insertText(Editor.TextEditor.normalizedInsertion(raw))
        deliverPendingInput()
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
    func insertExampleWithoutProposal(_ contents: String, at start: Int) {
        view.selectedRange = NSRange(location: start, length: 0)
        view.undoManager?.beginUndoGrouping()
        defer { view.undoManager?.endUndoGrouping() }
        view.delegate = nil
        view.insertText(contents)
        view.delegate = self
        deliverPendingInput()
    }

    func pasteExample(_ contents: String, at start: Int) {
        view.selectedRange = NSRange(location: start, length: 0)
        paste(contents)
    }
    #endif

}

final class EditorTextView: UITextView {
    var save: (() -> Void)?
    var insertPastedText: ((String) -> Void)?
    var prepareInput: (() -> Void)?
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
        guard let insertPastedText, let text = UIPasteboard.general.string else {
            super.paste(sender)
            return
        }
        insertPastedText(text)
    }

    override func insertText(_ text: String) {
        prepareInput?()
        withRepairUndoGroup(text) { super.insertText(text) }
    }

    override func replace(_ range: UITextRange, withText text: String) {
        withRepairUndoGroup(text) { super.replace(range, withText: text) }
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        prepareInput?()
        super.setMarkedText(markedText, selectedRange: selectedRange)
    }

    private func withRepairUndoGroup(_ text: String, _ insert: () -> Void) {
        guard text.utf8.contains(13), let manager = undoManager, manager.groupingLevel == 0,
              !manager.isUndoing, !manager.isRedoing else {
            insert()
            return
        }
        manager.beginUndoGrouping()
        defer { manager.endUndoGrouping() }
        insert()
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
