#if canImport(SwiftTerm)
import Shell
import SwiftTerm

extension TerminalInput {
    public convenience init(session: any Session, columns: Int = 80, rows: Int = 24) {
        self.init(session: session, screen: SwiftTermScreen(columns: columns, rows: rows))
    }
}

/// Keep SwiftTerm's own viewport at the live edge. Read by absolute row so a
/// recycled ring slot can never stand for an older row. Never copy all 10k rows on feed.
@MainActor final class SwiftTermScreen: Screen {
    let delegate = ReadOnlyDelegate()
    let terminal: Terminal

    init(columns: Int, rows: Int) {
        var options = TerminalOptions(cols: max(2, columns), rows: max(1, rows))
        options.scrollback = 10_000
        options.kittyClipboardPolicy = []
        options.kittyGraphics.storageLimitBytesPerScreen = 0
        options.inlineImages.maximumPixelDimension = 0
        options.enableSixelReported = false
        options.enableOsc8Hyperlinks = false
        options.maximumOscBytes = 100_016
        terminal = Terminal(delegate: delegate, options: options)
        terminal.silentLog = true
        terminal.registerOscHandler(code: 1337) { _ in }
    }

    var frame: Frame {
        let snapshot = terminal.contentSnapshot(region: .rows(0..<0))
        let alternate = snapshot.bufferKind == .alt
        let live = snapshot.liveTopRow
        return Frame(first: alternate ? live : snapshot.capturedRange.lowerBound, live: live,
                     rows: snapshot.dimensions.rows, columns: snapshot.dimensions.cols, alternate: alternate,
                     bracketed: snapshot.inputState.bracketedPasteMode)
    }

    func reply(to query: TerminalQuery) -> TerminalReply? {
        switch query {
        case .primaryAttributes: return .primaryAttributes()
        case .secondaryAttributes: return .secondaryAttributes()
        case .status(let dec): return .status(dec: dec)
        case .cursor(let dec):
            let cursor = terminal.getCursorLocation()
            return .cursor(dec: dec, row: cursor.y + 1, column: min(cursor.x + 1, frame.columns))
        case .privateMode(let mode):
            if !mode.isKnown { return .privateMode(mode, set: false) }
            if mode.number == 1047 { return .privateMode(mode, set: frame.alternate) }
            guard let set = delegate.mode(mode, in: terminal) else { return nil }
            return .privateMode(mode, set: set)
        }
    }

    func feed(_ bytes: [UInt8]) { terminal.feed(byteArray: bytes) }
    func resize(columns: Int, rows: Int) { terminal.resize(cols: columns, rows: rows) }

    // Only the logical line's first BufferLine survives both kinds of
    // reflow. Measure the cell from that line, excluding a wide-glyph gap.
    private func span(_ line: BufferLine, before next: BufferLine) -> Int {
        let n = line.count
        if n > 0, next.count > 0, !line.hasContent(index: n - 1),
           line.getWidth(index: n - 1) == 1, next.getWidth(index: 0) == 2 { return n - 1 }
        return n
    }

    func bookmark(_ cell: Cell) -> @MainActor () -> Cell? {
        var index = cell.row
        guard var head = terminal.getScrollInvariantLine(row: index) else { return { nil } }
        var offset = cell.column
        while head.isWrapped, let previous = terminal.getScrollInvariantLine(row: index - 1) {
            offset += span(previous, before: head)
            index -= 1
            head = previous
        }
        // Search from the live end. Reflow may have dropped thousands of
        // physical rows at the other end. No snapshots or text comparisons.
        return { [self, head, offset] in
            let bounds = frame
            var row = bounds.last
            while row >= bounds.first, terminal.getScrollInvariantLine(row: row) !== head { row -= 1 }
            guard row >= bounds.first else { return nil }
            var column = offset
            var line = head
            while row < bounds.last, let next = terminal.getScrollInvariantLine(row: row + 1), next.isWrapped {
                let length = span(line, before: next)
                if column < length { break }
                column -= length
                row += 1
                line = next
            }
            return Cell(min(bounds.columns - 1, column), row)
        }
    }

    // History is immutable until eviction or a reset. For the live part,
    // compare just the selected cells on lines the emulator actually touched.
    func watch(_ range: ClosedRange<Cell>) -> @MainActor () -> Bool {
        let last = range.upperBound.row
        let boundary = terminal.getScrollInvariantLine(row: last)
        let bounds = frame
        var checks: [@MainActor () -> Bool] = []
        for index in stride(from: max(bounds.live, range.lowerBound.row), through: last, by: 1) {
            guard let line = terminal.getScrollInvariantLine(row: index) else { return { false } }
            let start = index == range.lowerBound.row ? range.lowerBound.column : 0
            let end = index == last ? range.upperBound.column + 1 : bounds.columns
            let generation = line.generation
            let text = line.translateToString(startCol: start, endCol: min(end, line.count))
            checks.append { [self] in
                guard let current = terminal.getScrollInvariantLine(row: index) else { return true }
                return (current === line && current.generation == generation)
                    || current.translateToString(startCol: start, endCol: min(end, current.count)) == text
            }
        }
        return { [self] in
            terminal.getScrollInvariantLine(row: last) === boundary && checks.allSatisfy { $0() }
        }
    }

    var cursor: Cell {
        let snapshot = terminal.contentSnapshot(region: .rows(0..<0))
        return Cell(min(snapshot.cursorColumn, snapshot.dimensions.cols - 1), snapshot.cursorRow)
    }

    /// SwiftTerm keeps the cursor on the last column until the next letter, and does not say that the row is full.
    var edge: Cell {
        let cursor = cursor, last = frame.columns - 1
        guard cursor.column == last else { return cursor }
        let row = row(cursor.row)
        guard row.leading(last) != last || row.cells.last != " " else { return cursor }
        return Cell(last + 1, cursor.row)
    }

    func runs(_ rows: Range<Int>) -> [[TextRun]] {
        terminal.contentSnapshot(region: .rows(rows)).rows.map { line in
            var runs: [TextRun] = []
            var column = 0
            for cell in line.cells {
                defer { column += 1 }
                // The second column of a wide cell has no width of its own.
                if cell.width == 0 { continue }
                runs.append(TextRun(column: column, width: cell.width, text: cell.isBlank ? " " : cell.text,
                                    attribute: cell.attribute))
            }
            return TextRun.joined(runs)
        }
    }

    func row(_ absolute: Int) -> Row {
        let snapshot = terminal.contentSnapshot(region: .rows(absolute..<(absolute + 1)))
        guard let line = snapshot.rows.first else { return Row(cells: [], widths: [], wrapped: false) }
        // What the program hides on the screen is not copied nor read aloud either.
        return Row(cells: line.cells.map { $0.isBlank || $0.attribute.style.contains(.invisible) ? " " : $0.text },
                   widths: line.cells.map(\.width), wrapped: line.isWrapped)
    }
}

/// Titles, notices and bells of the Machine have no method here, so none of them reaches the app.
final class ReadOnlyDelegate: TerminalDelegate {
    private var modePrefix: [UInt8]?
    private var modeState: Bool?

    /// Ask SwiftTerm for one mode using bytes generated by the app. No remote output is being fed here.
    func mode(_ mode: TerminalQuery.Mode, in terminal: Terminal) -> Bool? {
        modeState = nil
        let question = "\u{1b}[?\(mode.number)$p"
        modePrefix = Array("?\(mode.number);".utf8)
        defer { modePrefix = nil }
        terminal.feed(byteArray: Array(question.utf8))
        return modeState
    }

    func send(source: Terminal, data: ArraySlice<UInt8>) {
        guard let prefix = modePrefix else { return }
        let body: ArraySlice<UInt8>
        if data.starts(with: [27, 91]) { body = data.dropFirst(2) }
        else if data.first == 0x9b { body = data.dropFirst() }
        else { return }
        guard body.count == prefix.count + 3, body.starts(with: prefix) else { return }
        switch Array(body.suffix(3)) {
        case [49, 36, 121]: modeState = true
        case [50, 36, 121]: modeState = false
        default: break
        }
    }
    // Written out, although SwiftTerm's defaults are the same: a new default must not open the clipboard.
    func clipboardCopy(source: Terminal, content: TerminalData) {}
    func clipboardRead(source: Terminal) -> TerminalData? { nil }
    func clipboardReadRequest(source: Terminal, selection: String) -> Bool { false }
    func kittyClipboardCapabilities(source: Terminal) -> KittyClipboardCapabilities { [] }
}

private extension TextRun {
    init(column: Int, width: Int, text: String, attribute: Attribute) {
        self.init(column: column, width: width, text: text, foreground: TextColor(attribute.fg),
                  background: TextColor(attribute.bg), style: [])
        for (theirs, ours) in [(CharacterStyle.bold, TextStyle.bold), (.dim, .dim), (.italic, .italic),
                               (.underline, .underline), (.crossedOut, .struck), (.invisible, .hidden),
                               (.inverse, .inverse)] where attribute.style.contains(theirs) {
            style.insert(ours)
        }
    }
}

private extension TextColor {
    init(_ color: Attribute.Color) {
        switch color {
        case .ansi256(let code): self = .palette(code)
        case .trueColor(let red, let green, let blue): self = .rgb(red, green, blue)
        case .defaultColor, .defaultInvertedColor: self = .standard
        }
    }
}
#endif
