import Foundation
import Shell

public enum PasteOrigin: CaseIterable, Sendable { case menu, extraKey, selection, commandV, view, drop }

public enum Accent: Sendable {
    case acute, grave, tilde, circumflex, diaeresis, cedilla

    private var forms: (spacing: String, combining: String) {
        switch self {
        case .acute: ("´", "\u{301}")
        case .grave: ("`", "\u{300}")
        case .tilde: ("~", "\u{303}")
        case .circumflex: ("^", "\u{302}")
        case .diaeresis: ("¨", "\u{308}")
        case .cedilla: ("¸", "\u{327}")
        }
    }

    func apply(to text: String) -> String {
        guard let first = text.first else { return "" }
        let base = String(first)
        let composed = (base + forms.combining).precomposedStringWithCanonicalMapping
        let prefix: String
        if base == " " || base == forms.spacing { prefix = forms.spacing }
        else if composed.unicodeScalars.count == 1 { prefix = composed }
        else { prefix = forms.spacing + base }
        return prefix + text.dropFirst()
    }

    var spacing: String { forms.spacing }
}

public enum InputEvent: Sendable, CustomStringConvertible, CustomReflectable {
    case key(KeyStroke.Key, KeyStroke.Modifiers = [])
    case text(String, KeyStroke.Modifiers = [])
    /// `selected` is what the keyboard chose inside the provisional text, in UTF-16. nil is its end.
    case dead(Accent), marked(String, selected: NSRange? = nil), unmark, cancel, lostFocus, keyboardDismissed, dictation(String)
    case paste(PasteOrigin, String?), answer(PasteRequest, Bool)

    public var description: String { "InputEvent" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

struct Keyboard: CustomStringConvertible, CustomReflectable {
    var marked: String? { didSet { selected = nil } }
    /// Set after `marked`.
    var selected: NSRange?
    var dead: Accent?
    var description: String { "Keyboard" }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    /// What is selected, or else the letter before the caret.
    mutating func deleteBackward() {
        guard let marked else { return }
        let text = marked as NSString
        var range = selected ?? NSRange(location: text.length, length: 0)
        range.location = min(max(0, range.location), text.length)
        range.length = min(max(0, range.length), text.length - range.location)
        if range.length == 0 {
            guard range.location > 0 else { return }
            range = text.rangeOfComposedCharacterSequence(at: range.location - 1)
        }
        let rest = text.replacingCharacters(in: range, with: "")
        self.marked = rest.isEmpty ? nil : rest
        if !rest.isEmpty { selected = NSRange(location: range.location, length: 0) }
    }
}

extension TerminalInput {
    public func toggle(_ modifiers: KeyStroke.Modifiers) {
        guard lease != nil else { return }
        // It is for the next key. The provisional text came before it, unless that text already has one.
        if latched.isEmpty { send(.unmark) }
        latched.formSymmetricDifference(modifiers.intersection([.control, .alt]))
    }

    public func setLease(_ value: Lease?) {
        guard lease != value, !ended || value == nil else { return }
        let composing = keyboard.marked != nil
        forgetKeyboard()
        lease = value
        giveUpAll(composing: composing)
        period = InputPeriod()
        modes.discardTravel()
        dragState = DragState()
    }

    private func forgetKeyboard() {
        keyboard = Keyboard()
        latched = []
    }

    private func cancel(all: Bool = false, keepModifier: Bool = false) {
        // A cancelled preedit does not revoke a dictation already committed
        // earlier in the same turn. Losing focus invalidates both.
        if !all && (keyboard.marked != nil || keyboard.dead != nil) {
            keyboard.marked = nil
            keyboard.dead = nil
            return
        }
        if let place = queue.first(where: \.isOpen) { giveUp(place) }
        let composing = keyboard.marked != nil
        keyboard = Keyboard()
        if !keepModifier || composing { latched = [] }
        if composing { lost?(.typing) }
    }

    /// Call synchronously in event order, including callbacks arriving in the same run loop turn.
    public func send(_ event: InputEvent) {
        if case .key(let key, _) = event, consumeSelectionKey(key) { return latched = [] }
        guard lease != nil else { return }
        switch event {
        case .cancel: cancel()
        case .lostFocus: cancel(all: true)
        case .keyboardDismissed: cancel(all: true, keepModifier: true)
        case .marked(let text, let selected):
            keyboard.dead = nil
            if text.isEmpty, keyboard.marked != nil { latched = [] }
            keyboard.marked = text.isEmpty ? nil : text
            if keyboard.marked != nil { keyboard.selected = selected }
        case .unmark:
            if let text = keyboard.marked { commit(text, []) }
        case .dead(let accent):
            if keyboard.dead != nil { commit(accent.spacing, []) }
            else { keyboard.dead = accent }
        case .text(let text, let modifiers):
            // insertText supplies virtual Return without a key-down. Unlike
            // physical Enter it submits the preedit even during selection.
            if text == "\n" || text == "\r" || text == "\r\n" || text == "\t" {
                clearSelection()
                send(.key(text == "\t" ? .tab : .enter, modifiers))
            } else {
                commit(text, modifiers)
            }
        case .key(let key, let modifiers):
            if keyboard.marked != nil {
                if key == .escape || key == .backspace {
                    key == .escape ? keyboard.marked = nil : keyboard.deleteBackward()
                    if keyboard.marked == nil { latched = [] }
                    return
                }
                send(.unmark)
            }
            keyboard.dead = nil
            let stroke = KeyStroke.special(key, take(modifiers), cursor: modes.cursor,
                                           keypad: modes.keypad, newline: modes.newline)
            enqueue(.keys([stroke]))
        // The result of a dictation takes the place of the provisional text. A paste comes after it.
        case .dictation(let text): paste(text)
        case .paste(_, .some(let text)):
            send(.unmark)
            paste(text)
        case .paste(_, nil): latched = []
        case .answer(let request, let allow): answer(request, allow)
        }
    }

    private func take(_ physical: KeyStroke.Modifiers) -> KeyStroke.Modifiers {
        defer { latched = [] }
        return physical.union(latched)
    }

    private func commit(_ value: String, _ physical: KeyStroke.Modifiers) {
        let composing = keyboard.marked != nil
        keyboard.marked = nil
        let text = (keyboard.dead?.apply(to: value) ?? value).precomposedStringWithCanonicalMapping
        keyboard.dead = nil
        guard let first = text.first else {
            if composing { latched = [] }
            return
        }
        guard let plain = KeyStroke.text(text) else {
            paste(value)
            return
        }
        let modifiers = take(physical)
        clearSelection()
        guard !modifiers.isEmpty, let stroke = KeyStroke.character(first, modifiers) else {
            // A multi-scalar grapheme has no single CSI u codepoint.
            enqueue(.keys([plain]))
            return
        }
        var keys = [stroke]
        if let rest = KeyStroke.text(String(text.dropFirst())) { keys.append(rest) }
        enqueue(.keys(keys))
    }

    private func paste(_ text: String) {
        guard !text.isEmpty else { return dropComposition() }
        preparePaste()
        enqueue(.place(ExpectedText(text), isDrop: false))
    }

    func preparePaste() {
        dropComposition()
        clearSelection()
    }

    func dropComposition() {
        latched = []
        keyboard.marked = nil
        keyboard.dead = nil
    }
}
