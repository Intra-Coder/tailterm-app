import Shell

public enum SelectionMode: Sendable { case character, word, line, all, visible }

public struct Selection: Sendable {
    public let range: ClosedRange<Cell>
    let anchor, focus: Cell
    let mode: SelectionMode
    public internal(set) var finished = false

    func remapped(_ low: Cell, _ high: Cell) -> Selection {
        let forward = anchor <= focus
        return Selection(range: low...high, anchor: forward ? low : high, focus: forward ? high : low,
                         mode: mode, finished: finished)
    }
}

public enum CopyResult: Sendable, CustomStringConvertible, CustomReflectable {
    case empty, selectionInUse, copied(String)
    public var text: String? {
        if case .copied(let text) = self { return text }
        return nil
    }
    public var description: String { "CopyResult" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

struct Row: CustomStringConvertible, CustomReflectable {
    let cells: [String]
    let widths: [Int]
    let wrapped: Bool
    var description: String { "Row" }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    func leading(_ column: Int) -> Int {
        if column > 0, widths.indices.contains(column - 1), widths[column - 1] == 2 { return column - 1 }
        return column
    }

    func word(_ column: Int) -> ClosedRange<Int> {
        guard !cells.isEmpty else { return column...column }
        func isWord(_ index: Int) -> Bool {
            guard let c = cells[leading(index)].first else { return false }
            return c.isLetter || c.isNumber || c == "_"
        }
        var start = leading(min(column, cells.count - 1))
        if !isWord(start), let last = cells.indices.last(where: isWord), last < start { start = last }
        var end = start
        let target = isWord(start)
        while start > 0 && isWord(start - 1) == target { start -= 1 }
        while end + 1 < cells.count && isWord(end + 1) == target { end += 1 }
        return start...end
    }

    func slice(from start: Int, through end: Int) -> String {
        var result = ""
        var column = leading(start)
        while column <= end && column < cells.count {
            result += cells[column]
            column += max(1, widths[column])
        }
        return result
    }
}

extension TerminalInput {
    public func select(_ mode: SelectionMode, at start: Cell = Cell(0, 0), through end: Cell? = nil) {
        func absolute(_ cell: Cell) -> Cell {
            Cell(max(0, min(frame.columns - 1, cell.column)), top + max(0, min(frame.rows - 1, cell.row)))
        }
        select(mode, anchor: absolute(start), focus: absolute(end ?? start))
    }

    private func select(_ mode: SelectionMode, anchor: Cell, focus: Cell) {
        var low = min(anchor, focus)
        var high = max(anchor, focus)
        switch mode {
        case .all, .visible:
            low = Cell(0, mode == .all ? frame.first : top)
            high = Cell(frame.columns - 1, mode == .all ? frame.last : top + frame.rows - 1)
        case .line:
            low = Cell(0, low.row)
            high = Cell(frame.columns - 1, high.row)
        case .word:
            low = Cell(screen.row(low.row).word(low.column).lowerBound, low.row)
            high = Cell(screen.row(high.row).word(high.column).upperBound, high.row)
        case .character: break
        }
        selection = Selection(range: low...high, anchor: anchor, focus: focus, mode: mode)
        dragState = DragState()
    }

    public func clearSelection() { selection = nil }

    func consumeSelectionKey(_ key: KeyStroke.Key) -> Bool {
        guard let current = selection else { return false }
        let dx, dy: Int
        switch key {
        case .up: (dx, dy) = (0, -1)
        case .down: (dx, dy) = (0, 1)
        case .left: (dx, dy) = (-1, 0)
        case .right: (dx, dy) = (1, 0)
        case .enter: selection?.finished = true; return true
        case .escape: clearSelection(); return true
        default: clearSelection(); return false
        }
        func moved(_ cell: Cell) -> Cell { Cell(cell.column + dx, cell.row + dy) }
        if current.finished {
            guard current.mode != .all, current.mode != .visible,
                  current.mode != .line || dx == 0 else { return true }
            let low = moved(current.range.lowerBound)
            let high = moved(current.range.upperBound)
            guard low.column >= 0, high.column < frame.columns,
                  low.row >= frame.first, high.row <= frame.last else { return true }
            selection = current.remapped(low, high)
        } else {
            let next = moved(current.focus)
            let target = Cell(max(0, min(frame.columns - 1, next.column)), max(frame.first, min(frame.last, next.row)))
            select(current.mode, anchor: current.anchor, focus: target)
        }
        return true
    }

    public func selectedText() -> CopyResult? { selection.map { copy($0.range) } }

    public func copyScreen() -> CopyResult {
        guard selection == nil else { return .selectionInUse }
        return copy(Cell(0, top)...Cell(frame.columns - 1, top + frame.rows - 1))
    }

    private func copy(_ range: ClosedRange<Cell>) -> CopyResult {
        let start = range.lowerBound
        let end = range.upperBound
        var result = ""
        var line = screen.row(start.row)
        for index in start.row...end.row {
            let next = index < end.row ? screen.row(index + 1) : nil
            let last = index == end.row ? end.column : frame.columns - 1
            var piece = line.slice(from: index == start.row ? start.column : 0, through: last)
            if let next, next.wrapped {
                // Patch 0001 removes just one gap before a double-width glyph.
                if next.widths.first == 2 && piece.last == " " { piece.removeLast() }
            } else {
                while piece.last?.isWhitespace == true { piece.removeLast() }
                if next != nil { piece += "\n" }
            }
            result += piece
            if let next { line = next }
        }
        while result.last?.isWhitespace == true { result.removeLast() }
        let text = String(result.drop(while: { $0 == "\n" }))
        return text.isEmpty ? .empty : .copied(text)
    }
}
