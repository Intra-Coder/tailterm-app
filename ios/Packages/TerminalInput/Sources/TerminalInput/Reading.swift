import Shell
import Synchronization

public struct TerminalFont: Sendable {
    public private(set) var size = 12.0
    public var canGrow: Bool { size < 30 }
    public var canShrink: Bool { size > 6 }
    public init() {}
    public mutating func larger() { size = min(30, size.rounded(.down) + 1) }
    public mutating func smaller() { size = max(6, size.rounded(.up) - 1) }
    public mutating func pinch(_ scale: Double) {
        if scale.isFinite { size = min(30, max(6, size * scale)) }
    }
}

public enum EndButton: Sendable { case hidden, visible, newOutput }

/// Inclusive, zero-based. Gesture positions are relative to the visible area.
public struct Cell: Sendable, Comparable {
    public let column, row: Int
    public init(_ column: Int, _ row: Int) { self.column = column; self.row = row }
    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.row, lhs.column) < (rhs.row, rhs.column)
    }
}

struct Frame {
    let first, live, rows, columns: Int
    let alternate: Bool
    var bracketed = false
    var last: Int { live + rows - 1 }
}

@MainActor protocol Screen: AnyObject {
    var frame: Frame { get }
    func feed(_ bytes: [UInt8])
    func resize(columns: Int, rows: Int)
    func row(_ absolute: Int) -> Row
    func bookmark(_ cell: Cell) -> @MainActor () -> Cell?
    func watch(_ range: ClosedRange<Cell>) -> @MainActor () -> Bool
}

@MainActor
public final class TerminalInput {
    let screen: any Screen
    let session: any Session
    var frame: Frame
    var modes = Modes()
    var dragState = DragState()
    var keyboard = Keyboard()
    var lease: Lease?
    var period = InputPeriod()
    var ended = false
    private var reading = false
    var tail: Task<Void, Never>?
    private var newOutput = false
    // Keep the original cell even while a wider row starts before it.
    private var anchorColumn = 0
    private let pasteMode = Mutex(false)

    /// Shell reads this synchronously at the point of transmission.
    public nonisolated var bracketedPaste: Bool { pasteMode.withLock { $0 } }

    public var font = TerminalFont()
    public private(set) var back = 0
    public internal(set) var selection: Selection?
    public internal(set) var pending: PasteRequest?
    public internal(set) var latched: KeyStroke.Modifiers = []

    init(session: any Session, screen: any Screen) {
        self.session = session
        self.screen = screen
        frame = screen.frame
    }

    /// The Session owner runs one reader independently of the view. A nil
    /// result stops this reading only. Report the first end once per attempt.
    public func read(onCopy: (String) -> Void) async -> EndReason? {
        guard !reading, !ended else { return nil }
        reading = true
        defer { reading = false }
        while let event = await session.next() {
            // An event returned before cancellation is ours to apply.
            receive(event)
            switch event {
            case .output: break
            case .copy(let text): onCopy(text)
            case .ended(let reason): return reason
            }
        }
        return nil
    }

    func receive(_ event: SessionEvent) {
        guard !ended else { return }
        switch event {
        case .output(let bytes):
            let survives = selection.map { screen.watch($0.range) }
            modes.feed(bytes)
            screen.feed(bytes)
            update(resized: false, anchor: Cell(anchorColumn, top))
            if survives?() == false { clearSelection() }
            if let current = selection, current.range.lowerBound.row < frame.first {
                let high = current.range.upperBound
                selection = high.row < frame.first ? nil : current.remapped(Cell(0, frame.first), high)
            }
        case .copy: break
        case .ended:
            ended = true
            setLease(nil)
        }
    }

    public func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        let origin = Cell(anchorColumn, top)
        let reading = back > 0 ? screen.bookmark(origin) : nil
        let previousText = selectedText()?.text
        let start = selection.map { screen.bookmark($0.range.lowerBound) }
        let end = selection.map { screen.bookmark($0.range.upperBound) }
        screen.resize(columns: columns, rows: rows)
        update(resized: true, anchor: reading == nil ? origin : reading?())
        if let current = selection {
            guard let high = end?() else { clearSelection(); return }
            let low = start?() ?? Cell(0, frame.first)
            selection = low <= high ? current.remapped(low, high) : nil
            // The cursor line and alternate screen may be truncated instead of reflowed.
            if selectedText()?.text != previousText { clearSelection() }
        }
    }

    var top: Int { frame.live - back }

    private func update(resized: Bool, anchor: Cell?) {
        let old = frame
        frame = screen.frame
        pasteMode.withLock { $0 = frame.bracketed }
        if old.alternate != frame.alternate || (!resized && frame.live < old.live) {
            clearSelection()
            toEnd()
        } else if back > 0 {
            let origin = anchor ?? Cell(0, frame.first)
            back = max(0, frame.live - max(frame.first, origin.row))
            anchorColumn = back > 0 && origin.row >= frame.first ? origin.column : 0
            newOutput = back > 0 && (newOutput || (!resized && frame.live > old.live))
        }
    }

    public func button(space: Double) -> EndButton {
        guard back > 0, space >= 48, selection == nil else { return .hidden }
        return newOutput ? .newOutput : .visible
    }

    public func toEnd() {
        back = 0
        anchorColumn = 0
        newOutput = false
        dragState = DragState()
    }

    func scrollLocally(_ rows: Int) {
        guard !frame.alternate else { return }
        anchorColumn = 0
        let limit = frame.live - frame.first
        back = min(limit, max(0, back + max(-limit, min(limit, rows))))
        if back == 0 { newOutput = false }
    }
}

public struct VisibleLine: Sendable, CustomStringConvertible, CustomReflectable {
    public let text: String
    public let wrapped: Bool
    public var description: String { "VisibleLine" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension TerminalInput: CustomStringConvertible, CustomReflectable {
    public nonisolated var description: String { "TerminalInput" }
    public nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }

    public var firstVisibleRow: Int { top }

    public func visibleLine(_ index: Int) -> VisibleLine? {
        guard (0..<frame.rows).contains(index) else { return nil }
        let line = screen.row(top + index)
        return VisibleLine(text: line.slice(from: 0, through: frame.columns - 1), wrapped: line.wrapped)
    }
}
