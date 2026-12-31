#if canImport(SwiftTerm)
import Foundation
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

@MainActor @Test func realHiddenTextStaysHidden() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 20, rows: 3)
    await feed("ver " + e + "[8msegredo" + e + "[28m fim", input, session)
    #expect(input.copyScreen().text == "ver         fim")
    #expect(input.takeSpoken()?.contains("segredo") == false)
    #expect(input.visibleLine(0)?.text.contains("segredo") == false)
}

/// The same as in the package, with the rows of the real emulator, history included.
@MainActor @Test func realSelectionStaysOnItsTextDuringADrag() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 12, rows: 2)
    await feed("abcXYZdef\r\nL2", input, session)
    input.select(.character, at: Cell(3, 0), through: Cell(5, 0))
    #expect(input.selectedText()?.text == "XYZ")
    await feed("\r\nL3", input, session)
    input.extendSelection(to: Cell(1, 1))
    #expect(input.selectedText()?.text == "XYZdef\nL2\nL3")
}

@MainActor @Test func realOutputIsSpoken() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 20, rows: 4)
    await feed("$ ", input, session)
    #expect(input.takeSpoken() == "$")
    await feed("ola\r\n" + e + "[31mOlá" + e + "[0m\r\nSenha: ", input, session)
    #expect(input.takeSpoken() == "ola\nOlá\nSenha:")
    await feed("", input, session)
    #expect(input.takeSpoken() == nil)
    // More than the screen, with a line that takes two rows. Turning in the middle repeats nothing.
    await feed("\r\n" + (1...30).map { "linha \($0)\r\n" }.joined() + "uma linha comprida demais\r\n$ ", input, session)
    input.resize(columns: 40, rows: 3)
    #expect(input.takeSpoken() == "linha 30\numa linha comprida demais\n$\nmais 29 linhas")
    input.resize(columns: 10, rows: 4)
    #expect(input.takeSpoken() == nil)
    await feed("vim\r\n" + e + "[?1049h~\r\n~" + e + "[?1049l$ ", input, session)
    _ = input.takeSpoken()
    await feed(e + "[2J" + e + "[H$ x\r\ny", input, session)
    #expect(input.takeSpoken() == "$ x\ny")
}

/// The size of the view comes before the first output, and nothing of it may count as heard.
@MainActor @Test func realFirstPromptIsSpokenAfterAResize() async {
    for sizes in [[(32, 6)], [(100, 40)], [(32, 6), (30, 5), (80, 24)], []] {
        let session = TerminalSession()
        let input = TerminalInput(session: session, columns: 80, rows: 24)
        input.skipSpoken()
        for (columns, rows) in sizes { input.resize(columns: columns, rows: rows) }
        await feed("Senha: ", input, session)
        #expect(input.takeSpoken() == "Senha:", "\(sizes)")
        // Nor is it told again.
        for (columns, rows) in sizes.reversed() + [(20, 3), (6, 3), (80, 24)] {
            input.resize(columns: columns, rows: rows)
            #expect(input.takeSpoken() == nil, "\(columns)×\(rows)")
        }
        await feed("\r\nBem-vindo\r\n", input, session)
        #expect(input.takeSpoken() == "Bem-vindo")
        // A question that comes by itself, on the empty row where the output stopped.
        input.resize(columns: 40, rows: 5)
        await feed("Código: ", input, session)
        #expect(input.takeSpoken() == "Código:")
    }
}

/// Neither the row that fills up, nor a cursor that only moves, says anything twice.
@MainActor @Test func realNothingIsSpokenTwice() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 8, rows: 5)
    await feed("12345678", input, session)
    #expect(input.takeSpoken() == "12345678")
    input.resize(columns: 8, rows: 4)
    #expect(input.takeSpoken() == nil)
    await feed("9", input, session)
    #expect(input.takeSpoken() == nil)
    await feed("\r\nfim\r\n", input, session)
    #expect(input.takeSpoken() == "9\nfim")
    for move in ["[A", "[2A", "[B", "[H", "[4;1H", "[3;2H"] {
        await feed(e + move, input, session)
        #expect(input.takeSpoken() == nil, "\(move)")
    }
    await feed(e + "[4;1Hnovo\r\n", input, session)
    #expect(input.takeSpoken() == "novo")
    await feed(e + "[H" + e + "[J$ ls\r\n", input, session)
    #expect(input.takeSpoken() == "$ ls")
    // The command line, with the cursor sent back to its beginning before Return.
    await feed("$ ", input, session)
    #expect(input.takeSpoken() == "$")
    await feed("ab" + e + "[2D", input, session)
    #expect(input.takeSpoken() == nil)
    await feed(e + "[2C\r\n", input, session)
    #expect(input.takeSpoken() == "ab")
    await feed("abc", input, session)
    #expect(input.takeSpoken() == "abc")
    await feed("\r", input, session)
    #expect(input.takeSpoken() == nil)
    await feed("\r\nd\r\n", input, session)
    #expect(input.takeSpoken() == "d")
}

/// `界` takes two columns. An end never stops in the middle, and each step changes the copied text.
@MainActor @Test func realHandlesTakeWholeWideLetters() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 20, rows: 3)
    await feed("a界b界c", input, session)
    input.select(.character, at: Cell(0, 0), through: Cell(1, 0))
    #expect(input.selection?.range == Cell(0, 0)...Cell(2, 0))
    input.grab(.end)
    input.extendSelection(to: Cell(2, 0))
    #expect(input.selection?.range == Cell(0, 0)...Cell(2, 0))
    #expect(input.selectedText()?.text == "a界")
    input.grab(.start)
    input.extendSelection(to: Cell(2, 0))
    #expect(input.selection?.range == Cell(1, 0)...Cell(2, 0))
    #expect(input.selectedText()?.text == "界")
    input.select(.character, at: Cell(0, 0))
    for (key, text) in [(KeyStroke.Key.right, "a界"), (.right, "a界b"), (.right, "a界b界"), (.right, "a界b界c"),
                        (.left, "a界b界"), (.left, "a界b"), (.left, "a界"), (.left, "a")] {
        input.send(.key(key))
        #expect(input.selectedText()?.text == text)
    }
    input.send(.key(.enter))
    for (key, text) in [(KeyStroke.Key.right, "界"), (.right, "b"), (.right, "界"), (.left, "b"), (.left, "界"), (.left, "a")] {
        input.send(.key(key))
        #expect(input.selectedText()?.text == text)
    }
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

/// The adapter of the app, not a copy of it, has every restriction of the clipboard barrier in contracts/Shell.
@MainActor @Test func realAdapterKeepsEveryRestriction() {
    let screen = SwiftTermScreen(columns: 20, rows: 3)
    let terminal = screen.terminal, delegate = screen.delegate
    #expect(terminal.options.kittyClipboardPolicy == [])
    #expect(terminal.options.kittyGraphics.storageLimitBytesPerScreen == 0)
    #expect(terminal.options.inlineImages.maximumPixelDimension == 0)
    #expect(!terminal.options.enableSixelReported && !terminal.options.enableOsc8Hyperlinks)
    #expect(terminal.options.maximumOscBytes == 100_016)
    #expect(delegate.clipboardRead(source: terminal) == nil)
    #expect(!delegate.clipboardReadRequest(source: terminal, selection: "c"))
    #expect(delegate.kittyClipboardCapabilities(source: terminal) == [])
    // The last handler registered for OSC 1337 is the empty one, so the screen stays as it was.
    screen.feed(Array((e + "]1337;File=inline=1;width=2:AAAA\u{7}ok").utf8))
    #expect(screen.row(screen.frame.live).slice(from: 0, through: 19).hasPrefix("ok"))
}

/// The same with a selection too long to compare whole. Only its end can change.
@MainActor @Test func realLongSelectionAfterTruncation() async {
    let rows = (0..<900).map { "row \($0) " + String(repeating: "x", count: 30) + " end\r\n" }.joined()
    for (last, survives) in [("", true), ("$ echo 'abcdefghijklmnopqrstuvwxyz0123456789ABCDEF'", false)] {
        let session = TerminalSession()
        let input = TerminalInput(session: session, columns: 40, rows: 5)
        await feed(rows + last, input, session)
        input.select(.all)
        let text = input.selectedText()?.text
        for (columns, height) in [(30, 5), (20, 9), (60, 4)] {
            input.resize(columns: columns, rows: height)
            let now = input.selectedText()?.text
            #expect(now == nil || now == text, "Another text would be copied")
        }
        #expect((input.selection != nil) == survives)
    }
}

/// Processor time of this thread alone, so that the other tests and a busy machine do not count.
@MainActor private func cost(_ work: () -> Void) -> Duration {
    func now() -> Duration {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return .seconds(time.tv_sec) + .nanoseconds(time.tv_nsec)
    }
    let start = now()
    work()
    return now() - start
}

/// What a turn costs with everything selected. The limit is for an optimised build only.
@MainActor @Test func realResizeCostWithEverythingSelected() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 120, rows: 40)
    let line = String(repeating: "abcdefghi ", count: 12) + "\r\n"
    await feed(String(repeating: line, count: 10_100), input, session)
    let alone = cost { input.resize(columns: 120, rows: 20) }
    let narrow = cost { input.resize(columns: 60, rows: 40) }
    input.resize(columns: 120, rows: 40)
    input.select(.all)
    let selected = cost { input.resize(columns: 120, rows: 20) }
    input.select(.all)
    let turned = cost { input.resize(columns: 60, rows: 40) }
    // Full again, so that narrow rows push the start of the selection out of the history.
    input.resize(columns: 120, rows: 40)
    await feed(String(repeating: line, count: 10_100), input, session)
    input.select(.all)
    let full = cost { input.resize(columns: 60, rows: 40) }
    #expect(input.selection == nil, "Only a part of what was selected would be copied")
    print("Resize cost: height \(alone), width \(narrow), height selected \(selected), width selected \(turned), full \(full)")
    #if !DEBUG
    #expect(max(selected, turned, full) < .milliseconds(250), "A turn would stop the screen")
    #endif
}
#endif
