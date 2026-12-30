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
    case dead(Accent), marked(String), unmark, cancel, lostFocus, dictation(String)
    case paste(PasteOrigin, String?), answer(PasteRequest, Bool)

    public var description: String { "InputEvent" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

struct Keyboard: CustomStringConvertible, CustomReflectable {
    var marked: String?
    var dead: Accent?
    var focus = UUID()
    var description: String { "Keyboard" }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension TerminalInput {
    public func toggle(_ modifiers: KeyStroke.Modifiers) {
        guard lease != nil else { return }
        latched.formSymmetricDifference(modifiers.intersection([.control, .alt]))
    }

    public func setLease(_ value: Lease?) {
        guard lease != value, !ended || value == nil else { return }
        cancel(all: true)
        period.invalidate()
        period = InputPeriod()
        lease = value
        modes.discardTravel()
        dragState = DragState()
    }

    private func cancel(all: Bool = false) {
        // A cancelled preedit does not revoke a dictation already committed
        // earlier in the same turn. Losing focus invalidates both.
        if !all && (keyboard.marked != nil || keyboard.dead != nil) {
            keyboard.marked = nil
            keyboard.dead = nil
            return
        }
        keyboard = Keyboard()
        latched = []
        if let pending {
            self.pending = nil
            enqueue(.answer(pending, false))
        }
    }

    /// Call synchronously in event order, including callbacks arriving in the same run loop turn.
    public func send(_ event: InputEvent) {
        if case .key(let key, _) = event, consumeSelectionKey(key) { return }
        guard lease != nil else { return }
        switch event {
        case .cancel: cancel()
        case .lostFocus: cancel(all: true)
        case .marked(let text):
            keyboard.dead = nil
            keyboard.marked = text.isEmpty ? nil : text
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
                if key == .escape { keyboard.marked = nil; return }
                if key == .backspace {
                    keyboard.marked?.removeLast()
                    if keyboard.marked?.isEmpty == true { keyboard.marked = nil }
                    return
                }
                send(.unmark)
            }
            keyboard.dead = nil
            let stroke = KeyStroke.special(key, take(modifiers), cursor: modes.cursor,
                                           keypad: modes.keypad, newline: modes.newline)
            enqueue(.keys([stroke]))
        case .dictation(let text), .paste(_, .some(let text)): paste(text)
        case .paste(_, nil): latched = []
        case .answer(let request, let allow):
            guard pending == request else { return }
            pending = nil
            enqueue(.answer(request, allow))
        }
    }

    private func take(_ physical: KeyStroke.Modifiers) -> KeyStroke.Modifiers {
        defer { latched = [] }
        return physical.union(latched)
    }

    private func commit(_ value: String, _ physical: KeyStroke.Modifiers) {
        keyboard.marked = nil
        let text = (keyboard.dead?.apply(to: value) ?? value).precomposedStringWithCanonicalMapping
        keyboard.dead = nil
        guard let first = text.first else { return }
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
        latched = []
        keyboard.marked = nil
        keyboard.dead = nil
        guard !text.isEmpty, pending == nil else { return }
        clearSelection()
        enqueue(.prepare(text))
    }
}
