internal import Dispatch

public enum SpecialKey: UInt32, Sendable {
    case backspace = 0xff08, tab = 0xff09, enter = 0xff0d, escape = 0xff1b, delete = 0xffff
    case left = 0xff51, up = 0xff52, right = 0xff53, down = 0xff54
}

public enum Edit: Sendable, Redacted {
    public enum Unit: Sendable { case utf16, scalar }

    case compose(String), mark(Int, Int), commit(String), replace(Int, Int, String)
    case finish, clear
    case delete(before: Int, after: Int, unit: Unit = .utf16)
    case action, keyDown(SpecialKey), keyUp(SpecialKey), control(SpecialKey)
}

private enum Source { case text, action, physical, surrounding }

private struct Press {
    let key: SpecialKey
    let time: UInt64
    var sources: Set<Source>
}

struct Keyboard {
    private(set) var composition: String?
    // Already sent to the Machine. Marking a region alone never replays it.
    private var marked = 0
    private var last: Press?
    private static let limit = 64

    mutating func clearComposition() {
        composition = nil
        marked = 0
    }

    mutating func apply(_ edit: Edit, at timestamp: UInt64?, to result: inout ControlResult) {
        let now = timestamp ?? DispatchTime.now().uptimeNanoseconds / 1_000_000
        var budget = Self.limit
        switch edit {
        case .compose(let text): composition = text
        case .clear:
            result.discardedComposition = composition ?? ""
            clearComposition()
        case .commit(let text):
            commit(text, now, &budget, &result)
        case .finish:
            finish(now, &budget, &result)
        case let .mark(start, end):
            finish(now, &budget, &result)
            marked = Self.length(start, end)
        case let .replace(start, end, text):
            finish(now, &budget, &result)
            marked = Self.length(start, end)
            commit(text, now, &budget, &result)
        case let .delete(before, after, unit):
            delete(before, after, unit, .surrounding, now, &result)
        case .keyUp: break
        case .action: press(.enter, .action, now, &result)
        case .keyDown(let key): press(key, .physical, now, &result)
        case .control(let key): press(key, nil, now, &result)
        }
    }

    private static func length(_ a: Int, _ b: Int) -> Int {
        let (distance, overflow) = max(a, b).subtractingReportingOverflow(min(a, b))
        return overflow ? limit : min(limit, distance)
    }

    private mutating func finish(_ now: UInt64, _ budget: inout Int, _ result: inout ControlResult) {
        if let composition { commit(composition, now, &budget, &result) }
        marked = 0
    }

    private mutating func commit(_ text: String, _ now: UInt64, _ budget: inout Int, _ result: inout ControlResult) {
        composition = nil
        let remove = min(marked, budget)
        for _ in 0..<remove { result.tap(SpecialKey.backspace.rawValue) }
        marked = 0
        budget -= remove
        var previousCR = false
        for scalar in text.unicodeScalars {
            let code = scalar.value
            defer { previousCR = code == 13 }
            if previousCR && code == 10 { continue }
            let key: SpecialKey
            switch code {
            case 10, 13: key = .enter
            case 8: key = .backspace
            case 9: key = .tab
            case 27: key = .escape
            case 127: key = .delete
            case 0...31, 128...159:
                result.unsupportedCount += 1
                continue
            default:
                result.tap(code <= 255 ? code : 0x01000000 | code, scalar: scalar)
                continue
            }
            if accept(key, .text, now) { result.tap(key.rawValue) }
        }
    }

    private mutating func press(_ key: SpecialKey, _ source: Source?, _ now: UInt64, _ result: inout ControlResult) {
        switch key {
        case .backspace: delete(1, 0, .scalar, source, now, &result)
        case .delete:
            if composition?.isEmpty != false { delete(0, 1, .scalar, source, now, &result) }
        default:
            if key == .enter {
                var budget = Self.limit
                finish(now, &budget, &result)
            }
            if accept(key, source, now) { result.tap(key.rawValue) }
        }
    }

    private mutating func delete(_ before: Int, _ after: Int, _ unit: Edit.Unit,
                                 _ source: Source?, _ now: UInt64, _ result: inout ControlResult) {
        var remaining = max(0, before)
        if remaining > 0 && !accept(.backspace, source, now) { remaining -= 1 }
        while remaining > 0, let scalar = composition?.unicodeScalars.popLast() {
            remaining -= unit == .utf16 && scalar.value > 0xffff ? 2 : 1
        }
        let back = min(Self.limit, max(0, remaining))
        marked = max(0, marked - back)
        for _ in 0..<back { result.tap(SpecialKey.backspace.rawValue) }
        var forward = min(Self.limit - back, max(0, after))
        if forward > 0 && !accept(.delete, source, now) { forward -= 1 }
        for _ in 0..<forward { result.tap(SpecialKey.delete.rawValue) }
    }

    /// The first occurrence from each other path is an echo. Repeats restart the window.
    /// Visible controls represent explicit taps, independent of the keyboard's callbacks.
    private mutating func accept(_ key: SpecialKey, _ source: Source?, _ now: UInt64) -> Bool {
        guard let source else { return true }
        if let old = last, old.key == key, now >= old.time, now - old.time <= 50,
           !old.sources.contains(source) {
            last?.sources.insert(source)
            return false
        }
        last = Press(key: key, time: now, sources: [source])
        return true
    }
}
