/// Declaration order and stored names match Android's ExtraKey.
public enum ExtraKey: String, CaseIterable, Sendable {
    case escape = "Escape", paste = "Paste", ctrl = "Ctrl", alt = "Alt", tab = "Tab"
    case arrows = "Arrows", pipe = "Pipe", slash = "Slash", dash = "Dash", tilde = "Tilde"
    case home = "Home", end = "End", pageUp = "PageUp", pageDown = "PageDown"

    fileprivate enum Kind { case control, paste, arrows, symbol, navigation }

    fileprivate var kind: Kind {
        switch self {
        case .escape, .ctrl, .alt, .tab: .control
        case .paste: .paste
        case .arrows: .arrows
        case .pipe, .slash, .dash, .tilde: .symbol
        case .home, .end, .pageUp, .pageDown: .navigation
        }
    }

    fileprivate var caps: [KeyCap] {
        switch self {
        case .escape: [.escape]
        case .paste: [.paste]
        case .ctrl: [.ctrl]
        case .alt: [.alt]
        case .tab: [.tab]
        case .arrows: [.left, .up, .down, .right]
        case .pipe: [.pipe]
        case .slash: [.slash]
        case .dash: [.dash]
        case .tilde: [.tilde]
        case .home: [.home]
        case .end: [.end]
        case .pageUp: [.pageUp]
        case .pageDown: [.pageDown]
        }
    }
}

public enum KeyCap: Sendable {
    case escape, paste, ctrl, alt, tab, left, up, down, right
    case pipe, slash, dash, tilde, home, end, pageUp, pageDown
}

/// Settings keep one position per choice. Only adjacent visible choices form a row group.
public struct KeyLayout: Equatable, Sendable {
    /// The first signed occurrence wins. A row with no visible choice falls back to defaults.
    public init(stored: String? = nil) {
        guard let stored else { return }
        var parsed: [ExtraKey] = []
        var visible: Set<ExtraKey> = []
        for field in stored.unicodeScalars.split(separator: ",") {
            guard let sign = field.first, sign == "+" || sign == "-",
                  let key = ExtraKey(rawValue: String(field.dropFirst())),
                  !parsed.contains(key) else { continue }
            parsed.append(key)
            if sign == "+" { visible.insert(key) }
        }
        guard !visible.isEmpty else { return }
        order = parsed + ExtraKey.allCases.filter { !parsed.contains($0) }
        hidden = Set(ExtraKey.allCases).subtracting(visible)
    }

    public var encoded: String {
        order.map { (hidden.contains($0) ? "-" : "+") + $0.rawValue }.joined(separator: ",")
    }

    public private(set) var order = ExtraKey.allCases
    private var hidden: Set<ExtraKey> = []
    public var shown: [ExtraKey] { order.filter { !hidden.contains($0) } }

    public var rowGroups: [[KeyCap]] {
        var groups: [[KeyCap]] = []
        var previous: ExtraKey.Kind?
        for key in shown {
            if key.kind != previous { groups.append([]) }
            groups[groups.count - 1].append(contentsOf: key.caps)
            previous = key.kind
        }
        return groups
    }

    mutating func toggle(_ key: ExtraKey) -> Bool {
        guard shown != [key] else { return false }
        hidden.formSymmetricDifference([key])
        return true
    }

    mutating func move(_ key: ExtraKey, to index: Int) {
        guard order.indices.contains(index), let from = order.firstIndex(of: key) else { return }
        order.remove(at: from)
        order.insert(key, at: index)
    }
}
