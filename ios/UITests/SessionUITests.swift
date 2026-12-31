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
        if flags.contains("-large-sample") {
            let row = app.buttons["row-gaivota"].firstMatch
            XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout: 10))
            for _ in 0..<14 where !row.exists || !row.isHittable { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
        }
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
        // The keyboard of an iPad has a key with the name of an item of this menu. Only the menu is meant.
        let button = app.collectionViews.buttons[action].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing \(action)")
        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 5), "The menu stayed open")
    }

    /// A keyboard that was put away may stay in the tree, with no height.
    @MainActor
    private func expectKeyboard(out: Bool, line: UInt = #line) {
        let keyboard = app.keyboards.firstMatch, limit = Date().addingTimeInterval(5)
        func isOut() -> Bool { keyboard.exists && keyboard.frame.height > 0 }
        while isOut() != out && Date() < limit { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertEqual(isOut(), out, out ? "No keyboard" : "The keyboard stayed", line: line)
    }

    @MainActor
    private func expectEnd(_ title: String, _ text: String) {
        let label = app.descendants(matching: .any)["ending-title"].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 12), "No panel")
        XCTAssertEqual(label.label, title)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "The keyboard covers the end")
        XCTAssertTrue(app.staticTexts["ending-text"].firstMatch.label.contains(text))
    }

    /// The panel of a Session that Reconectar did not connect, for a row typed as an address: the words are
    /// reached by scrolling and both buttons stay whole, upright and sideways.
    @MainActor
    func testAddressNoticeIsReachedAtTheLargestText() {
        let address = "100.64.0.1", flags = ["-sample-shell-address"]
        launch(flags)
        tap("add-machine")
        let field = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(address + "\n")
        // gaivota is in the list at this address, so the app asks first.
        tap("add-anyway")
        XCTAssertTrue(app.staticTexts["homonyms"].firstMatch.waitForNonExistence(timeout: 8))
        app.terminate()

        // The same Machines, now with the largest text.
        app.launchArguments = ["-sample-connections", "-large-sample"] + flags
        app.launch()
        let row = app.buttons["row-" + address].firstMatch
        // Rows below the screen do not exist yet: on a small phone, this one is the only one there.
        _ = row.waitForExistence(timeout: 10)
        for _ in 0..<14 where !row.exists || row.frame.midY > app.frame.height * 0.75 {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        tap("row-" + address)
        let trust = app.buttons["identity-trust"].firstMatch, refuse = app.buttons["identity-refuse"].firstMatch
        XCTAssertTrue(refuse.waitForExistence(timeout: 12), "No identity question")
        Thread.sleep(forTimeInterval: 1)
        for _ in 0..<24 where !trust.isHittable || trust.frame.maxY > refuse.frame.minY {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52)).press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38)),
                withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        trust.tap()
        expectPrompt()
        app.typeText("sair 7\n")
        expectEnd("Sessão encerrada", "código 7")
        tap("session-reconnect")

        let connect = app.buttons["session-address"].firstMatch, list = app.buttons["session-list"].firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 12), "No notice about the address")
        XCTAssertEqual(connect.label, "Conectar a " + address)
        let panel = app.scrollViews.containing(.staticText, identifier: "ending-title").firstMatch
        let line = UIFont.preferredFont(forTextStyle: .body, compatibleWith:
            UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)).lineHeight
        func drag(from: CGFloat, to: CGFloat) {
            panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from)).press(
                forDuration: 0.05, thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)),
                withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            turn(orientation)
            shot(orientation.isLandscape ? "address-notice-landscape" : "address-notice")
            let window = app.windows.firstMatch.frame.insetBy(dx: -1, dy: -1)
            for button in [connect, list] {
                XCTAssertTrue(button.isHittable, "Out of reach: \(button.frame)")
                XCTAssertTrue(window.contains(button.frame), "Cut: \(button.frame) in \(window)")
                // Squeezed, the words are drawn outside the button.
                XCTAssertGreaterThanOrEqual(button.frame.height, line)
            }
            // On a narrow phone the address does not fit in one line.
            if window.width < 500 { XCTAssertGreaterThanOrEqual(connect.frame.height, 2 * line) }
            XCTAssertLessThanOrEqual(connect.frame.maxY, list.frame.minY + 1)
            XCTAssertLessThanOrEqual(panel.frame.maxY, connect.frame.minY + 1, "The words go under the buttons")
            XCTAssertGreaterThanOrEqual(panel.frame.height, line, "No room for the words")
            XCTAssertTrue(window.contains(panel.frame), "Cut: \(panel.frame) in \(window)")
            // Each text shows its first line and, further down, its last one.
            for id in ["ending-title", "ending-text"] {
                let words = app.staticTexts[id].firstMatch
                for _ in 0..<30 where words.frame.minY < panel.frame.minY - 1 { drag(from: 0.2, to: 0.8) }
                XCTAssertGreaterThanOrEqual(words.frame.minY, panel.frame.minY - 1, "Top of " + id)
                for _ in 0..<30 where words.frame.maxY > panel.frame.maxY + 1 { drag(from: 0.8, to: 0.2) }
                XCTAssertLessThanOrEqual(words.frame.maxY, panel.frame.maxY + 1, "End of " + id)
            }
        }
    }

    @MainActor
    func testCommandHistoryTurnAndEnds() throws {
        // Close the recording even if the test fails before it reaches the stop marker.
        addTeardownBlock { try? ClipRecording.mark("session-stop") }
        launch()
        try ClipRecording.mark("session-start")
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
        try ClipRecording.mark("session-stop")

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
        // Nine Machines make the sidebar's search field available alongside the Session.
        for name in ["zabele", "zangao"] {
            tap("add-machine")
            let address = app.textFields["manual-address"].firstMatch
            XCTAssertTrue(address.waitForExistence(timeout: 5))
            address.tap()
            address.typeText(name)
            tap("save")
            XCTAssertTrue(address.waitForNonExistence(timeout: 5))
        }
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
        // The key of the system puts the keyboard away and leaves the focus in the terminal. One tap brings it
        // back, with Ctrl still latched and nothing sent to the Machine.
        let ctrl = app.buttons["extra-ctrl"].firstMatch
        let latched = "Travada para a próxima tecla"
        XCTAssertEqual(ctrl.label, "Ctrl")
        XCTAssertEqual(ctrl.value as? String, "Solta")
        tap("extra-ctrl")
        XCTAssertEqual(ctrl.value as? String, latched, "After tapping Ctrl")
        let before = screen
        app.keyboards.buttons["Ocultar teclado"].firstMatch.tap()
        expectKeyboard(out: false)
        expectWholeKeys()
        XCTAssertEqual(ctrl.value as? String, latched, "After hiding the keyboard")
        tapTerminal()
        expectKeyboard(out: true)
        expectWholeKeys()
        XCTAssertEqual(ctrl.label, "Ctrl")
        XCTAssertEqual(ctrl.value as? String, latched, "After reopening the keyboard")
        XCTAssertEqual(screen, before)
        shot("back-after-the-key")
        app.typeText("c")
        expect("^C")
        XCTAssertEqual(ctrl.value as? String, "Solta", "After sending Ctrl+C")
        shot("after-consuming-ctrl")
        app.typeText("ola\n")
        expect("Olá do servidor de teste.")
        // Put away by the key again, the touch of a word still chooses it. The first tap only puts the selection
        // away, and the one after it brings the keyboard.
        app.keyboards.buttons["Ocultar teclado"].firstMatch.tap()
        expectKeyboard(out: false)
        terminal.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 20, dy: 10)).press(forDuration: 1)
        XCTAssertTrue(app.menuItems["Copiar"].waitForExistence(timeout: 5), "The press chose nothing")
        expectKeyboard(out: false)
        tapTerminal()
        XCTAssertTrue(app.menuItems["Copiar"].waitForNonExistence(timeout: 5))
        // A fixed window on purpose: nothing announces that the keyboard will not come, and it is already away.
        Thread.sleep(forTimeInterval: 1)
        expectKeyboard(out: false)
        tapTerminal()
        expectKeyboard(out: true)

        // Focus going to another field is different from putting away the system keyboard.
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        for (query, hide) in [("gaivota", false), ("zabele", true)] {
            let terminalBeforeSearch = screen
            tap("extra-ctrl")
            XCTAssertEqual(ctrl.value as? String, latched)
            if hide {
                app.keyboards.buttons["Ocultar teclado"].firstMatch.tap()
                expectKeyboard(out: false)
                expectWholeKeys()
                XCTAssertEqual(ctrl.value as? String, latched, "After hiding, before focusing the search field")
            }
            search.tap()
            search.typeText(query)
            XCTAssertTrue((search.value as? String)?.hasSuffix(query) == true)
            XCTAssertEqual(screen, terminalBeforeSearch)
            tapTerminal()
            XCTAssertEqual(ctrl.value as? String, "Solta", "After returning from the search field")
        }
        app.typeText("aviso\n")
        expect("aviso: disco quase cheio")
        shot("after-search-focus")
    }

    /// Each new terminal replaces the page that asked for it. The third time, with two taps in a row.
    @MainActor
    func testReconnectAgainAndAgain() throws {
        try openHeldSession()
        for round in 1...3 {
            app.typeText("sair 7\n")
            expectEnd("Sessão encerrada", "código 7")
            if round == 1 {
                let old = screen
                let cancel = try pendingReconnect(round: round)
                shot("reconnect-pending")
                cancel.tap()
                XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
                XCTAssertTrue(app.buttons["session-reconnect"].firstMatch.waitForExistence(timeout: 5))
                expectEnd("Sessão encerrada", "código 7")
                XCTAssertEqual(screen, old)
                try TestSignal.send("held-shell-refuse")
                _ = try pendingReconnect(round: round)
                try TestSignal.send("held-shell-refuse")
                expectEnd("Não foi possível conectar a gaivota", "recusou o login")
                XCTAssertEqual(screen, old)
                shot("reconnect-refused")
            }
            _ = try pendingReconnect(round: round, double: round == 3)
            try TestSignal.send("held-shell-open")
            expectPrompt()
            XCTAssertFalse(screen.contains("último erro"), "Round \(round) kept the old output")
        }
        app.typeText("ola\n")
        expect("Olá do servidor de teste.")
        app.terminate()
        try checkReconnectAndCancelTargetsAtTheLargestText()
    }

    @MainActor
    private func checkReconnectAndCancelTargetsAtTheLargestText() throws {
        try openHeldSession(largestText: true)
        app.typeText("sair 7\n")
        expectEnd("Sessão encerrada", "código 7")
        let old = screen
        let cancel = try pendingReconnect(round: 1, double: true)
        let progress = app.staticTexts["session-reconnecting"].firstMatch
        let reason = app.scrollViews.containing(.any, identifier: "ending-title").firstMatch
        XCTAssertTrue(reason.exists)
        XCTAssertLessThanOrEqual(reason.frame.maxY, progress.frame.minY)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(progress.frame))
        XCTAssertLessThanOrEqual(progress.frame.maxY, cancel.frame.minY)
        shot("reconnect-large-pending")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["session-reconnect"].firstMatch.waitForExistence(timeout: 5))
        expectEnd("Sessão encerrada", "código 7")
        XCTAssertEqual(screen, old)
        try TestSignal.send("held-shell-refuse")
    }

    @MainActor
    private func openHeldSession(largestText: Bool = false) throws {
        launch(["-sample-held-shell"] + (largestText ? ["-large-sample"] : []))
        tap("row-gaivota")
        let trust = app.buttons["identity-trust"].firstMatch, refuse = app.buttons["identity-refuse"].firstMatch
        XCTAssertTrue(refuse.waitForExistence(timeout: 12), "No identity question")
        Thread.sleep(forTimeInterval: 1)
        if largestText {
            for _ in 0..<24 where !trust.isHittable || trust.frame.maxY > refuse.frame.minY {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52)).press(
                    forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
            }
        }
        trust.tap()
        try TestSignal.send("held-shell-wait", waitForByte: true)
        try TestSignal.send("held-shell-open")
        expectPrompt()
    }

    @MainActor
    private func pendingReconnect(round: Int, double: Bool = false) throws -> XCUIElement {
        let retry = app.buttons["session-reconnect"].firstMatch
        XCTAssertTrue(retry.isHittable, "Round \(round): Reconectar is out of reach")
        let target = retry.frame
        let old = screen
        if double { retry.doubleTap() } else { retry.tap() }
        let progress = app.staticTexts["session-reconnecting"].firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 8), "Round \(round): no pending reconnect")
        XCTAssertEqual(progress.label, "Reconectando a gaivota…")
        let cancel = app.buttons["session-reconnect-cancel"].firstMatch
        XCTAssertTrue(cancel.isHittable, "Round \(round): cancel is out of reach")
        XCTAssertFalse(cancel.frame.intersects(target), "Round \(round): cancel overlaps the old reconnect target")
        XCTAssertEqual(cancel.label, "Cancelar reconexão")
        XCTAssertFalse(retry.exists)
        XCTAssertEqual(screen, old, "Round \(round): the previous output changed")
        expectKeyboard(out: false)
        try TestSignal.send("held-shell-wait", waitForByte: true)
        return cancel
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
