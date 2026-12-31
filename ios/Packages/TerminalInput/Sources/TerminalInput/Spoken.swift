import Shell

/// What VoiceOver has already had of the output.
struct Voice {
    /// The first cell that it has not. It may be one past the last column.
    var next = Cell(0, 0)
    /// The beginning of that line was told. The rest of it waits until the line ends.
    var told = false
    /// What was told of that row, to know a line written over from a cursor that only moved. nil when nobody listened.
    var line: String?
    /// The rows on the screen when somebody last listened. A cursor that goes up to one that is the same only moved.
    var seen: [Int: String] = [:]
    var toldNewOutput = false
}

extension TerminalInput {
    /// Whatever is on the screen now stays untold.
    public func skipSpoken() {
        voice.next = screen.edge
        // On an empty row nothing was skipped, so a question that comes there is told.
        voice.told = voice.next.column > 0
        voice.line = nil
        voice.seen = [:]
    }

    /// The same text after a new size. What was never told stays so.
    func moveVoice(to cell: Cell?) {
        voice.next = cell ?? Cell(0, screen.frame.first)
        voice.told = voice.told && cell != nil
        if voice.line != nil { remember() }
    }

    /// The end of what was told, as a letter that a new size takes along.
    var voiceMark: @MainActor () -> Cell? {
        let next = voice.next
        guard next.column > 0 else { return screen.bookmark(next) }
        let last = screen.bookmark(Cell(next.column - 1, next.row))
        return { last().map { Cell($0.column + 1, $0.row) } }
    }

    private var toldPart: String {
        voice.next.column > 0 ? screen.row(voice.next.row).slice(from: 0, through: voice.next.column - 1) : ""
    }

    /// The output since the last time, from the screen alone: what the owner types is heard only if the
    /// Machine echoes it. A long block is its last three lines and how many came before. nil when
    /// there is nothing to say, as while a line is being typed or a full-screen program draws.
    public func takeSpoken() -> String? {
        let cursor = screen.edge
        guard back == 0 else {
            skipSpoken()
            guard newOutput, !voice.toldNewOutput else { return nil }
            voice.toldNewOutput = true
            return "Nova saída"
        }
        guard !frame.alternate else { skipSpoken(); return nil }
        if voice.next.row < frame.first { startOver(at: frame.first) }
        if cursor.row < voice.next.row {
            guard let row = firstNew(through: cursor.row) else { return nil }
            startOver(at: row)
        }
        // Written over from the beginning, as a counter does.
        if voice.told, let line = voice.line, line != toldPart { voice.next = Cell(0, voice.next.row) }
        var row = cursor.row
        while row > voice.next.row, screen.row(row).wrapped { row -= 1 }
        if row == voice.next.row {
            if voice.told { remember(); return nil }
            if row == cursor.row, cursor.column < voice.next.column { voice.next = Cell(0, row) }
            guard cursor > voice.next else { return nil }
        }
        let text = block(from: voice.next, through: cursor.row)
        skipSpoken()
        remember()
        return text
    }

    func startOver(at row: Int) {
        voice.next = Cell(0, row)
        voice.told = false
        voice.line = nil
        voice.seen = [:]
    }

    private func remember() {
        voice.line = toldPart
        voice.seen = Dictionary(uniqueKeysWithValues: (frame.live...frame.last).map { ($0, whole($0)) })
    }

    /// The cursor is above what was told: the screen was emptied or drawn again, or the cursor only moved.
    private func firstNew(through row: Int) -> Int? {
        if !voice.seen.isEmpty { return (min(frame.live, row)...row).first { voice.seen[$0] != nil && voice.seen[$0] != whole($0) } }
        return voice.told && (row + 1...voice.next.row).allSatisfy { whole($0).allSatisfy(\.isWhitespace) } ? row : nil
    }

    private func whole(_ row: Int) -> String { screen.row(row).slice(from: 0, through: frame.columns - 1) }

    private func block(from start: Cell, through last: Int) -> String? {
        func text(_ row: Int) -> String {
            screen.row(row).slice(from: row == start.row ? start.column : 0, through: frame.columns - 1)
        }
        func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }
        var first = start.row
        while first <= last, isBlank(text(first)) { first += 1 }
        var lines: [String] = []
        var row = last
        while row >= first, lines.count < 3 {
            var line = text(row)
            // A line longer than ten rows is cut, or it would never end.
            let limit = max(first, row - 9)
            while row > limit, screen.row(row).wrapped { row -= 1; line = text(row) + line }
            row -= 1
            while line.last?.isWhitespace == true { line.removeLast() }
            if !isBlank(line) { lines.insert(line, at: 0) }
        }
        guard !lines.isEmpty else { return nil }
        let more = row - first + 1
        if more > 0 { lines.append(more == 1 ? "mais 1 linha" : "mais \(more) linhas") }
        return lines.joined(separator: "\n")
    }
}

/// Tells the output in blocks: at most one per `pace`, and none over the one before it.
@MainActor
public final class SpokenOutput {
    private let input: TerminalInput
    private let pace: Duration
    private let allowed: @MainActor () -> Bool
    private let say: @MainActor (String) -> Void
    private var task: Task<Void, Never>?
    private var speaking = false

    public init(_ input: TerminalInput, pace: Duration = .seconds(1), allowed: @escaping @MainActor () -> Bool,
                say: @escaping @MainActor (String) -> Void) {
        self.input = input
        self.pace = pace
        self.allowed = allowed
        self.say = say
    }

    /// The Machine sent something.
    public func output() {
        guard allowed() else { return input.skipSpoken() }
        guard task == nil else { return }
        task = Task {
            // The rest of the block is usually right behind.
            try? await Task.sleep(for: pace / 4)
            while true {
                guard allowed() else { input.skipSpoken(); break }
                guard let text = input.takeSpoken() else { break }
                speaking = true
                say(text)
                // The system may never tell that it finished.
                for wait in 0..<10 where wait == 0 || speaking { try? await Task.sleep(for: pace) }
            }
            task = nil
        }
    }

    /// The voice reached the end of the last block, or was interrupted.
    public func finished() { speaking = false }
}
