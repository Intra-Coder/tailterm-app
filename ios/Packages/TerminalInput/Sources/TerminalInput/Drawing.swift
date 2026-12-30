import Foundation

/// What the view draws. The colours themselves belong to the app's scheme.
public enum TextColor: Sendable, Equatable {
    /// The terminal's own foreground or background.
    case standard
    case palette(UInt8), rgb(UInt8, UInt8, UInt8)
}

public struct TextStyle: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let bold = Self(rawValue: 1)
    public static let dim = Self(rawValue: 2)
    public static let italic = Self(rawValue: 4)
    public static let underline = Self(rawValue: 8)
    public static let struck = Self(rawValue: 16)
    public static let hidden = Self(rawValue: 32)
    public static let inverse = Self(rawValue: 64)
}

/// Cells in a row that look alike. Anything but ASCII is alone in its run, because a fallback font
/// may have another advance and must not push the cells after it out of the grid.
public struct TextRun: Sendable, CustomStringConvertible, CustomReflectable {
    public let column: Int
    public internal(set) var width: Int
    public internal(set) var text: String
    public let foreground, background: TextColor
    public internal(set) var style: TextStyle
    public var description: String { "TextRun" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    private var isPlain: Bool { text.utf8.count == width }

    static func joined(_ cells: [TextRun]) -> [TextRun] {
        var runs: [TextRun] = []
        for cell in cells {
            if let last = runs.last, last.isPlain, cell.isPlain, last.foreground == cell.foreground,
               last.background == cell.background, last.style == cell.style {
                runs[runs.count - 1].text += cell.text
                runs[runs.count - 1].width += cell.width
            } else {
                runs.append(cell)
            }
        }
        return runs
    }
}

extension Screen {
    var cursor: Cell { Cell(0, frame.live) }
    var edge: Cell { cursor }
    func runs(_ rows: Range<Int>) -> [[TextRun]] { rows.map { _ in [] } }
}

extension TerminalInput {
    public var columns: Int { frame.columns }
    public var rows: Int { frame.rows }

    /// The visible rows, in one consistent reading of the emulator.
    public func visibleRuns() -> [[TextRun]] { screen.runs(top..<(top + frame.rows)) }

    /// In visible coordinates. nil while the program hides it, after the end, or above the last rows.
    public var cursor: Cell? {
        guard modes.showsCursor, !ended else { return nil }
        let cell = screen.cursor
        let row = cell.row - top
        return (0..<frame.rows).contains(row) ? Cell(cell.column, row) : nil
    }

    /// This window has the Session and may type. False as soon as a write finds the Lease gone.
    public var canWrite: Bool { lease != nil }

    /// The provisional text of a composition, still only on this side.
    public var markedText: String? { keyboard.marked }
    /// What the keyboard chose inside it, in UTF-16. The end when it chose nothing.
    public var markedSelection: NSRange {
        let length = (keyboard.marked ?? "").utf16.count
        return keyboard.selected ?? NSRange(location: length, length: 0)
    }

    /// The next scroll moves the history here. Only then may a gesture coast after the finger left.
    public var scrollsLocally: Bool { lease == nil || !modes.takesScroll(alternate: frame.alternate) }
}
