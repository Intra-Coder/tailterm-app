import Foundation
import Shell
import Synchronization

public struct TerminalFont: Sendable, Equatable {
    /// 12 at the standard text size of the system, never more than 20 by itself.
    private var initial = 12.0
    /// What the owner chose, which no longer follows the system.
    private var chosen: Double?
    public var size: Double { chosen ?? initial }
    public var canGrow: Bool { size < 30 }
    public var canShrink: Bool { size > 6 }
    public init() {}
    /// `scaled` is 12 in the text size of the system.
    public mutating func follow(_ scaled: Double) {
        if scaled.isFinite { initial = min(20, max(6, scaled)) }
    }
    public mutating func reset() { chosen = nil }
    public mutating func larger() { chosen = min(30, size.rounded(.down) + 1) }
    public mutating func smaller() { chosen = max(6, size.rounded(.up) - 1) }
    public mutating func pinch(_ scale: Double) {
        if scale.isFinite { chosen = min(30, max(6, size * scale)) }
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
    func reply(to query: TerminalQuery) -> TerminalReply?
    func feed(_ bytes: [UInt8])
    func resize(columns: Int, rows: Int)
    func row(_ absolute: Int) -> Row
    func bookmark(_ cell: Cell) -> @MainActor () -> Cell?
    func watch(_ range: ClosedRange<Cell>) -> @MainActor () -> Bool
    var cursor: Cell { get }
    /// The same, but one past the last column when the row is full and the next letter goes to another.
    var edge: Cell { get }
    func runs(_ rows: Range<Int>) -> [[TextRun]]
}

extension Screen {
    func reply(to query: TerminalQuery) -> TerminalReply? { nil }
}

@MainActor
public final class TerminalInput {
    let screen: any Screen
    let session: any Session
    var frame: Frame
    var modes = Modes()
    var dragState = DragState()
    var keyboard = Keyboard() { didSet { changed?() } }
    var lease: Lease? { didSet { changed?() } }
    var period = InputPeriod()
    /// For the wheel only: the program that is there now. At the prompt after it, an arrow and an Enter would
    /// run an old command, and another program would take its reports for keys.
    private(set) var program = InputPeriod()
    /// Earlier ones with a write that the connection had not finished.
    var leaving: [InputPeriod] = []
    var ended = false
    private var reading = false
    var tail: Task<Void, Never>?
    /// What the owner did and the Shell does not have yet, in order. The first one may be on its way.
    var queue: [Turn] = []
    var replies: [PendingReply] = []
    /// The one whose question is open.
    var asking: Turn?
    var running = 0
    var drains: [CheckedContinuation<Void, Never>] = []
    private(set) var newOutput = false
    var voice = Voice()
    // Keep the original cell even while a wider row starts before it.
    private var anchorColumn = 0
    private let pasteMode = Mutex(false)

    /// Shell reads this synchronously at the point of transmission.
    public nonisolated var bracketedPaste: Bool { pasteMode.withLock { $0 } }

    /// The view redraws and reads the state again: after output, a scroll, a selection, or a write
    /// that found the Lease gone.
    public var changed: (@MainActor () -> Void)?
    /// Something that was accepted will not go out.
    public var lost: (@MainActor (Loss) -> Void)?
    /// The Machine sent something, already on the screen.
    public var received: (@MainActor () -> Void)?

    public var font = TerminalFont() { didSet { changed?() } }
    public private(set) var back = 0 { didSet { changed?() } }
    public internal(set) var selection: Selection? { didSet { changed?() } }
    public internal(set) var pending: PasteRequest? { didSet { changed?() } }
    public internal(set) var latched: KeyStroke.Modifiers = [] { didSet { changed?() } }

    init(session: any Session, screen: any Screen) {
        self.session = session
        self.screen = screen
        frame = screen.frame
    }

    /// Reopen the reader without recreating the emulator. Only the alternate
    /// buffer is discarded. The primary cursor and history belong to the tab.
    public func beginAttempt() {
        guard ended else { return }
        ended = false
        leaving.removeAll()
        period = InputPeriod()
        program.invalidate()
        program = InputPeriod()
        resetModesForAttempt()

        // SwiftTerm copies the alternate cursor to the primary buffer when it
        // changes buffers. Append below primary output even when that cursor
        // is on an earlier line, without scrolling away a reader's bookmark.
        let last = (frame.live...frame.last).reversed().first { row in
            screen.row(row).cells.contains { !$0.isEmpty && $0 != " " }
        }
        if let last, screen.cursor.row <= last {
            let row = last - frame.live + 1
            receive(.output(Array("\u{1B}[\(row);1H\r\n".utf8)))
        } else if screen.cursor.column > 0 {
            receive(.output([13]))
        }
    }

    func resetModesForAttempt() {
        receive(.output(Array("\u{18}\u{1B}[?1047l\u{1B}[!p\u{1B}[?1000;1002;1003;1005;1006;1015;2004l\u{1B}[?1007h".utf8)))
    }

    /// The Session owner runs one reader independently of the view. A nil
    /// result stops this reading only. Report the first end once per attempt.
    public func read(onCopy: (String, CopyOrigin?) -> Void) async -> EndReason? {
        guard !reading, !ended else { return nil }
        reading = true
        defer { reading = false }
        while let delivery = await session.nextTerminalDelivery() {
            switch delivery {
            case .query(let query, let origin):
                if !Task.isCancelled { respond(to: query, from: origin) }
                continue
            case .event(let event):
                // An event returned before cancellation is ours to apply.
                receive(event)
                switch event {
                case .output: break
                case .copy(let text, let origin): onCopy(text, origin)
                case .ended(let reason): return reason
                }
            }
        }
        return nil
    }

    func receive(_ event: SessionEvent) {
        guard !ended else { return }
        defer { changed?() }
        switch event {
        case .output(let bytes):
            let survives = selection.map { screen.watch($0.range) }
            let before = (modes.programs, frame.alternate)
            modes.feed(bytes)
            screen.feed(bytes)
            update(resized: false, anchor: Cell(anchorColumn, top))
            if before != (modes.programs, frame.alternate) {
                program.invalidate()
                program = InputPeriod()
            }
            if survives?() == false { clearSelection() }
            if let current = selection, current.range.lowerBound.row < frame.first {
                let high = current.range.upperBound
                selection = high.row < frame.first ? nil : current.remapped(Cell(0, frame.first), high)
            }
            if modes.cleared {
                modes.cleared = false
                startOver(at: frame.live)
            }
            received?()
        case .copy: break
        case .ended:
            ended = true
            if lease == nil { giveUpAll() } else { setLease(nil) }
        }
    }

    public func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        let origin = Cell(anchorColumn, top)
        let reading = back > 0 ? screen.bookmark(origin) : nil
        let start = selection.map { screen.bookmark($0.range.lowerBound) }
        let end = selection.map { screen.bookmark($0.range.upperBound) }
        let fragile = selection.map { fragilePart($0.range) }
        let text = fragile.map { copy($0).text }
        let mark = fragile.map { screen.bookmark($0.lowerBound) }
        let heard = voiceMark
        screen.resize(columns: columns, rows: rows)
        moveVoice(to: heard())
        update(resized: true, anchor: reading == nil ? origin : reading?())
        if let current = selection {
            // An end that left the history takes the selection with it: half of it is not what was chosen.
            guard let high = end?(), let low = start?() else { clearSelection(); return }
            selection = low <= high ? current.remapped(low, high) : nil
            // Nothing else than what the owner chose may ever be copied.
            let first = mark?() ?? low
            if first > high || copy(first...high).text != text { clearSelection() }
        }
    }

    /// The part of a selection whose text a new size may change: SwiftTerm truncates the alternate
    /// screen and the line of the cursor, and reflows all the others whole. A short selection is
    /// compared from end to end. A full history would stop the screen for seconds at each turn.
    private func fragilePart(_ range: ClosedRange<Cell>) -> ClosedRange<Cell> {
        guard !frame.alternate, range.upperBound.row - range.lowerBound.row > 500 else { return range }
        var row = min(screen.cursor.row, frame.live)
        while row > range.lowerBound.row, screen.row(row).wrapped { row -= 1 }
        return max(range.lowerBound, Cell(0, min(row, range.upperBound.row)))...range.upperBound
    }

    var top: Int { frame.live - back }

    private func update(resized: Bool, anchor: Cell?) {
        let old = frame
        frame = screen.frame
        pasteMode.withLock { $0 = frame.bracketed }
        if old.alternate != frame.alternate || (!resized && frame.live < old.live) {
            clearSelection()
            toEnd()
            if old.alternate != frame.alternate { skipSpoken() }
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
        forgetNewOutput()
        dragState = DragState()
    }

    func scrollLocally(_ rows: Int) {
        guard !frame.alternate else { return }
        anchorColumn = 0
        let limit = frame.live - frame.first
        back = min(limit, max(0, back + max(-limit, min(limit, rows))))
        if back == 0 { forgetNewOutput() }
    }

    private func forgetNewOutput() {
        newOutput = false
        voice.toldNewOutput = false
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
