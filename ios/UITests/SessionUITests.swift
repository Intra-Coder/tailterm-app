import UIKit
import XCTest

/// A Session from its first key to its end, on the invented shell of the test server. "gaivota"
/// answers a handful of words and runs nothing.
final class SessionUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()
    @MainActor private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    @MainActor private var terminal: XCUIElement { app.descendants(matching: .any)["session-terminal"].firstMatch }

    /// Leaves the app alone for a moment after a failure, while record-ipad.py looks at where it is.
    override func tearDownWithError() throws {
        // hasSucceeded is false for every test until it ends.
        guard let testRun, testRun.totalFailureCount > 0 else { return }
        MainActor.assumeIsolated { print(XCUIApplication().debugDescription) }
        try Data().write(to: FileManager.default.temporaryDirectory.appendingPathComponent("tailterm-failed"))
        Thread.sleep(forTimeInterval: 8)
    }

    @MainActor
    private func launch(_ flags: [String] = [], turned: Bool = false) {
        continueAfterFailure = false
        XCTAssertFalse(TestSignal.ports.isEmpty, "Run ios/Scripts/check.sh")
        XCUIDevice.shared.orientation = turned ? .landscapeLeft : .portrait
        app.launchArguments = ["-sample-connections", "-reset-sample"] + flags
        app.launchEnvironment = ["TAILTERM_THEME": "light", "TAILTERM_TEST_PORTS": TestSignal.ports]
        app.launch()
        XCTAssertTrue(app.buttons["row-gaivota"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    private func open() {
        tap("row-gaivota")
        XCTAssertTrue(app.staticTexts["sheet-title"].firstMatch.waitForExistence(timeout: 12))
        Thread.sleep(forTimeInterval: 1)
        tap("identity-trust")
        expectPrompt()
    }

    @MainActor
    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 8), "Missing \(id)", line: line)
        button.tap()
    }

    /// What VoiceOver reads is what the emulator shows.
    @MainActor private var screen: String { terminal.exists ? terminal.value as? String ?? "" : "" }

    @MainActor
    private func expect(_ text: String, line: UInt = #line) {
        let limit = Date().addingTimeInterval(12)
        while !screen.contains(text) && Date() < limit { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertTrue(screen.contains(text), "\(text) is not in: \(screen)", line: line)
    }

    /// Ready to type: the prompt is there and the keyboard opened by itself.
    @MainActor
    private func expectPrompt(line: UInt = #line) {
        expect("demo:~$", line: line)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "No keyboard", line: line)
    }

    /// From the extra keys to the keyboard under them.
    @MainActor
    private func keyboardGap() -> CGFloat {
        app.keyboards.firstMatch.frame.minY - app.descendants(matching: .any)["extra-keys"].firstMatch.frame.maxY
    }

    /// The system says less than what the keyboard covers on an iPad on its side, to XCTest too, so this looks at
    /// what is drawn: beside the keys, the bar has one colour from its top to its bottom.
    @MainActor
    private func expectWholeKeys(line: UInt = #line) {
        let rows = app.descendants(matching: .any).matching(identifier: "extra-keys")
        let limit = Date().addingTimeInterval(5)
        var row = CGRect.zero, colours: [String] = []
        repeat {
            row = rows.firstMatch.frame
            colours = column(app.windows.firstMatch.screenshot().image, at: row.minX + 4)
            if whole(row, colours) { break }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < limit
        XCTAssertTrue(whole(row, colours), "Something covers the extra keys at \(row): \(steps(colours))", line: line)
        XCTAssertEqual(rows.count, 1, "Two rows of extra keys", line: line)
    }

    /// The keys take 44 points of the 48 of the bar. The shadow of the keyboard, right over it, changes the colour by up
    /// to 9 in its last two points. The terminal is 8 away. In the middle there may be the letters of a key.
    private func whole(_ row: CGRect, _ colours: [String]) -> Bool {
        let top = Int(row.minY.rounded()) - 2, bottom = Int(row.maxY.rounded()) + 2
        guard row.height > 43.5, top > 0, bottom <= colours.count else { return false }
        func parts(_ colour: String) -> [Int] { colour.split(separator: "/").compactMap { Int($0) } }
        return (Array(top..<top + 16) + Array(bottom - 15..<bottom)).allSatisfy { point in
            zip(parts(colours[point]), [0x13, 0x18, 0x20]).allSatisfy { abs($0 - $1) <= (point < bottom - 2 ? 6 : 12) }
        }
    }

    /// Until the window stands still in its new shape. Halfway through, a touch goes astray.
    @MainActor
    private func turn(_ orientation: UIDeviceOrientation, line: UInt = #line) {
        XCUIDevice.shared.orientation = orientation
        let window = app.windows.firstMatch, limit = Date().addingTimeInterval(8)
        func turned() -> Bool {
            let frame = window.frame
            return frame.origin == .zero && (frame.width > frame.height) == orientation.isLandscape
        }
        while !turned() && Date() < limit { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertTrue(turned(), "It did not turn: \(window.frame)", line: line)
    }

    /// A finger does not ask whether the terminal can be tapped.
    @MainActor
    private func tapTerminal() { terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap() }

    @MainActor
    private func tapForKeyboard(line: UInt = #line) {
        tapTerminal()
        if app.keyboards.firstMatch.waitForExistence(timeout: 5) { return }
        // Tells a tap that was lost from a terminal that cannot have the focus.
        tapTerminal()
        XCTFail("No keyboard after the tap. A second one opens it: \(app.keyboards.firstMatch.waitForExistence(timeout: 5))", line: line)
    }

    /// The colour of each point of a column, from the top.
    private func column(_ image: UIImage, at x: CGFloat) -> [String] {
        let height = Int(image.size.height)
        guard let context = CGContext(data: nil, width: 1, height: height, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return [] }
        context.translateBy(x: -x, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        image.draw(at: .zero)
        UIGraphicsPopContext()
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        return (0..<height).map { "\(pixels[$0 * 4])/\(pixels[$0 * 4 + 1])/\(pixels[$0 * 4 + 2])" }
    }

    /// Where the colour changes, in the lower part of the screen.
    private func steps(_ colours: [String]) -> String {
        colours.indices.filter { $0 > colours.count / 4 && colours[$0] != colours[$0 - 1] }.prefix(40)
            .map { "\($0):\(colours[$0])" }.joined(separator: " ")
    }

    @MainActor
    private func shot(_ name: String) {
        let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        item.name = "TTExample-session-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    @MainActor
    private func menu(_ action: String) {
        tap("session-actions")
        let button = app.buttons[action].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing \(action)")
        button.tap()
    }

    @MainActor
    private func expectEnd(_ title: String, _ text: String) {
        let label = app.descendants(matching: .any)["ending-title"].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 12), "No panel")
        XCTAssertEqual(label.label, title)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "The keyboard covers the end")
        XCTAssertTrue(app.staticTexts["ending-text"].firstMatch.label.contains(text))
    }

    private static func marker(_ phase: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("tailterm-session-" + phase)
    }

    private func mark(_ phase: String) throws {
        if phase == "stop" { Thread.sleep(forTimeInterval: 1) }
        try Data().write(to: Self.marker(phase))
        if phase == "start" { Thread.sleep(forTimeInterval: 2) }
    }

    @MainActor
    func testCommandHistoryTurnAndEnds() throws {
        // A failure in the middle must not leave the recording open, which would end the whole run.
        addTeardownBlock { try? Data().write(to: Self.marker("stop")) }
        launch()
        try mark("start")
        open()
        shot("open")
        app.typeText("ola\n")
        expect("Olá do servidor de teste.")
        shot("output")
        app.typeText("linhas\n")
        expect("linha 200")
        terminal.swipeDown()
        XCTAssertTrue(app.buttons["scroll-end"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(screen.contains("linha 200"))
        shot("history")
        tap("scroll-end")
        expect("linha 200")
        try mark("stop")

        // The size and the kind of terminal, as the Machine got them. Turning loses nothing.
        turn(.landscapeLeft)
        Thread.sleep(forTimeInterval: 1)
        app.typeText("tamanho\n")
        expect("xterm-256color truecolor ")
        shot("landscape")
        // On an iPhone the bar gives its place to the terminal, until the keyboard goes.
        if !pad {
            let rows = try XCTUnwrap(screen.components(separatedBy: "truecolor ").last?.split(separator: "x").last?
                .prefix { $0.isNumber }).description
            XCTAssertGreaterThanOrEqual(Int(rows) ?? 0, 8, "Few rows on the side: \(rows)")
            XCTAssertFalse(app.buttons["session-actions"].firstMatch.exists)
            tap("hide-keyboard")
            XCTAssertTrue(app.buttons["session-actions"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            XCTAssertFalse(app.buttons["hide-keyboard"].firstMatch.exists)
            shot("landscape-closed")
            tapTerminal()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        }
        XCTAssertGreaterThanOrEqual(keyboardGap(), 0, "The keyboard covers part of the extra keys")
        if pad { expectWholeKeys() }
        let size = try XCTUnwrap(screen.components(separatedBy: "truecolor ").last?.prefix { !$0.isWhitespace })
        let columns = try XCTUnwrap(size.split(separator: "x").first.flatMap { Int($0) })
        XCTAssertGreaterThan(columns, 80, "The Machine kept the size of the portrait: \(size)")
        turn(.portrait)
        if pad { expectWholeKeys() }
        app.typeText("aviso\n")
        expect("aviso: disco quase cheio")

        app.typeText("sair 7\n")
        expectEnd("Sessão encerrada", "código 7")
        expect("última saída")
        expect("último erro")
        shot("exit")
        tap("session-reconnect")
        expectPrompt()
        XCTAssertFalse(screen.contains("último erro"))
        app.typeText("cair\n")
        expectEnd("A conexão com gaivota caiu", "Verifique a rede e reconecte.")
        expect("a rede vai cair")
        shot("dropped")
        tap("session-close")
        if !pad { XCTAssertTrue(app.buttons["row-gaivota"].firstMatch.waitForExistence(timeout: 5)) }
    }

    /// Opened on its side, turned, with the keyboard closed and open again.
    @MainActor
    func testTheKeyboardOfTheIPadLeavesTheExtraKeysWhole() throws {
        try XCTSkipUnless(pad)
        launch(turned: true)
        open()
        expectWholeKeys()
        shot("opened-landscape")
        tap("extra-ctrl")
        for orientation in [UIDeviceOrientation.portrait, .landscapeRight] {
            turn(orientation)
            expectWholeKeys()
            XCTAssertEqual(app.buttons["extra-ctrl"].firstMatch.value as? String, "Travada para a próxima tecla")
        }
        tap("extra-ctrl")
        // Without the keyboard, at the foot of the terminal.
        let up = app.descendants(matching: .any)["extra-keys"].firstMatch.frame.maxY
        menu("Ocultar teclado")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        expectWholeKeys()
        XCTAssertGreaterThan(app.descendants(matching: .any)["extra-keys"].firstMatch.frame.maxY, up + 100)
        tapForKeyboard()
        expectWholeKeys()
        // Turned without the keyboard, which opens on the side it finds.
        menu("Ocultar teclado")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        turn(.portrait)
        turn(.landscapeLeft)
        tapForKeyboard()
        expectWholeKeys()
        shot("reopened-landscape")
        app.typeText("ola\n")
        expect("Olá do servidor de teste.")
    }

    /// Each new terminal replaces the page that asked for it. The third time, with two taps in a row.
    @MainActor
    func testReconnectAgainAndAgain() {
        launch()
        open()
        for round in 1...3 {
            app.typeText("sair 7\n")
            expectEnd("Sessão encerrada", "código 7")
            let button = app.buttons["session-reconnect"].firstMatch
            if round < 3 { button.tap() } else { button.doubleTap() }
            expectPrompt()
            XCTAssertFalse(screen.contains("último erro"), "Round \(round) kept the old output")
        }
        app.typeText("ola\n")
        expect("Olá do servidor de teste.")
    }

    @MainActor
    func testKeysCopyPasteAndReturn() {
        launch()
        open()
        shot("keyboard")
        // Ctrl of the row and C of the keyboard.
        app.typeText("esquecido")
        tap("extra-ctrl")
        XCTAssertEqual(app.buttons["extra-ctrl"].firstMatch.value as? String, "Travada para a próxima tecla")
        shot("latched")
        app.typeText("c")
        expect("esquecido^C")
        app.typeText("ação é ç\n")
        expect("ação: comando não encontrado")

        // The Machine copies as an answer to a key, and the row pastes it with no permission alert.
        app.typeText("copiar\n")
        Thread.sleep(forTimeInterval: 1)
        tap("extra-paste")
        expect("[colado: 1 linhas]")
        expect("texto da máquina")

        UIPasteboard.general.string = "um\ndois\ntrês\nquatro\ncinco\nseis"
        tap("extra-paste")
        let question = app.alerts["Confirmar colagem"]
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        XCTAssertTrue(question.staticTexts["Colar 6 linhas no terminal?"].exists)
        shot("question")
        question.buttons["Cancelar"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertFalse(screen.contains("colado: 6"))
        tap("extra-paste")
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.buttons["Colar"].tap()
        expect("[colado: 6 linhas]")

        // A word, chosen by touch, goes round through the clipboard.
        terminal.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 20, dy: 10)).press(forDuration: 1)
        // Its last handle, five letters further. The font of the test is 12 points, 7.2 to a letter.
        let from = terminal.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 37, dy: 21))
        from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: 36, dy: 0)))
        shot("selection")
        menu("Copiar seleção")
        tap("extra-paste")
        expect("\ndemo:~$ e\n")
        // The size changes with the menu open.
        tap("session-actions")
        for change in ["Aumentar fonte", "Diminuir fonte"] {
            let button = app.buttons[change].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5), "The menu closed before " + change)
            button.tap()
        }
        app.buttons["Copiar tela"].firstMatch.tap()

        // The Session goes on behind the list, and after the background.
        if !pad {
            app.navigationBars.buttons.firstMatch.tap()
            let row = app.buttons["row-gaivota"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertTrue(row.label.contains("sessão aberta"))
            shot("row")
            row.tap()
        } else { shot("row") }
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        expect("seis")
        tapTerminal()
        app.typeText("ola\n")
        expect("Olá do servidor de teste.")
        tap("session-actions")
        XCTAssertTrue(app.buttons["Desconectar"].firstMatch.waitForExistence(timeout: 5))
        shot("menu")
        app.buttons["Desconectar"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Desconectado de gaivota"].waitForExistence(timeout: 8))
    }
}
