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
@MainActor private final class SwiftTermScreen: Screen {
    private let delegate = ReadOnlyDelegate()
    private let terminal: Terminal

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

    func row(_ absolute: Int) -> Row {
        let snapshot = terminal.contentSnapshot(region: .rows(absolute..<(absolute + 1)))
        guard let line = snapshot.rows.first else { return Row(cells: [], widths: [], wrapped: false) }
        return Row(cells: line.cells.map { $0.isBlank ? " " : $0.text },
                   widths: line.cells.map(\.width), wrapped: line.isWrapped)
    }
}

private final class ReadOnlyDelegate: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
    func clipboardReadRequest(source: Terminal, selection: String) -> Bool { false }
    func kittyClipboardCapabilities(source: Terminal) -> KittyClipboardCapabilities { [] }
}
#endif
