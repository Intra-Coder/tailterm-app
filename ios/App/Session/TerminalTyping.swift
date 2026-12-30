import Shell
import TerminalInput
import UIKit

/// The system keyboard, virtual or physical, with composition and dictation. The only text that UIKit
/// can see here is the provisional one: a terminal has no document to correct or complete.
extension TerminalCanvas: UITextInput {
    private final class Position: UITextPosition {
        let offset: Int
        init(_ offset: Int) { self.offset = offset }
    }

    private final class Span: UITextRange {
        let from, to: Int
        init(_ from: Int, _ to: Int) { (self.from, self.to) = (min(from, to), max(from, to)) }
        override var start: UITextPosition { Position(from) }
        override var end: UITextPosition { Position(to) }
        override var isEmpty: Bool { from == to }
    }

    private var marked: NSString { (input.markedText ?? "") as NSString }

    private func offset(_ position: UITextPosition) -> Int {
        min(marked.length, max(0, (position as? Position)?.offset ?? 0))
    }

    // MARK: Traits

    var autocorrectionType: UITextAutocorrectionType { get { .no } set {} }
    var autocapitalizationType: UITextAutocapitalizationType { get { .none } set {} }
    var spellCheckingType: UITextSpellCheckingType { get { .no } set {} }
    var smartQuotesType: UITextSmartQuotesType { get { .no } set {} }
    var smartDashesType: UITextSmartDashesType { get { .no } set {} }
    var smartInsertDeleteType: UITextSmartInsertDeleteType { get { .no } set {} }
    var inlinePredictionType: UITextInlinePredictionType { get { .no } set {} }
    var keyboardAppearance: UIKeyboardAppearance { get { .dark } set {} }

    // MARK: Typing

    private func system(_ event: InputEvent) {
        isFromSystem = true
        live.send(event, in: place)
        isFromSystem = false
    }

    /// Backspace always has something to delete, on the Machine.
    var hasText: Bool { true }

    func insertText(_ text: String) {
        if isDictating(), !recorded { dictate(text) } else { system(.text(text)) }
    }

    /// It takes the place of its own provisional text, never of what a keyboard composed before it or, while the
    /// result was on its way, after it.
    private func dictate(_ text: String) {
        if marker == .keyboard || (marker == .unknown && isDictating()) { system(.unmark) }
        recorded = false
        system(.dictation(text))
    }

    func deleteBackward() { system(.key(.backspace)) }

    /// What is typed until the result comes is typed: an Enter there is no part of the dictation.
    func dictationRecordingDidEnd() {
        provisional = marker == .dictation ? input.markedText : nil
        recorded = true
    }
    func dictationRecognitionFailed() { recorded = false }
    func insertDictationResult(_ result: [UIDictationPhrase]) {
        finishDictation(result.map(\.text).joined())
    }

    /// The system makes the phrases, and no test can.
    func finishDictation(_ text: String) {
        // An Enter sent it, or an Esc erased it. The next line, or a password, is no place for it.
        if text == provisional, marked.length == 0 || marker != .dictation {
            recorded = false
            return
        }
        dictate(text)
    }

    func setMarkedText(_ text: String?, selectedRange: NSRange) {
        // The system took back what the dictation showed. Its result is still to come.
        if text?.isEmpty != false { provisional = nil }
        // Until the mode changes, what begins after a recording is of the keyboard.
        let dictates = isDictating() && (!recorded || leftDictation)
        // What a keyboard composed is not provisional text of the dictation, and goes out first. If the new text begins
        // with it, it is the same one, which came before its mode.
        if dictates, marker == .keyboard || (marker == .unknown && text?.hasPrefix(marked as String) != true) { system(.unmark) }
        let isNew = marked.length == 0
        if dictates {
            if isNew { recorded = false } // Another dictation, and the one before it gave nothing.
            marker = .dictation
        } else if !recorded { marker = .unknown } else if isNew { marker = .keyboard }
        system(.marked(text ?? "", selected: selectedRange))
        guard text?.isEmpty == false, input.markedText == nil else { return }
        // It was refused, and is lost. The keyboard would still send all of it later. Not inside its own call.
        Task { if input.markedText == nil { tellKeyboard() } }
    }
    func unmarkText() { system(.unmark) }
    /// Of a composition only the range changes, and the whole of it goes out. There is no other text here.
    func replace(_ range: UITextRange, withText text: String) {
        let from = offset(range.start)
        let range = NSRange(location: from, length: max(0, offset(range.end) - from))
        let whole = marked.replacingCharacters(in: range, with: text)
        guard isDictating(), !recorded else { return system(.text(whole)) }
        // It has in it what was there, whoever composed it.
        system(.dictation(whole))
    }

    // MARK: The provisional text, as a document

    var markedTextRange: UITextRange? { marked.length > 0 ? Span(0, marked.length) : nil }
    var selectedTextRange: UITextRange? {
        get {
            let selected = input.markedSelection
            return Span(selected.location, min(marked.length, selected.location + selected.length))
        }
        set {
            guard marked.length > 0, let newValue else { return }
            let from = offset(newValue.start)
            system(.marked(marked as String, selected: NSRange(location: from, length: max(0, offset(newValue.end) - from))))
        }
    }
    var beginningOfDocument: UITextPosition { Position(0) }
    var endOfDocument: UITextPosition { Position(marked.length) }

    func text(in range: UITextRange) -> String? {
        let from = offset(range.start)
        return marked.substring(with: NSRange(location: from, length: max(0, offset(range.end) - from)))
    }
    func textRange(from: UITextPosition, to: UITextPosition) -> UITextRange? { Span(offset(from), offset(to)) }
    func position(from position: UITextPosition, offset distance: Int) -> UITextPosition? {
        let target = offset(position) + distance
        return (0...marked.length).contains(target) ? Position(target) : nil
    }
    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset distance: Int) -> UITextPosition? {
        self.position(from: position, offset: direction == .left || direction == .up ? -distance : distance)
    }
    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let (one, two) = (offset(position), offset(other))
        return one < two ? .orderedAscending : one > two ? .orderedDescending : .orderedSame
    }
    func offset(from: UITextPosition, to: UITextPosition) -> Int { offset(to) - offset(from) }
    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        direction == .left || direction == .up ? range.start : range.end
    }
    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        direction == .left || direction == .up ? Span(0, offset(position)) : Span(offset(position), marked.length)
    }
    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .leftToRight }
    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    /// Where the candidates of a composition appear.
    func firstRect(for range: UITextRange) -> CGRect { frame(of: input.cursor ?? Cell(0, 0), width: max(1, marked.length)) }
    func caretRect(for position: UITextPosition) -> CGRect { frame(of: input.cursor ?? Cell(0, 0)) }
    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
    func closestPosition(to point: CGPoint) -> UITextPosition? { Position(marked.length) }
    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }
    func characterRange(at point: CGPoint) -> UITextRange? { nil }
}
