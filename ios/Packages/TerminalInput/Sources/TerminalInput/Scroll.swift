import Shell

/// A bounded observer of the filtered stream. No terminal payload is retained.
/// Keep Android's 15-parameter limit, including empty fields and colon separators.
struct Modes {
    private enum State { case ground, escape, csi, string, ignore }
    private var state = State.ground
    private var parameters: [Int] = []
    private var question = false
    private var soft = false
    private var mouse = false { didSet { note(mouse != oldValue) } }
    private var format = KeyStroke.WheelFormat.x10 { didSet { note(format != oldValue) } }
    private var alternateScroll = true { didSet { note(alternateScroll != oldValue) } }
    private var alternate = false { didSet { note(alternate != oldValue) } }
    /// Counts each change of who takes the wheel and how, also those that one chunk makes and undoes.
    private(set) var programs = 0
    private mutating func note(_ changed: Bool) { if changed { programs += 1 } }
    private var pendingRows = 0
    private(set) var cursor = false
    private(set) var keypad = false
    private(set) var newline = false
    private(set) var showsCursor = true
    /// The program emptied the screen since somebody last asked.
    var cleared = false

    mutating func feed(_ bytes: [UInt8]) {
        for byte in bytes {
            if byte == 27 { state = .escape; continue }
            if byte == 24 || byte == 26 { state = .ground; continue }
            if byte < 32 || byte == 127 {
                if byte == 7 && state == .string { state = .ground }
                continue
            }
            switch state {
            case .ground, .string: break
            case .ignore:
                if (64...126).contains(byte) { state = .ground }
            case .escape:
                state = .ground
                switch byte {
                case 91:
                    state = .csi
                    question = false
                    soft = false
                    parameters.removeAll(keepingCapacity: true)
                case 93, 80, 88, 94, 95: state = .string
                case 99:
                    let count = programs + 1
                    self = Modes()
                    programs = count
                case 61, 62: keypad = byte == 61
                default: break
                }
            case .csi: csi(byte)
            }
        }
    }

    private mutating func csi(_ byte: UInt8) {
        if soft {
            if byte == 112 {
                mouse = false
                cursor = false
                keypad = false
                newline = false
                showsCursor = true
                pendingRows = 0
            }
            state = .ground
        } else if byte == 63 && parameters.isEmpty && !question {
            question = true
        } else if byte == 33 && !question {
            soft = true
        } else if (48...57).contains(byte) || byte == 59 || byte == 58 {
            if parameters.isEmpty { parameters.append(0) }
            guard parameters.count <= 15 else { return }
            if byte == 59 || byte == 58 {
                parameters.append(0)
            } else {
                let i = parameters.count - 1
                parameters[i] = min(9999, parameters[i] * 10 + Int(byte - 48))
            }
        } else if byte == 104 || byte == 108 {
            for mode in parameters.prefix(15) { apply(mode, set: byte == 104) }
            state = .ground
        } else {
            if byte == 74, !question, parameters.first ?? 0 > 1 { cleared = true }
            state = byte < 64 ? .ignore : .ground
        }
    }

    private mutating func apply(_ mode: Int, set: Bool) {
        guard question else {
            if mode == 20 { newline = set }
            return
        }
        switch mode {
        case 1: cursor = set
        case 25: showsCursor = set
        case 1000, 1002, 1003:
            if mouse != set { pendingRows = 0 }
            mouse = set
        case 1005: format = set ? .utf8 : .x10
        case 1006: format = set ? .sgr : .x10
        case 1015: format = set ? .rxvt : .x10
        case 1007: alternateScroll = set
        case 47, 1047, 1049: alternate = set
        default: break
        }
    }

    /// The program takes the wheel, so nothing here scrolls.
    func takesScroll(alternate: Bool) -> Bool { mouse || (alternate && alternateScroll) }

    mutating func discardTravel() { pendingRows = 0 }

    /// nil means local history. A partial wheel notch is consumed remotely.
    mutating func scroll(_ rows: Int, at cell: Cell, alternate: Bool) -> (KeyStroke, Int)? {
        if mouse {
            if (rows > 0) != (pendingRows > 0) { pendingRows = 0 }
            pendingRows += rows
            let count = pendingRows / 3
            pendingRows %= 3
            return (.wheel(up: rows > 0, column: cell.column, row: cell.row, format: format), abs(count))
        }
        guard alternate && alternateScroll else { return nil }
        return (.special(rows > 0 ? .up : .down, cursor: cursor), abs(rows))
    }
}

public enum Drag: Sendable {
    case begin, longPress, pinch, select, end
    case move(x: Double, y: Double, dx: Double, dy: Double)
}

struct DragState {
    var active = false
    var started = false
    var travel = 0.0
}

extension TerminalInput {
    public func scroll(rows: Int, at cell: Cell = Cell(0, 0)) {
        guard rows != 0, selection == nil else { return }
        // A single malformed pointer sample must not enqueue unbounded input.
        let step = max(-10_000, min(10_000, rows))
        guard lease != nil, let (key, count) = modes.scroll(step, at: cell, alternate: frame.alternate) else {
            scrollLocally(step)
            return
        }
        if count > 0 { enqueueWheel(key, times: count) }
    }

    /// The recognizer supplies total travel through the first threshold crossing,
    /// then deltas. A cancelled gesture stays cancelled until the next begin.
    public func drag(_ event: Drag, grid: Grid) {
        switch event {
        case .begin: dragState = DragState(active: selection == nil)
        case .longPress, .pinch, .select, .end: dragState = DragState()
        case .move(let x, let y, let dx, let dy):
            guard dragState.active, selection == nil, grid.columns > 0, grid.rows > 0,
                  grid.widthPixels > 0, grid.heightPixels > 0,
                  x.isFinite, y.isFinite, dx.isFinite, dy.isFinite else { return }
            // UIKit may begin a drag with no travel at all, which says nothing about its direction.
            guard dx != 0 || dy != 0 else { return }
            guard dragState.started || abs(dy) > abs(dx) else { dragState = DragState(); return }
            dragState.started = true
            let height = Double(grid.heightPixels) / Double(grid.rows)
            dragState.travel += dy
            let rows = Int(min(10_000, max(-10_000, dragState.travel / height)))
            guard rows != 0 else { return }
            dragState.travel.formTruncatingRemainder(dividingBy: height)
            func index(_ position: Double, _ pixels: Int, _ cells: Int) -> Int {
                let fraction = max(0, min(1, position / Double(pixels)))
                return min(cells - 1, Int(fraction * Double(min(cells, 65535))))
            }
            scroll(rows: rows, at: Cell(index(x, grid.widthPixels, grid.columns), index(y, grid.heightPixels, grid.rows)))
        }
    }
}
