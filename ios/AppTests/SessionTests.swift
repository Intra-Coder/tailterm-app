import Access
@testable import Machines
import Shell
import SwiftUI
import TerminalInput
import UIKit
import XCTest
@testable import Tailterm

@MainActor
final class SessionTests: XCTestCase {
    private var shown: UIWindow?
    private let escape = "\u{1b}"

    override func setUp() async throws { continueAfterFailure = false }
    override func tearDown() async throws {
        shown?.isHidden = true
        shown = nil
    }

    private final class Voice {
        var on = false
        var said: [String] = []
    }

    private func open(limit: Duration = .seconds(10)) -> (ScriptedTerminal, LiveSession, SceneID) {
        let terminal = ScriptedTerminal()
        let live = LiveSession(Machine(manual: "aurora"), terminal, checkLimit: limit)
        let window = SceneID()
        live.take(window)
        return (terminal, live, window)
    }

    private func until(_ what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Never happened: \(what)", line: line)
    }

    /// The real view, in the real window of the app.
    private func show(_ live: LiveSession, _ window: SceneID) async throws -> TerminalCanvas {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await until("the app is in front") { scene.activationState == .foregroundActive }
        let canvas = TerminalCanvas(live, window: window)
        let controller = UIViewController()
        controller.view.addSubview(canvas)
        canvas.frame = CGRect(x: 0, y: 100, width: 390, height: 300)
        let shown = UIWindow(windowScene: scene)
        shown.rootViewController = controller
        shown.makeKeyAndVisible()
        self.shown = shown
        canvas.layoutIfNeeded()
        try await until("the Lease arrives") { live.status.canWrite }
        canvas.follow()
        try await until("the keyboard") { canvas.isFirstResponder }
        return canvas
    }

    /// Puts a text on the clipboard as somebody else. Use it after `show`: the count of the simulator
    /// also goes up by itself when a view with a keyboard appears, with the same text there.
    private func place(_ text: String) async throws {
        let board = UIPasteboard.general
        board.string = text
        var steps = [board.changeCount], still = 0
        for _ in 0..<100 where still < 10 {
            try await Task.sleep(for: .milliseconds(100))
            if board.changeCount == steps.last { still += 1 } else { still = 0; steps.append(board.changeCount) }
        }
        XCTAssertEqual(still, 10, "The clipboard never rests")
        print("Clipboard count:", steps)
    }

    private func text(_ live: LiveSession) -> String {
        (0..<live.input.rows).compactMap { live.input.visibleLine($0)?.text.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: T15 and T16, with the real clipboard and the real view

    func testOnlyTheApprovedCopyReachesTheClipboard() async throws {
        let board = UIPasteboard.general
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        try await place("sentinela")
        let before = board.changeCount
        // Commands that are not a valid copy, whole and cut in pieces. SUB ends the last: SwiftTerm
        // does not end a DCS at CAN.
        for command in ["]52;c;!!!\u{7}", "]52;x;b2k=\u{7}", "]1337;CopyToClipboard=\u{7}ruim\(escape)]1337;EndCopy\u{7}",
                        "]1337;Copy=:cnVpbQ==\u{7}", "]5522;type=write;cnVpbQ==\(escape)\\", "P1$r]52;c;b2k=\u{1a}"] {
            canvas.insertText("a")
            for byte in escape + command { terminal.say(String(byte)) }
        }
        terminal.say("\r\nfim da primeira parte")
        try await until("the output") { self.text(live).contains("fim da primeira parte") }
        XCTAssertEqual(board.changeCount, before)
        XCTAssertNil(live.lateCopy)

        canvas.insertText("a")
        try await until("the key") { terminal.sent.hasSuffix("a") }
        terminal.say("antes \(escape)]52;c;dGV4dG8=\u{7}depois")
        try await until("the copy") { board.changeCount != before }
        XCTAssertEqual(board.string, "texto")
        try await until("the output around it") { self.text(live).contains("antes depois") }
        XCTAssertNil(live.lateCopy)
    }

    func testTheMachineNeverReadsTheClipboard() async throws {
        let board = UIPasteboard.general
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        try await place("sentinela")
        let before = board.changeCount
        canvas.insertText("x")
        try await until("the key") { terminal.sent == "x" }
        for request in ["]52;c;?\u{7}", "]52;;?\(escape)\\", "]52;p;?\u{9c}", "]5522;type=read;dGV4dC9wbGFpbg==\(escape)\\",
                        "]1337;ReportCellSize\u{7}", "]1337;Copy=?\u{7}"] {
            terminal.say(escape + request)
            for byte in escape + request { terminal.say(String(byte)) }
        }
        terminal.say("visível")
        try await until("the output") { self.text(live).contains("visível") }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(terminal.sent, "x", "The app answered a request for the clipboard")
        XCTAssertFalse(text(live).contains("sentinela"))
        XCTAssertEqual(board.changeCount, before)
        XCTAssertEqual(board.string, "sentinela")
        XCTAssertNil(live.lateCopy)
    }

    func testALateCopyWaitsForATap() async throws {
        let board = UIPasteboard.general
        try await place("sentinela")
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        let copy = { (text: String) in "\(self.escape)]52;c;\(Data(text.utf8).base64EncodedString())\u{7}" }

        // Out of sight. Coming back does not write it: the owner answers.
        live.setVisible(false)
        terminal.say(copy("descartada"))
        try await until("the offer") { live.lateCopy == "descartada" }
        live.setVisible(true)
        XCTAssertEqual(board.string, "sentinela")
        live.answerLateCopy(false)
        XCTAssertNil(live.lateCopy)
        XCTAssertEqual(board.string, "sentinela")
        live.setVisible(false)
        terminal.say(copy("tarde"))
        try await until("the offer") { live.lateCopy == "tarde" }
        XCTAssertEqual(board.string, "sentinela")
        live.setVisible(true)
        live.answerLateCopy(true)
        XCTAssertEqual(board.string, "tarde")
        XCTAssertEqual(live.notice, "Texto copiado")

        // In the background, and then in another window.
        live.suspend()
        terminal.say(copy("fundo"))
        try await until("the offer") { live.lateCopy == "fundo" }
        live.resume()
        try await until("the return") { live.status.canWrite }
        live.take(SceneID())
        terminal.say(copy("outra janela"))
        try await until("the offer") { live.lateCopy == "outra janela" }
        XCTAssertEqual(board.string, "tarde")

        // Two of them while nobody can use the Session: only the latest stays, and neither is written.
        terminal.say(copy("primeira") + copy("segunda"))
        try await until("the offer") { live.lateCopy == "segunda" }
        XCTAssertEqual(board.string, "tarde")

        // A direct copy closes the offer, so an old text cannot come back.
        live.take(window)
        try await until("the Lease arrives") { live.status.canWrite }
        canvas.follow()
        terminal.say(copy("direta"))
        try await until("the copy") { board.string == "direta" }
        XCTAssertNil(live.lateCopy)
    }

    /// As in Android: no limit of time, and no key or paste has to come first.
    func testACopyInSightIsWrittenAtOnce() async throws {
        let board = UIPasteboard.general
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        try await place("sentinela")
        // A selection with the mouse in tmux: neither a key nor a paste.
        terminal.say("\(escape)[?1002h\(escape)[?1006h\(escape)]52;c;c2VsZWNhbw==\u{7}")
        try await until("the selection") { board.string == "selecao" }
        // Another Session has a copy that waits. No time makes it go away.
        let (other, waiting, _) = open()
        other.say("\(escape)]52;c;ZXNwZXJh\u{7}")
        try await until("the offer") { waiting.lateCopy == "espera" }
        // The end of a command that took long.
        canvas.insertText("a")
        try await until("the key") { terminal.sent == "a" }
        try await Task.sleep(for: .seconds(11))
        terminal.say("pronto\r\n\(escape)]52;c;cmVzdWx0YWRv\u{7}")
        try await until("the result") { board.string == "resultado" }
        // Two in a row: the first one written does not hold the second back.
        terminal.say("\(escape)]52;c;dW0=\u{7}\(escape)]52;c;ZG9pcw==\u{7}")
        try await until("the last one") { board.string == "dois" }
        XCTAssertNil(live.lateCopy)
        XCTAssertEqual(waiting.lateCopy, "espera", "The copy of the other Session is gone")
    }

    /// It lives in memory, as long as its Session and its Machine.
    func testALateCopyGoesWithTheSession() async throws {
        let board = UIPasteboard.general
        board.string = "sentinela"
        for end in ["exit", "owner", "removed", "dropped"] {
            let (terminal, live, _) = open()
            Sessions.shared.add(live)
            terminal.say("\(escape)]52;c;dGFyZGU=\u{7}")
            try await until("the offer") { live.lateCopy == "tarde" }
            switch end {
            case "exit": terminal.end(.remoteExit(0))
            case "owner": live.disconnect()
            case "removed": terminal.end(.dropped, cause: .machineRemoved)
            default: terminal.end(.dropped, cause: .dropped)
            }
            try await until("the end") { live.isClosed || live.hasEnded }
            // After a drop the last output stays on screen, and the offer with it.
            if end == "dropped" { XCTAssertEqual(live.lateCopy, "tarde") }
            if end == "dropped" { Sessions.shared.remove(live) }
            XCTAssertNil(live.lateCopy, end)
            Sessions.shared.remove(live)
        }
        XCTAssertEqual(board.string, "sentinela")
    }

    func testWhatTheOwnerCopiedMeanwhileStays() async throws {
        let board = UIPasteboard.general
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        canvas.insertText("a")
        try await until("the key") { terminal.sent == "a" }
        // The app is away when the Machine copies, and the owner copies something before the return.
        live.setVisible(false)
        terminal.say("\(escape)]52;c;cmVtb3Rv\u{7}")
        try await until("the offer") { live.lateCopy == "remoto" }
        board.string = "do dono"
        live.setVisible(true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(board.string, "do dono")
        XCTAssertEqual(live.lateCopy, "remoto")
    }

    /// The second barrier alone: the emulator gets the commands with no filter before it.
    func testTheEmulatorItselfHasNoWayToTheClipboard() async throws {
        let board = UIPasteboard.general
        let raw = ["]52;c;cnVpbQ==\u{7}", "]52;c;?\u{7}", "]52;;?\(escape)\\", "]5522;type=read;dGV4dC9wbGFpbg==\(escape)\\",
                   "]5522;type=write;cnVpbQ==\(escape)\\", "]1337;Copy=:cnVpbQ==\u{7}",
                   "]1337;CopyToClipboard=\u{7}ruim\(escape)]1337;EndCopy\u{7}",
                   // Images, and a title and a notice with a line break and a change of direction.
                   "]1337;File=inline=1:AAAA\u{7}", "_Gf=100,a=T;AAAA\(escape)\\", "Pq#0;2;0;0;0#0~~\(escape)\\",
                   "]2;título\u{202e}\nfalso\u{7}", "]9;aviso falso\u{7}", "]777;notify;aviso;falso\u{7}", "[c", "[6n"].map { escape + $0 }
        let session = UnfilteredSession()
        let terminal = ScriptedTerminal()
        let live = LiveSession(Machine(manual: "aurora"), terminal, reading: session)
        let window = SceneID()
        live.take(window)
        _ = try await show(live, window)
        try await place("sentinela")
        let before = board.changeCount
        session.say(raw + ["\r\nfim"])
        try await until("the output") { self.text(live).contains("fim") }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(board.changeCount, before, "The emulator wrote to the clipboard")
        XCTAssertEqual(board.string, "sentinela")
        XCTAssertEqual(terminal.sent, "")
        XCTAssertEqual(session.written.withLock { $0 }, 0, "The emulator answered a request")
        XCTAssertFalse(text(live).contains("sentinela"))
        XCTAssertFalse(text(live).contains("falso"), "A title or a notice reached the screen")
        XCTAssertNil(live.lateCopy)
    }

    // MARK: Reading, windows and size

    func testOutputGoesOnWithoutAView() async throws {
        let (terminal, live, window) = open()
        var canvas: TerminalCanvas? = try await show(live, window)
        terminal.say("primeira\r\n")
        try await until("the first line") { self.text(live).contains("primeira") }
        canvas?.stop()
        canvas?.removeFromSuperview()
        canvas = nil
        live.release(window)
        terminal.say("sem vista\r\n")
        let other = SceneID()
        live.take(other)
        terminal.say("erro\r\n", error: true)
        terminal.end(.remoteExit(7))
        try await until("the end") { live.hasEnded }
        XCTAssertEqual(text(live), "primeira\nsem vista\nerro")
        guard case .ended(let ending) = live.state else { return XCTFail("Not ended") }
        XCTAssertEqual(ending.title, "Sessão encerrada")
        XCTAssertTrue(ending.text.contains("código 7"))
        try await until("the release") { terminal.state.withLock { $0.closings } == 1 }
    }

    /// New output while the owner reads older rows, before and during the background.
    func testTheViewHearsOfNewOutputWhileReadingBack() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        terminal.say((1...200).map { "linha \($0)\r\n" }.joined())
        try await until("the rows") { self.text(live).contains("linha 200") }
        for background in [false, true] {
            live.input.toEnd()
            live.input.scroll(rows: 30)
            try await until("the older rows") { live.status.reading && !live.status.newOutput }
            let read = text(live)
            if background { live.suspend() }
            terminal.say("nova \(background)\r\n")
            try await until("the notice") { live.status.newOutput }
            if background {
                live.resume()
                try await until("the return") { live.status.canWrite }
                XCTAssertTrue(live.status.newOutput, "The return forgot the new output")
            }
            XCTAssertEqual(text(live), read, "The rows moved under the reader")
        }
        live.input.toEnd()
        try await until("the end") { !live.status.reading }
        XCTAssertTrue((canvas.accessibilityValue ?? "").contains("nova true"))
    }

    func testReplacingTheReaderKeepsTheOrder() async throws {
        let (terminal, live, _) = open()
        var expected: [String] = []
        for round in 0..<40 {
            if round % 3 == 0 { await Task.yield() }
            live.read()
            for part in 0..<3 {
                expected.append("\(round).\(part)")
                terminal.say("\(round).\(part) ", error: part == 1)
            }
        }
        live.read()
        terminal.end(.remoteExit(1))
        try await until("the end") { live.hasEnded }
        live.input.select(.all)
        let all = live.input.selectedText()?.text?.split(whereSeparator: \.isWhitespace).map(String.init)
        XCTAssertEqual(all, expected)
    }

    func testOnlyTheWindowWithTheSessionWrites() async throws {
        let (terminal, live, first) = open()
        let canvas = try await show(live, first)
        canvas.insertText("a")
        try await until("the key") { terminal.sent == "a" }
        let second = SceneID()
        live.take(second)
        canvas.insertText("perdida")
        try await until("the Lease arrives") { live.status.canWrite }
        XCTAssertEqual(live.holder, second)
        live.release(first)
        XCTAssertEqual(live.holder, second, "A window without the Session cannot release it")
        live.send(.text("b"))
        try await until("the key") { terminal.sent == "ab" }
        live.release(second)
        live.send(.text("ninguém"))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(terminal.sent, "ab")
        XCTAssertFalse(live.hasEnded)
    }

    func testTheSizeFollowsTheView() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        try await until("the first size") { terminal.state.withLock { $0.grids.last?.columns } == live.input.columns }
        for width in stride(from: 380, through: 200, by: -10) {
            canvas.frame.size.width = CGFloat(width)
            canvas.layoutIfNeeded()
        }
        let sizes = terminal.state.withLock { $0.grids.count }
        try await until("the last size") { live.input.columns < 30 }
        try await until("the Machine knows") { terminal.state.withLock { $0.grids.last?.columns } == live.input.columns }
        // The keyboard may come up at the same time and add a size of its own. There were 19 steps.
        XCTAssertLessThanOrEqual(terminal.state.withLock { $0.grids.count }, sizes + 3, "Every step of a drag reached the Machine")
    }

    // MARK: Typing

    func testSystemKeyboardAndComposition() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        XCTAssertTrue(canvas.isFirstResponder)
        canvas.insertText("ls")
        canvas.insertText("\n")
        canvas.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertNotNil(canvas.markedTextRange)
        XCTAssertEqual(canvas.markedTextRange.flatMap(canvas.text(in:)), "´")
        canvas.insertText("á")
        XCTAssertNil(canvas.markedTextRange)
        canvas.setMarkedText("çxo", selectedRange: NSRange(location: 3, length: 0))
        let from = try XCTUnwrap(canvas.position(from: canvas.beginningOfDocument, offset: 1))
        let to = try XCTUnwrap(canvas.position(from: from, offset: 1))
        canvas.replace(try XCTUnwrap(canvas.textRange(from: from, to: to)), withText: "ã")
        canvas.deleteBackward()
        try await until("the keys") { terminal.sent == "ls\ráção\u{7f}" }
        XCTAssertEqual(canvas.autocorrectionType, .no)
        XCTAssertEqual(canvas.smartQuotesType, .no)
        XCTAssertTrue(canvas.hasText)
        // Dictation goes the way of a paste: several lines ask first.
        canvas.dictationRecordingDidEnd()
        canvas.insertText("1\n2\n3\n4\n5\n6")
        try await until("the question") { live.status.question != nil }
        XCTAssertEqual(live.status.question?.lineCount, 6)
    }

    /// The result of a dictation replaces its own provisional text, and not what the keyboard composed before.
    func testDictationKeepsWhatWasComposedBeforeIt() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        canvas.isDictating = { false }
        canvas.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        canvas.isDictating = { true }
        canvas.insertText("um")
        try await until("the keys") { terminal.sent == "nium" }
        canvas.setMarkedText("do", selectedRange: NSRange(location: 2, length: 0))
        canvas.insertText("dois")
        try await until("the result, once") { terminal.sent == "niumdois" }
        // With provisional text of its own.
        canvas.isDictating = { false }
        canvas.setMarkedText("né", selectedRange: NSRange(location: 2, length: 0))
        canvas.isDictating = { true }
        canvas.setMarkedText("tr", selectedRange: NSRange(location: 2, length: 0))
        canvas.insertText("três")
        try await until("the word, and the result") { terminal.sent == "niumdoisnétrês" }
        // A part of the word is replaced, and nothing goes out twice.
        canvas.isDictating = { false }
        canvas.setMarkedText("xy", selectedRange: NSRange(location: 2, length: 0))
        canvas.isDictating = { true }
        let end = canvas.endOfDocument
        canvas.replace(try XCTUnwrap(canvas.textRange(from: end, to: end)), withText: "z")
        try await until("the word, once") { terminal.sent == "niumdoisnétrêsxyz" }
        // The provisional text came before its mode.
        canvas.isDictating = { false }
        canvas.setMarkedText("um", selectedRange: NSRange(location: 2, length: 0))
        canvas.isDictating = { true }
        canvas.setMarkedText("um do", selectedRange: NSRange(location: 5, length: 0))
        canvas.insertText("um dois")
        try await until("the result, once more") { terminal.sent == "niumdoisnétrêsxyzum dois" }
    }

    /// The mode is still that of a dictation for a while after its recording.
    func testKeysAfterARecordingAreKeysInEveryMode() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        canvas.isDictating = { true }
        func modeChanges() { NotificationCenter.default.post(name: UITextInputMode.currentInputModeDidChangeNotification, object: nil) }
        // Enter sends what the dictation showed, and the result does not come again in the next line.
        canvas.setMarkedText("ls", selectedRange: NSRange(location: 2, length: 0))
        canvas.dictationRecordingDidEnd()
        modeChanges()
        canvas.insertText("\n")
        canvas.finishDictation("ls")
        canvas.dictationRecordingDidEnd()
        canvas.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        canvas.finishDictation("um")
        try await until("the line, the word of the keyboard, and another result") { terminal.sent == "ls\rnium" }
        // The system takes back what the dictation showed, and gives the same as its result.
        modeChanges()
        canvas.isDictating = { false }
        modeChanges()
        canvas.isDictating = { true }
        canvas.setMarkedText("dois", selectedRange: NSRange(location: 4, length: 0))
        canvas.dictationRecordingDidEnd()
        canvas.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        canvas.finishDictation("dois")
        try await until("the result") { terminal.sent == "ls\rniumdois" }
        // Another dictation, after one that gave nothing.
        canvas.dictationRecordingDidEnd()
        canvas.isDictating = { false }
        modeChanges()
        canvas.isDictating = { true }
        modeChanges()
        XCTAssertFalse(canvas.recorded)
    }

    /// The result of a dictation takes a while. What is typed meanwhile is typed, and stays.
    func testKeysBetweenARecordingAndItsResultAreKeys() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        canvas.isDictating = { false }
        terminal.say("\u{1b}[?2004h")
        try await until("the mode") { live.input.bracketedPaste }
        canvas.insertText("ls")
        canvas.dictationRecordingDidEnd()
        canvas.insertText("\n")
        try await until("Enter, and no paste") { terminal.sent == "ls\r" }
        live.toggle(.control, in: window)
        canvas.insertText("c")
        try await until("Ctrl C") { terminal.sent == "ls\r\u{3}" }
        terminal.say("\u{1b}[?2004l")
        try await until("the mode") { !live.input.bracketedPaste }
        canvas.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        canvas.insertDictationResult([])
        try await until("the composition") { terminal.sent == "ls\r\u{3}ni" }
        // The system may still say dictation until the result comes.
        canvas.isDictating = { true }
        canvas.dictationRecordingDidEnd()
        canvas.insertText("\n")
        try await until("Enter again") { terminal.sent == "ls\r\u{3}ni\r" }
        canvas.insertDictationResult([])
        // Or say the keyboard before that, and refine its own provisional text once more.
        canvas.setMarkedText("do", selectedRange: NSRange(location: 2, length: 0))
        canvas.dictationRecordingDidEnd()
        canvas.isDictating = { false }
        canvas.setMarkedText("dois", selectedRange: NSRange(location: 4, length: 0))
        canvas.insertDictationResult([])
        live.send(.text("!"), in: window)
        try await until("nothing twice") { terminal.sent.hasSuffix("!") }
        XCTAssertFalse(terminal.sent.contains("dois"), terminal.sent)
    }

    /// Somebody searches while the Session opens. The rest of the word is not for the Machine.
    func testTheTerminalLeavesTheKeyboardToAFieldInUse() async throws {
        let (terminal, live, window) = open()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = UIViewController(), field = UITextField(frame: CGRect(x: 0, y: 40, width: 200, height: 40))
        let shown = UIWindow(windowScene: scene)
        shown.rootViewController = controller
        shown.makeKeyAndVisible()
        self.shown = shown
        controller.view.addSubview(field)
        try await until("the field") { field.becomeFirstResponder() }
        let canvas = TerminalCanvas(live, window: window)
        canvas.frame = CGRect(x: 0, y: 100, width: 390, height: 300)
        controller.view.addSubview(canvas)
        try await until("the Lease arrives") { live.status.canWrite }
        try await settled(canvas)
        XCTAssertTrue(field.isFirstResponder)
        // Nor by itself later. A tap gives it the keyboard.
        field.resignFirstResponder()
        try await settled(canvas)
        XCTAssertFalse(canvas.isFirstResponder)
        XCTAssertTrue(canvas.becomeFirstResponder())
        XCTAssertEqual(terminal.sent, "")
    }

    /// Under a sheet or an alert it waits, and opens when that is gone.
    func testTheKeyboardWaitsForWhatIsOverThePage() async throws {
        let (_, live, window) = open()
        live.isCovered = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let shown = UIWindow(windowScene: scene)
        shown.rootViewController = UIViewController()
        shown.makeKeyAndVisible()
        self.shown = shown
        let canvas = TerminalCanvas(live, window: window)
        canvas.frame = CGRect(x: 0, y: 100, width: 390, height: 300)
        shown.rootViewController?.view.addSubview(canvas)
        try await until("the Lease arrives") { live.status.canWrite }
        try await settled(canvas)
        XCTAssertFalse(canvas.isFirstResponder)
        live.isCovered = false
        try await until("the keyboard") { canvas.isFirstResponder }
    }

    /// The choice of who has the keyboard is made in a task. One made after it runs after it.
    private func settled(_ canvas: TerminalCanvas) async throws {
        canvas.follow()
        await Task { }.value
    }

    /// The alert of a paste takes the focus. What was being composed was typed after the paste, and goes after it.
    func testACompositionUnderAQuestionComesAfterThePaste() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        let drop = try XCTUnwrap(live.drop(in: window))
        live.paste("1\n2\n3\n4\n5\n6", from: .commandV, in: window)
        canvas.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        drop.arrive("solto")
        try await until("the question") { live.status.question != nil }
        _ = canvas.resignFirstResponder()
        XCTAssertNil(canvas.markedTextRange)
        live.send(.answer(try XCTUnwrap(live.status.question), true), in: window)
        canvas.insertText("x")
        try await until("all of it, in order") { terminal.sent.hasPrefix("solto1") && terminal.sent.hasSuffix("6nix") }
    }

    /// Refused during the check of the connection. The keyboard must forget it, or it would come later, after
    /// the notice that it is lost.
    func testTheKeyboardHearsThatACompositionWasRefused() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        let ears = Ears()
        canvas.inputDelegate = ears
        terminal.state.withLock { $0.holdsProbe = true }
        live.suspend()
        live.resume()
        try await until("the check") { terminal.state.withLock { $0.probed } == 1 }
        let heard = ears.heard
        canvas.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertEqual(ears.heard, heard, "Not inside the call of the keyboard")
        try await until("the keyboard hears") { ears.heard == heard + 1 }
        terminal.answer(0)
        try await until("the answer") { live.status.canWrite }
        XCTAssertEqual(terminal.sent, "")
    }

    /// A key of the app ends a composition. The keyboard must hear it, or it would send the same letters again.
    func testTheKeyboardHearsThatACompositionEnded() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        let ears = Ears()
        canvas.inputDelegate = ears
        canvas.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertEqual(ears.heard, 0)
        live.press(.key(.left), in: window)
        XCTAssertNil(canvas.markedTextRange)
        XCTAssertEqual(ears.heard, 1)
        try await until("the keys") { terminal.sent == "ni\(self.escape)[D" }
    }

    /// Two questions wait. The alert of the second opens after the one of the first is gone.
    func testEachQuestionIsShown() async throws {
        let (_, live, _) = open()
        let page = ConnectionWindow(example: live.machine, phase: .open(live))
        live.take(page.id)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let shown = UIWindow(windowScene: scene)
        shown.rootViewController = UIHostingController(rootView: NavigationStack {
            SessionScreen(live: live, window: page, keys: nil, covered: false, retry: {}, closeTab: {}, machines: {}, options: {})
        })
        shown.makeKeyAndVisible()
        self.shown = shown
        try await until("the Lease arrives") { live.status.canWrite }
        func alert() -> UIAlertController? {
            var top = shown.rootViewController
            while let next = top?.presentedViewController { top = next }
            return top as? UIAlertController
        }
        live.paste("1\n2\n3\n4\n5\n6", from: .menu)
        live.paste("1\n2\n3\n4\n5\n6\n7", from: .menu)
        try await until("the first question") { alert()?.message?.contains("6 linhas") == true }
        // A notice under it would go before anybody read it.
        XCTAssertTrue(live.isCovered)
        live.send(.answer(try XCTUnwrap(live.status.question), true))
        try await until("the second question") { alert()?.message?.contains("7 linhas") == true }
        live.send(.answer(try XCTUnwrap(live.status.question), true))
        try await until("no question") { alert() == nil }
        try await until("notices can be read again") { !live.isCovered }
    }

    /// A sheet takes the place of the question, which comes back after it.
    func testAQuestionWaitsForTheSheetOverIt() async throws {
        let (_, live, _) = open()
        let page = ConnectionWindow(example: live.machine, phase: .open(live))
        live.take(page.id)
        func screen(covered: Bool) -> some View {
            NavigationStack { SessionScreen(live: live, window: page, keys: nil, covered: covered, retry: {}, closeTab: {}, machines: {}, options: {}) }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let shown = UIWindow(windowScene: scene)
        let controller = UIHostingController(rootView: screen(covered: false))
        shown.rootViewController = controller
        shown.makeKeyAndVisible()
        self.shown = shown
        try await until("the Lease arrives") { live.status.canWrite }
        live.paste("1\n2\n3\n4\n5\n6", from: .menu)
        func isAsking() -> Bool { controller.presentedViewController is UIAlertController }
        try await until("the question") { isAsking() }
        controller.rootView = screen(covered: true)
        try await until("the sheet has the place") { !isAsking() }
        XCTAssertNotNil(live.status.question)
        controller.rootView = screen(covered: false)
        try await until("the question again") { isAsking() }
    }

    /// The system's own touch is here only while the keyboard is away with the focus in the terminal, and never
    /// with a physical keyboard, where a tap stays as it is.
    func testTheTouchOfTheSystemIsHereOnlyWhileTheKeyboardIsAway() async throws {
        let (_, live, window) = open()
        let canvas = try await show(live, window)
        var hardware = false
        canvas.hasHardwareKeyboard = { hardware }
        func keyboard(_ name: Notification.Name) { NotificationCenter.default.post(name: name, object: nil) }
        /// The one that the terminal added. The system hangs others of the same class beside it.
        func touches() -> Int { canvas.interactions.filter { $0 === canvas.systemTouch }.count }
        XCTAssertTrue(canvas.accessibilityActivate())
        keyboard(UIResponder.keyboardDidShowNotification)
        XCTAssertEqual(touches(), 0)
        keyboard(UIResponder.keyboardDidHideNotification)
        keyboard(UIResponder.keyboardDidHideNotification)
        XCTAssertEqual(touches(), 1)
        /// Forgetting the touch is not enough: the view must let go of it.
        func isHung(_ touch: any UIInteraction) -> Bool { canvas.interactions.contains { $0 === touch } }
        let first = try XCTUnwrap(canvas.systemTouch)
        keyboard(UIResponder.keyboardDidShowNotification)
        XCTAssertFalse(isHung(first))
        XCTAssertEqual(touches(), 0)
        hardware = true
        keyboard(UIResponder.keyboardDidHideNotification)
        XCTAssertEqual(touches(), 0, "With a physical keyboard")
        hardware = false
        keyboard(UIResponder.keyboardDidHideNotification)
        let last = try XCTUnwrap(canvas.systemTouch)
        XCTAssertTrue(canvas.resignFirstResponder())
        XCTAssertFalse(isHung(last))
        XCTAssertEqual(touches(), 0)
    }

    /// A tap asks for the keyboard also when the focus is here and the keyboard went away. Not while a word is being
    /// composed or dictated, and for nothing when the keyboard is out.
    func testATapBringsTheKeyboardThatIsClosed() async throws {
        let (_, live, window) = open()
        let canvas = try await show(live, window)
        var asked = 0, dictating = false
        canvas.askKeyboard = { asked += 1 }
        canvas.isDictating = { dictating }
        func keyboard(_ name: Notification.Name) { NotificationCenter.default.post(name: name, object: nil) }
        keyboard(UIResponder.keyboardDidShowNotification)
        XCTAssertTrue(canvas.accessibilityActivate())
        XCTAssertEqual(asked, 0, "It is out")
        keyboard(UIResponder.keyboardDidHideNotification)
        dictating = true
        XCTAssertTrue(canvas.accessibilityActivate())
        dictating = false
        canvas.setMarkedText("né", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertTrue(canvas.accessibilityActivate())
        XCTAssertEqual(asked, 0, "In the middle of a word")
        XCTAssertEqual(live.input.markedText, "né")
        canvas.unmarkText()
        XCTAssertTrue(canvas.accessibilityActivate())
        XCTAssertEqual(asked, 1)
        keyboard(UIResponder.keyboardDidHideNotification)
        keyboard(UIResponder.keyboardDidShowNotification)
        XCTAssertTrue(canvas.accessibilityActivate())
        XCTAssertEqual(asked, 1, "It came back by itself")
        XCTAssertTrue(canvas.resignFirstResponder())
        XCTAssertTrue(canvas.accessibilityActivate())
        XCTAssertTrue(canvas.isFirstResponder)
    }

    /// After a turn the system measures the keyboard wrong until somebody asks for it again. Not while a word is
    /// being composed or dictated, which would end with it.
    func testATurnAsksForTheKeyboardAgain() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        var asked = 0
        canvas.askKeyboard = { asked += 1 }
        func keyboardComes() { NotificationCenter.default.post(name: UIResponder.keyboardDidShowNotification, object: nil) }
        let shown = try XCTUnwrap(self.shown)
        func turn() { shown.frame.size = CGSize(width: shown.frame.height, height: shown.frame.width); keyboardComes() }
        keyboardComes()
        XCTAssertNil(canvas.fitting, "Nothing turned")
        turn()
        try await until("the first turn") { asked == 1 }
        keyboardComes()
        await canvas.fitting?.value
        XCTAssertEqual(asked, 1, "Once for each turn")

        canvas.setMarkedText("né", selectedRange: NSRange(location: 2, length: 0))
        turn()
        await canvas.fitting?.value
        XCTAssertEqual(asked, 1, "In the middle of a word")
        XCTAssertEqual(live.input.markedText, "né")
        canvas.unmarkText()
        try await until("the word") { terminal.sent == "né" }
        try await until("the end of the word") { asked == 2 }

        var dictating = true
        canvas.isDictating = { dictating }
        turn()
        await canvas.fitting?.value
        XCTAssertEqual(asked, 2, "In the middle of the dictation")
        dictating = false
        NotificationCenter.default.post(name: UITextInputMode.currentInputModeDidChangeNotification, object: nil)
        try await until("the end of the dictation") { asked == 3 }

        // The result of a recording is on the way.
        canvas.dictationRecordingDidEnd()
        turn()
        await canvas.fitting?.value
        XCTAssertEqual(asked, 3, "Before the result")
        canvas.dictationRecognitionFailed()
        try await until("no result") { asked == 4 }
        // Turned and back before the keyboard came.
        turn()
        turn()
        try await until("where it began") { asked == 5 }
        // The keyboard came before the new size.
        shown.frame.size = CGSize(width: shown.frame.height, height: shown.frame.width)
        canvas.setNeedsLayout()
        canvas.layoutIfNeeded()
        try await until("no keyboard came after the turn") { asked == 6 }
        // No result comes, and nobody says so.
        canvas.patience = .milliseconds(600)
        canvas.dictationRecordingDidEnd()
        turn()
        await canvas.fitting?.value
        XCTAssertEqual(asked, 6, "It may still come")
        try await until("it stops waiting") { asked == 7 }
        XCTAssertTrue(canvas.isFirstResponder)
    }

    /// The other window closes while a sheet is over this one, and the Session comes under the sheet.
    func testASessionThatComesUnderASheetIsCovered() async throws {
        let (_, live, other) = open()
        let page = ConnectionWindow(example: live.machine, phase: .open(live))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let shown = UIWindow(windowScene: scene)
        let controller = UIHostingController(rootView: NavigationStack {
            SessionScreen(live: live, window: page, keys: nil, covered: true, retry: {}, closeTab: {}, machines: {}, options: {})
        })
        shown.rootViewController = controller
        shown.makeKeyAndVisible()
        self.shown = shown
        controller.view.layoutIfNeeded()
        live.release(other)
        try await until("the Session comes to the page") { live.holder == page.id && live.isCovered }
    }

    func testPasteAsksDrainsAndWaits() async throws {
        let (terminal, live, window) = open()
        _ = try await show(live, window)
        terminal.say("\(escape)[?2004h")
        try await until("the mode") { live.input.bracketedPaste }
        live.send(.text("antes"))
        live.paste("um\ndois", from: .menu)
        // A second one follows the first, and none is lost.
        live.paste("três", from: .menu)
        let pasted = "\(escape)[200~um\rdois\(escape)[201~\(escape)[200~três\(escape)[201~"
        try await until("the bytes") { terminal.sent == "antes" + pasted }
        for allow in [false, true] {
            live.paste("1\n2\n3\n4\n5\n6", from: .extraKey)
            try await until("the question") { live.status.question != nil }
            let question = try XCTUnwrap(live.status.question)
            live.paste("depois", from: .menu)
            live.send(.answer(question, allow))
            await live.input.drain()
            XCTAssertNil(live.status.question)
            // What waited behind the question goes with it.
            if !allow { XCTAssertEqual(live.notice, "Colagem cancelada. O que você digitou depois também foi descartado.") }
        }
        let accepted = "\(escape)[200~1\r2\r3\r4\r5\r6\(escape)[201~\(escape)[200~depois\(escape)[201~"
        try await until("the bytes") { terminal.sent == "antes" + pasted + accepted }
        live.paste("de outra janela", from: .menu)
        live.take(SceneID())
        live.setVisible(true)
        // The notice of the refusal was still there, so it says both.
        try await until("the notice") { live.notice == "Colagem cancelada. O que você digitou depois também foi descartado." }
        XCTAssertFalse(terminal.sent.contains("outra janela"))
    }

    /// Dropped here, and still loading when another window takes the Session. And a page on its way out.
    func testNothingOfAnotherWindowGoesIn() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        let first = try XCTUnwrap(live.drop(in: window))
        canvas.insertText("\n")
        first.arrive("solto")
        try await until("the drop, and then the Enter") { terminal.sent == "solto\r" }
        let late = try XCTUnwrap(live.drop(in: window))
        let other = SceneID()
        live.take(other)
        live.setVisible(true)
        try await until("the other window has it") { live.status.canWrite }
        XCTAssertNil(live.drop(in: window))
        canvas.insertText("tarde")
        canvas.deleteBackward()
        late.arrive("perdido")
        live.send(.text("ok"), in: other)
        try await until("the key") { terminal.sent.hasSuffix("ok") }
        XCTAssertEqual(terminal.sent, "solto\rok")
        XCTAssertEqual(live.notice, "O texto arrastado não chegou. Nada foi colado.")
        // One that never loads takes the keys behind it along, and says so.
        _ = live.drop(in: other, limit: .milliseconds(50))
        live.send(.key(.enter), in: other)
        try await until("the notice") { live.notice?.hasSuffix("e o que você digitou depois foi descartado.") == true }
        live.send(.text("!"), in: other)
        try await until("the next key") { terminal.sent.hasSuffix("!") }
        XCTAssertEqual(terminal.sent, "solto\rok!")
    }

    /// The real gesture is in the interface tests. Here the Machine writes in the middle of it.
    func testOutputDuringADragKeepsTheFirstLetter() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        live.resize(Shell.Grid(columns: 20, rows: 3))
        terminal.say("abcXYZdef\r\nL2\r\nL3")
        try await until("the text") { self.text(live).contains("L3") }
        live.input.select(.character, at: Cell(3, 0), through: Cell(5, 0))
        terminal.say("\r\nL4")
        try await until("one more line") { self.text(live).contains("L4") }
        canvas.refresh()
        live.input.extendSelection(to: Cell(1, 0))
        XCTAssertEqual(live.input.selectedText()?.text, "XYZdef\nL2")
    }

    // MARK: What the page tells

    /// The size of the system reaches the first grid, a choice of the owner wins, and ⌘0 goes back.
    func testTheLetterFollowsTheSystemUntilTheOwnerChooses() async throws {
        let (_, live, window) = open()
        let canvas = try await show(live, window)
        let columns = live.input.columns
        canvas.follow(letter: 40)
        canvas.layoutIfNeeded()
        XCTAssertEqual(live.input.font.size, 20)
        try await until("fewer columns") { live.input.columns < columns }
        live.resizeFont { $0.larger() }
        canvas.follow(letter: 12)
        XCTAssertEqual(live.input.font.size, 21)
        let reset = try XCTUnwrap(canvas.keyCommands?.first { $0.input == "0" }?.action)
        _ = canvas.perform(reset)
        XCTAssertEqual(live.input.font.size, 12)
        canvas.layoutIfNeeded()
        try await until("the columns are back") { live.input.columns == columns }
    }

    func testCopyingSaysWhatWasCopied() async throws {
        let (terminal, live, window) = open()
        _ = try await show(live, window)
        let voice = Voice()
        live.speak = { text, _ in voice.said.append(text) }
        live.copyVisible()
        XCTAssertEqual(live.notice, "A tela está vazia. Nada foi copiado.")
        terminal.say("um dois")
        try await until("the text") { self.text(live) == "um dois" }
        let grids = terminal.state.withLock { $0.grids }
        live.copyVisible()
        XCTAssertEqual(live.notice, "Tela copiada")
        live.input.select(.word)
        live.copyVisible()
        XCTAssertEqual(live.notice, "Seleção copiada")
        XCTAssertEqual(UIPasteboard.general.string, "um")
        XCTAssertEqual(voice.said, ["A tela está vazia. Nada foi copiado.", "Tela copiada", "Seleção copiada"])
        try await until("the notice goes") { live.notice == nil }
        XCTAssertEqual(terminal.state.withLock { $0.grids }, grids, "A notice changed the size")
    }

    /// Only with VoiceOver, in the window that has the Session, and never what was typed.
    func testOutputIsSpokenOnlyToWhoListens() async throws {
        let (terminal, live, window) = open()
        let voice = Voice()
        live.hears = { voice.on }
        live.speak = { [weak live] text, _ in
            voice.said.append(text)
            live?.spoke()
        }
        let canvas = try await show(live, window)
        terminal.say("calada\r\n")
        try await until("the output") { self.text(live) == "calada" }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(voice.said, [])
        voice.on = true
        terminal.say("ouvida\r\nSenha: ")
        try await until("the voice") { voice.said == ["ouvida\nSenha:"] }
        canvas.insertText("segredo")
        try await until("the keys") { terminal.sent == "segredo" }
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertEqual(voice.said.count, 1)
        XCTAssertFalse((canvas.accessibilityValue ?? "").contains("segredo"))
        live.take(SceneID())
        terminal.say("\r\nde outra janela\r\n")
        try await until("the output") { self.text(live).contains("de outra janela") }
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertEqual(voice.said.count, 1)
        XCTAssertEqual(canvas.accessibilityCustomActions?.map(\.name), ["Copiar tela"])
        terminal.say((1...100).map { "linha \($0)\r\n" }.joined())
        try await until("the rows") { self.text(live).contains("linha 100") }
        live.input.scroll(rows: 5)
        try await until("reading back") { live.status.reading }
        XCTAssertEqual(canvas.accessibilityCustomActions?.map(\.name), ["Copiar tela", "Ir para o fim"])
    }

    /// A banner covers rows for a while. The Machine keeps its size and the last row stays in sight.
    func testABannerDoesNotChangeTheSize() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        try await until("the first size") { terminal.state.withLock { $0.grids.last?.rows } == live.input.rows }
        terminal.say((1...60).map { "linha \($0)\r\n" }.joined())
        try await until("the rows") { self.text(live).contains("linha 60") }
        let rows = live.input.rows
        canvas.covered = 60
        canvas.frame.size.height -= 60
        canvas.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(live.input.rows, rows)
        XCTAssertEqual(terminal.state.withLock { $0.grids.last?.rows }, rows)
        let cursor = try XCTUnwrap(live.input.cursor)
        XCTAssertLessThanOrEqual(canvas.frame(of: cursor).maxY, canvas.bounds.height + 0.5)
    }

    func testTheHandlesAnswerTheFinger() async throws {
        let (terminal, live, window) = open()
        let canvas = try await show(live, window)
        terminal.say("alpha beta gamma\r\n")
        try await until("the text") { self.text(live) == "alpha beta gamma" }
        XCTAssertTrue(canvas.hitTest(CGPoint(x: 40, y: 10), with: nil) === canvas)
        live.input.select(.word, at: Cell(7, 0))
        let word = canvas.frame(of: Cell(6, 0), width: 4)
        let start = try XCTUnwrap(canvas.hitTest(CGPoint(x: word.minX - 8, y: word.minY + 2), with: nil))
        let end = try XCTUnwrap(canvas.hitTest(CGPoint(x: word.maxX + 8, y: word.maxY + 8), with: nil))
        XCTAssertFalse(start === canvas || end === canvas || start === end)
        for handle in [start, end] {
            XCTAssertEqual(handle.frame.size, CGSize(width: 44, height: 44))
            XCTAssertTrue(canvas.bounds.contains(handle.frame))
        }
        live.input.clearSelection()
        XCTAssertTrue(start.isHidden && end.isHidden)
    }

    // MARK: Background and end

    func testReturningChecksBeforeTyping() async throws {
        let (terminal, live, _) = open(limit: .milliseconds(1500))
        try await until("the Lease arrives") { live.status.canWrite }
        live.suspend()
        live.resume()
        try await until("a quick answer") { live.state == .open && live.status.canWrite }
        XCTAssertFalse(live.showsCheck)

        terminal.state.withLock { $0.holdsProbe = true }
        live.suspend()
        live.resume()
        XCTAssertEqual(live.state, .checking)
        XCTAssertFalse(live.showsCheck)
        live.send(.text("perdida"))
        XCTAssertTrue(live.showsCheck, "The first key shows the check")
        try await until("the limit") { live.hasEnded }
        XCTAssertEqual(terminal.sent, "", "A key typed during the check left")
        guard case .ended(let ending) = live.state else { return XCTFail("Not ended") }
        XCTAssertEqual(ending.title, "A conexão com aurora caiu")
        XCTAssertEqual(ending.text, "O Tailterm estava em segundo plano. O que você digitou ou colou por último pode não ter chegado.")
    }

    /// Leaving again before the answer. What answers then is the check of a return that is over.
    func testEachReturnHasItsOwnCheck() async throws {
        let (terminal, live, _) = open()
        try await until("the Lease arrives") { live.status.canWrite }
        terminal.state.withLock { $0.holdsProbe = true }
        live.suspend()
        live.resume()
        try await until("the first check") { terminal.state.withLock { $0.probed } == 1 }
        live.suspend()
        terminal.answer(0)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(live.status.canWrite, "It writes in the background")
        live.resume()
        try await until("the second check") { terminal.state.withLock { $0.probed } == 2 }
        live.send(.text("perdida"))
        XCTAssertFalse(live.status.canWrite)
        terminal.answer(1)
        try await until("the return") { live.status.canWrite }
        live.send(.text("ok"))
        try await until("the key") { terminal.sent == "ok" }
    }

    func testEachEndHasItsOwnWords() throws {
        let key = try XCTUnwrap(HostKeyBlob(openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f")).display
        func ending(_ end: ChannelEnd) -> SessionEnding {
            let (reason, cause) = AccessPTY.reason(end)
            return .of(reason, cause: cause, machine: "aurora", away: false)
        }
        XCTAssertTrue(ending(.exited(127)).text.contains("código 127"))
        XCTAssertTrue(ending(.signal).text.contains("sinal"))
        for drop in [ChannelEnd.lost(.dropped), .lost(.unreachable)] {
            XCTAssertEqual(ending(drop).title, "A conexão com aurora caiu")
            XCTAssertTrue(ending(drop).reconnects)
        }
        // Without a status only the terminal ended, and nothing says that the connection fell.
        XCTAssertEqual(ending(.eof).title, "Sessão encerrada")
        XCTAssertEqual(ending(.eof).text, "aurora encerrou o terminal sem informar o código de saída.")
        XCTAssertTrue(ending(.eof).reconnects)
        XCTAssertEqual(ending(.refused).text, "aurora não abriu um terminal.")
        let changed = ending(.lost(.hostKeyMismatch(key)))
        XCTAssertEqual(changed.identity?.key, key, "The received key is lost")
        XCTAssertFalse(changed.reconnects)
        XCTAssertEqual(ending(.lost(.identityReplaced)).text, "Você confirmou outra identidade para aurora.")
        XCTAssertTrue(ending(.lost(.identityReplaced)).reconnects)
        XCTAssertNil(ending(.lost(.identityReplaced)).identity)
        XCTAssertFalse(ending(.lost(.machineRemoved)).reconnects)
        let titles = Set([ChannelEnd.exited(1), .signal, .lost(.dropped), .lost(.hostKeyMismatch(key)), .lost(.identityReplaced)]
            .map { ending($0) }.map { $0.symbol })
        XCTAssertEqual(titles.count, 5, "Two ends look the same")
    }

    func testLeavingWithZeroOrByTheOwnerLeavesNothingBehind() async throws {
        for end in ["exit", "owner"] {
            let (terminal, live, _) = open()
            Sessions.shared.add(live)
            XCTAssertNotNil(Sessions.shared[Machine(manual: "aurora")])
            if end == "exit" { terminal.end(.remoteExit(0)) } else { live.disconnect() }
            try await until("the end") { live.isClosed }
            XCTAssertEqual(live.state, .open)
            XCTAssertNil(Sessions.shared[Machine(manual: "aurora")])
            Sessions.shared.remove(live)
        }
    }
}

@MainActor
private final class Ears: NSObject, UITextInputDelegate {
    var heard = 0
    func selectionWillChange(_ textInput: (any UITextInput)?) {}
    func selectionDidChange(_ textInput: (any UITextInput)?) {}
    func textWillChange(_ textInput: (any UITextInput)?) {}
    func textDidChange(_ textInput: (any UITextInput)?) { heard += 1 }
    func conversationContext(_ context: UIConversationContext?, didChange textInput: (any UITextInput)?) {}
}
