#if canImport(SwiftTerm)
import Testing
import Synchronization
@testable import Shell
@testable import TerminalInput

@MainActor
private func feed(_ text: String, _ input: TerminalInput, _ session: TerminalSession) async {
    let bytes = Array(text.utf8)
    for offset in stride(from: 0, to: bytes.count, by: 4096) {
        let chunk = Array(bytes[offset..<min(offset + 4096, bytes.count)])
        #expect(await session.offer(.stdout(chunk)))
        if let event = await session.next() { input.receive(event) }
    }
}

@MainActor @Test func realHistory() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 12, rows: 3)
    await feed((0...10_002).map { "line \($0)" }.joined(separator: "\r\n"), input, session)
    input.scroll(rows: 9_999)
    #expect(input.copyScreen().text == "line 1\nline 2\nline 3")
    await feed("\r\nline 10003", input, session)
    #expect(input.back == 10_000)
    #expect(input.copyScreen().text == "line 1\nline 2\nline 3")
    #expect(input.button(space: 48) == .newOutput)
    await feed("\r\nline 10004", input, session)
    #expect(input.copyScreen().text == "line 2\nline 3\nline 4")
    input.toEnd()
    #expect(input.copyScreen().text == "line 10002\nline 10003\nline 10004")
    input.scroll(rows: 100)
    input.resize(columns: 12, rows: 2)
    #expect(input.button(space: 48) == .visible)
    await feed(e + "[?1049h" + e + "[Halt", input, session)
    input.scroll(rows: 99)
    #expect(input.back == 0)
    #expect(input.copyScreen().text == "alt")
    input.select(.all)
    #expect(input.selectedText()?.text == "alt")
    await feed(e + "[?1049l", input, session)
    #expect(input.back == 0 && input.selection == nil)
    #expect(input.copyScreen().text?.hasSuffix("line 10004") == true)
}

@MainActor @Test func realWraps() async {
    for (first, second, expected) in [("git push ", "origin", "git push origin"),
                                      ("abcd", "日x", "abcd日x"), ("abc  ", "日x", "abc 日x"),
                                      ("  abc", "def", "  abcdef"), ("tail", "term", "tailterm")] {
        let session = TerminalSession()
        let input = TerminalInput(session: session, columns: first == "abcd" ? 5 : first.count, rows: 3)
        await feed(first, input, session)
        await feed(second, input, session)
        #expect(input.copyScreen().text == expected)
    }
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 20, rows: 3)
    await feed("  日x\r\n    ok", input, session)
    input.select(.character, at: Cell(3, 0))
    #expect(input.selectedText()?.text == "日")
    input.clearSelection()
    #expect(input.copyScreen().text == "  日x\n    ok")
}
@MainActor @Test func realPasteAndFilteredOutput() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 20, rows: 3)
    input.setLease(await session.move(to: SceneID()))
    input.send(.paste(.view, "one\ntwo"))
    await input.drain()
    await feed("before" + e + "]52;c;?\u{7}after" + e + "[?2004h", input, session)
    #expect(input.copyScreen().text == "beforeafter")
    let received = Mutex<[UInt8]>([])
    await session.transmitNext(whenReady: { true }, bracketed: { input.bracketedPaste }) { output in
        if case .bytes(let bytes) = output { received.withLock { $0 += bytes } }
    }
    #expect(received.withLock { $0 } == Array((e + "[200~one\rtwo" + e + "[201~").utf8))
    await feed(e + "[?2004l", input, session)
    #expect(!input.bracketedPaste)
    await session.close()
    input.receive(.ended(.closedByOwner))
    #expect(input.copyScreen().text == "beforeafter")
}

private let longLines = (0..<400).map { "L\($0) " + String(repeating: "x", count: 28) }
    .joined(separator: "\r\n")

@MainActor @Test func realReadingReflow() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 40, rows: 5)
    await feed(longLines, input, session)
    input.scroll(rows: 200)
    for width in [40, 20, 40] {
        input.resize(columns: width, rows: 5)
        #expect(input.visibleLine(0)?.text.hasPrefix("L195 ") == true)
        #expect(input.button(space: 48) == .visible)
    }
}

@MainActor @Test func realSelectionReflow() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 40, rows: 5)
    await feed(longLines, input, session)
    input.scroll(rows: 200)
    input.select(.character, at: Cell(7, 1), through: Cell(23, 0))
    let selected = String(repeating: "x", count: 10) + "\nL196 xxx"
    #expect(input.selectedText()?.text == selected)
    input.send(.key(.enter))
    for (width, height) in [(40, 3), (40, 5), (20, 5), (40, 5)] {
        input.resize(columns: width, rows: height)
        #expect(input.selectedText()?.text == selected)
        #expect(input.selection?.finished == true)
    }
}

@MainActor @Test func realSelectionEviction() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 12, rows: 3)
    await feed((0...10_002).map { "line \($0)" }.joined(separator: "\r\n"), input, session)
    input.scroll(rows: 10_000)
    input.select(.character, at: Cell(3, 0), through: Cell(5, 2))
    #expect(input.selectedText()?.text == "e 0\nline 1\nline 2")
    await feed("\r\nline 10003", input, session)
    #expect(input.selectedText()?.text == "line 1\nline 2")
    await feed("\r\nline 10004\r\nline 10005", input, session)
    #expect(input.selection == nil)
}

@MainActor @Test func realClearSelection() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 20, rows: 4)
    await feed((0..<100).map { "L\($0)" }.joined(separator: "\r\n"), input, session)
    input.scroll(rows: 50)
    input.select(.line, through: Cell(0, 1))
    #expect(input.selectedText()?.text == "L46\nL47")
    await feed(e + "[3J", input, session)
    #expect(input.selection == nil)
    await feed((0..<100).map { "N\($0)" }.joined(separator: "\r\n"), input, session)
    #expect(input.selection == nil)
    input.toEnd()
    input.select(.line)
    await feed(e + "[2J", input, session)
    #expect(input.selection == nil)
}

@MainActor @Test func realAlternate47() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 20, rows: 4)
    input.setLease(await session.move(to: SceneID()))
    await feed(e + "[?47h", input, session)
    input.scroll(rows: 1)
    await input.drain()
    #expect(await transmitted(session) == e + "[A")
    await feed(e + "[?47l", input, session)
    input.scroll(rows: 1)
    await input.drain()
    #expect(await transmitted(session) == "")
}

@MainActor @Test func realContinuationAnchor() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 20, rows: 5)
    let text = (0..<400).map { "L\($0) abcdefghijklmnopqrstuvwxyz" }.joined(separator: "\r\n")
    await feed(text, input, session)
    input.scroll(rows: 404)
    #expect(input.visibleLine(0)?.text.hasPrefix("pqrstuvwxyz") == true)
    for width in [40, 35, 29, 22, 20] {
        input.resize(columns: width, rows: 5)
        let line = input.visibleLine(0)?.text
        #expect(line?.contains("p") == true)
        if width == 40 { #expect(line?.hasPrefix("L195 ") == true) }
        #expect(input.button(space: 48) == .visible)
    }
    await feed("\r\nnext", input, session)
    input.resize(columns: 40, rows: 5)
    #expect(input.visibleLine(0)?.text.hasPrefix("L195 ") == true)
    input.resize(columns: 20, rows: 5)
    #expect(input.visibleLine(0)?.text.hasPrefix("pqrstuvwxyz") == true)
    #expect(input.button(space: 48) == .newOutput)
}

@MainActor @Test func realFullHistoryReflow() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 40, rows: 5)
    let text = (0...10_004).map { "L\($0) abcdefghijklmnopqrstuvwxyz" }.joined(separator: "\r\n")
    await feed(text, input, session)
    input.scroll(rows: 200)
    for width in [20, 40] {
        input.resize(columns: width, rows: 5)
        #expect(input.visibleLine(0)?.text.hasPrefix("L9800 ") == true)
        #expect(input.button(space: 48) == .visible)
    }
    input.scroll(rows: 10_000)
    input.resize(columns: 12, rows: 5)
    #expect(input.back == 10_000)
}

@MainActor @Test func realHeightOnlyResize() async {
    for (count, expected) in [(400, "L160"), (10_100, "L9860")] {
        let session = TerminalSession()
        let input = TerminalInput(session: session, columns: 40, rows: 40)
        let text = (0..<count).map { "L\($0)" }.joined(separator: "\r\n")
        await feed(text, input, session)
        input.scroll(rows: 200)
        for height in [40, 20, 40, 20, 40] {
            input.resize(columns: 40, rows: height)
            #expect(input.visibleLine(0)?.text.split(separator: " ").first == Substring(expected))
            #expect(input.button(space: 48) == .visible)
        }
    }
}

@MainActor @Test func realSelectionAfterTruncation() async {
    // SwiftTerm skips reflow on the cursor's logical line and the alternate screen.
    let command = "$ echo 'abcdefghijklmnopqrstuvwxyz0123456789ABCDEF'"
    for (width, newWidth, prefix) in [(40, 30, ""), (80, 40, "user@host"), (40, 80, "user@host")] {
        for cursorMoved in [false, true] {
            let session = TerminalSession()
            let input = TerminalInput(session: session, columns: width, rows: 5)
            await feed(prefix + command + (cursorMoved ? "\r\n" : ""), input, session)
            let start = prefix.count + 36
            input.select(.character, at: Cell(start % width, start / width),
                         through: Cell((start + 5) % width, (start + 5) / width))
            #expect(input.selectedText()?.text == "234567")
            input.resize(columns: newWidth, rows: 5)
            if cursorMoved {
                #expect(input.selectedText()?.text == "234567")
            } else {
                #expect(input.selection == nil)
                #expect(input.selectedText()?.text == nil)
            }
        }
    }

    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 80, rows: 5)
    let line = String(repeating: "-", count: 36) + "ABCDEFGHIJKLMNOPQRST"
    await feed(e + "[?1049h" + e + "[H" + line + "\r\n", input, session)
    input.select(.character, at: Cell(45, 0), through: Cell(50, 0))
    #expect(input.selectedText()?.text == "JKLMNO")
    input.resize(columns: 40, rows: 5)
    #expect(input.selection == nil)
    #expect(input.selectedText()?.text == nil)
}

@MainActor @Test func realWideGapReflow() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 5, rows: 5)
    await feed("abcd日xyz\r\n", input, session)
    // The wide glyph leaves one unused cell after d. It occupies columns 0 and 1 below.
    input.select(.character, at: Cell(2, 1), through: Cell(3, 1))
    #expect(input.selectedText()?.text == "xy")
    input.resize(columns: 10, rows: 5)
    #expect(input.selection?.range == Cell(6, 0)...Cell(7, 0))
    #expect(input.selectedText()?.text == "xy")
    input.resize(columns: 5, rows: 5)
    #expect(input.selection?.range == Cell(2, 1)...Cell(3, 1))
    #expect(input.selectedText()?.text == "xy")
}
#endif
