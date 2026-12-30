import Testing
import Shell
@testable import TerminalInput

@MainActor
final class MemoryScreen: Screen {
    var lines = ["zero", "one", "two", "three", "four"].map { Row($0) }
    var first = 0
    var height = 2
    var alternate = false
    var frame: Frame {
        Frame(first: first, live: first + max(0, lines.count - height), rows: height,
              columns: 20, alternate: alternate)
    }
    var place: Cell?
    var cursor: Cell { place ?? Cell(0, frame.live) }
    var received: [UInt8] = []
    func feed(_ bytes: [UInt8]) { received += bytes }
    func bookmark(_ cell: Cell) -> @MainActor () -> Cell? { { cell } }
    func watch(_ range: ClosedRange<Cell>) -> @MainActor () -> Bool { { true } }
    func resize(columns: Int, rows: Int) { height = rows }
    func row(_ absolute: Int) -> Row {
        lines.indices.contains(absolute - first) ? lines[absolute - first] : Row("")
    }
}

@MainActor @Test func fontPerTab() async {
    let a = await Fixture().input
    let b = await Fixture().input
    a.font.larger()
    #expect(a.font.size == 13)
    a.font.smaller()
    a.font.pinch(1.05)
    #expect(abs(a.font.size - 12.6) < 0.001)
    a.font.smaller()
    #expect(a.font.size == 12)
    a.font.pinch(1.05)
    a.font.larger()
    #expect(a.font.size == 13)
    a.font.pinch(99)
    a.font.larger()
    #expect(a.font.size == 30 && !a.font.canGrow)
    a.font.pinch(0.01)
    a.font.smaller()
    #expect(a.font.size == 6 && !a.font.canShrink)
    #expect(b.font.size == 12)
}

@Test func theFontStartsWithTheSystem() {
    var font = TerminalFont()
    #expect(font.size == 12)
    font.follow(13.5)
    #expect(font.size == 13.5)
    font.follow(37)
    #expect(font.size == 20)
    // The owner goes further than the system, and then keeps the size.
    for _ in 0..<15 { font.larger() }
    #expect(font.size == 30)
    font.follow(12)
    #expect(font.size == 30)
    font.pinch(0.5)
    #expect(font.size == 15)
    font.reset()
    #expect(font.size == 12)
    font.follow(16)
    #expect(font.size == 16)
    font.follow(.nan)
    #expect(font.size == 16)
}

@MainActor @Test func anchoredReading() async {
    let f = await Fixture()
    let input = f.input
    input.scroll(rows: 2)
    #expect(input.copyScreen().text == "one\ntwo")
    #expect(input.button(space: 47) == .hidden)
    #expect(input.button(space: 48) == .visible)
    input.resize(columns: 20, rows: 1)
    #expect(input.button(space: 48) == .visible)
    f.screen.lines.append(Row("five"))
    f.program("x")
    #expect(input.copyScreen().text == "one")
    #expect(input.button(space: 48) == .newOutput)
    f.screen.lines.removeFirst()
    f.screen.first += 1
    f.screen.lines.append(Row("six"))
    f.program("x")
    #expect(input.copyScreen().text == "one")
    f.screen.lines.removeFirst()
    f.screen.first += 1
    f.screen.lines.append(Row("seven"))
    f.program("x")
    #expect(input.copyScreen().text == "two")
    input.toEnd()
    #expect(input.button(space: 48) == .hidden)
    input.scroll(rows: 1)
    #expect(input.button(space: 48) == .visible)
    f.screen.alternate = true
    f.program(e + "[?1049h")
    #expect(input.back == 0)
    f.screen.alternate = false
    f.program(e + "[?1049l")
    #expect(input.back == 0)
    input.scroll(rows: 3)
    f.screen.lines = [Row("end")]
    f.screen.first = 0
    f.program(e + "[3J")
    #expect(input.back == 0)
}

@MainActor @Test func returnOnlyOnInput() async {
    let f = await Fixture()
    let input = f.input
    for event: InputEvent in [.key(.up), .text("x"), .paste(.menu, "abc")] {
        input.scroll(rows: 1)
        input.send(.paste(.menu, ""))
        input.send(.marked("x"))
        input.send(.cancel)
        await input.drain()
        #expect(input.back == 1)
        input.send(event)
        await input.drain()
        #expect(input.back == 0)
    }
}

@MainActor @Test func copiedRows() async {
    let f = await Fixture()
    let cases: [(String, String, String)] = [
        ("git commit", " --amend", "git commit --amend"), ("git push ", "origin", "git push origin"),
        ("tail", "term", "tailterm"), ("abcd ", "日x", "abcd日x"), ("abc  ", "日x", "abc 日x")
    ]
    for (first, second, result) in cases {
        f.screen.lines = [Row(first), Row(second, wrapped: true)]
        f.program("x")
        for mode: SelectionMode in [.character, .line] {
            f.input.select(mode, at: Cell(0, 0), through: Cell(19, 1))
            #expect(f.input.selectedText()?.text == result)
        }
    }
    f.screen.lines = ["  ", "    if ok:   ", "        run()", "  "].map { Row($0) }
    f.program("x")
    f.input.select(.all)
    #expect(f.input.selectedText()?.text == "    if ok:\n        run()")
    f.screen.lines = ["     ", "one  ", "   ", "two ", "  "].map { Row($0) }
    f.program("x")
    f.input.select(.all)
    #expect(f.input.selectedText()?.text == "one\n\ntwo")
}

@MainActor @Test func selectionAndScreenCopy() async {
    let f = await Fixture()
    let input = f.input
    f.screen.lines = [Row("old"), Row("alpha beta"), Row("two  ")]
    f.program("x")
    #expect(input.copyScreen().text == "alpha beta\ntwo")
    #expect(input.selection == nil)
    input.select(.word, at: Cell(8, 0))
    #expect(input.selectedText()?.text == "beta")
    guard case .selectionInUse = input.copyScreen() else { Issue.record("selection replaced"); return }
    #expect(input.selectedText()?.text == "beta")
    input.select(.character, at: Cell(1, 0))
    input.send(.key(.right))
    input.send(.key(.enter))
    #expect(input.selectedText()?.text == "lp")
    input.send(.key(.escape))
    #expect(input.selection == nil)
    #expect(await f.sent() == "")
    input.scroll(rows: 1)
    input.select(.line, at: Cell(1, 0))
    #expect(input.selectedText()?.text == "old")
    #expect(input.button(space: 48) == .hidden)
    input.select(.visible)
    #expect(input.selectedText()?.text == "old\nalpha beta")
    input.clearSelection()
    f.screen.lines = [Row("     ")]
    f.program("x")
    guard case .empty = input.copyScreen() else { Issue.record("blank copied"); return }
    #expect(input.selection == nil)
}

extension Row {
    init(_ text: String, wrapped: Bool = false) {
        var cells: [String] = []
        var widths: [Int] = []
        for character in text {
            let wide = character == "日"
            cells.append(String(character))
            widths.append(wide ? 2 : 1)
            if wide { cells.append(" "); widths.append(0) }
        }
        self.init(cells: cells, widths: widths, wrapped: wrapped)
    }
}

@MainActor @Test func readingAndAnnouncement() async {
    let f = await Fixture()
    let input = f.input
    input.scroll(rows: 1)
    #expect(input.visibleLine(0)?.text == "two")
    #expect(input.visibleLine(2) == nil)
    #expect(input.visibleLine(-1) == nil)
    f.screen.lines.append(Row("five"))
    f.program("x")
    #expect(input.visibleLine(0)?.text == "two")
    input.scroll(rows: 1)
    #expect(input.visibleLine(0)?.text == "one")
    #expect(input.button(space: 48) == .newOutput)
    input.toEnd()
    #expect(input.visibleLine(0)?.text == "four")
    f.screen.lines.append(Row("six"))
    f.program("x")
    #expect(input.visibleLine(0)?.text == "five")
    #expect(input.button(space: 48) == .hidden)
}
