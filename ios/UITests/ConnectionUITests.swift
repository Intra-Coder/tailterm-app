import UIKit
import XCTest

/// From the list to a login on the SSH server that check.sh runs on this Mac. Every name, address
/// and key is invented, and no connection leaves the loopback.
final class ConnectionUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()
    @MainActor private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// What was on the page when it failed goes to the log.
    override func tearDownWithError() throws {
        guard let testRun, testRun.totalFailureCount > 0 else { return }
        MainActor.assumeIsolated { print(XCUIApplication().debugDescription) }
    }

    @MainActor
    private func launch(theme: String = "light", flags: [String] = [], reset: Bool = true, stillness: Int? = nil,
                        width: Int? = nil) {
        continueAfterFailure = false
        XCTAssertFalse(TestSignal.ports.isEmpty, "Run ios/Scripts/check.sh")
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-sample-connections"] + (reset ? ["-reset-sample"] : []) + flags
        app.launchEnvironment = ["TAILTERM_THEME": theme, "TAILTERM_TEST_PORTS": TestSignal.ports]
        app.launchEnvironment["TAILTERM_STILLNESS"] = stillness.map(String.init)
        app.launchEnvironment["TAILTERM_WIDTH"] = width.map(String.init)
        app.launch()
    }

    @MainActor
    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 8), "Missing \(id)", line: line)
        button.tap()
    }

    /// The page says this in its title.
    @MainActor
    private func expect(_ title: String, line: UInt = #line) {
        let text = app.staticTexts.matching(identifier: "connection-title").matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(text.exists || text.waitForExistence(timeout: 12), "Missing: \(title). On screen: \(app.staticTexts.allElementsBoundByIndex.map(\.label))", line: line)
    }

    @MainActor private var terminal: XCUIElement { app.descendants(matching: .any)["session-terminal"].firstMatch }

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

    @MainActor
    private func expectTerminal(line: UInt = #line) {
        XCTAssertTrue(terminal.exists || terminal.waitForExistence(timeout: 12), "No terminal", line: line)
    }

    @MainActor
    private func disconnect() {
        tap("session-actions")
        let action = app.buttons["Desconectar"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        action.tap()
    }

    @MainActor
    private func expectSheet(_ title: String, line: UInt = #line) {
        let text = app.staticTexts["sheet-title"].firstMatch
        XCTAssertTrue(text.exists || text.waitForExistence(timeout: 12), "Missing sheet", line: line)
        XCTAssertEqual(text.label, title, line: line)
    }

    @MainActor
    private func shot(_ name: String) {
        let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        item.name = "TTExample-connection-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    @MainActor
    private func expectList(line: UInt = #line) {
        XCTAssertTrue(app.buttons["row-aurora"].waitForExistence(timeout: 8), "Not at the list", line: line)
        XCTAssertFalse(app.staticTexts["connection-title"].exists, line: line)
    }

    private func mark(_ phase: String) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tailterm-connect-" + phase)
        if phase == "stop" { Thread.sleep(forTimeInterval: 2) }
        try Data().write(to: file)
        if phase == "start" { Thread.sleep(forTimeInterval: 2) }
    }

    @MainActor
    func testTrustLoginAndDisconnect() throws {
        launch()
        XCTAssertTrue(app.buttons["row-aurora"].waitForExistence(timeout: 10))
        try mark("start")
        tap("row-aurora")
        expectSheet("Confirmar a identidade de aurora")
        // The short name asks, and the full one says which Machine it is.
        let title = app.staticTexts["sheet-title"].firstMatch, identity = app.staticTexts["machine-identity"].firstMatch
        XCTAssertEqual(identity.label, "aurora.exemplo.ts.net")
        XCTAssertGreaterThanOrEqual(identity.frame.minY, title.frame.maxY)
        shot("identity")
        Thread.sleep(forTimeInterval: 1)
        tap("identity-trust")
        expectTerminal()
        // The new title is already behind the sheet while it closes.
        XCTAssertTrue(app.staticTexts["sheet-title"].firstMatch.waitForNonExistence(timeout: 5))
        shot("open")
        Thread.sleep(forTimeInterval: 1)
        disconnect()
        expect("Desconectado de aurora")
        shot("disconnected")
        try mark("stop")

        // The key is known now. Turning the device keeps the connection.
        tap("connection-retry")
        expectTerminal()
        turn(.landscapeLeft)
        expectTerminal()
        shot("open-landscape")
        turn(.portrait)
        expectTerminal()
        if pad { disconnect() } else {
            // Leaving the page keeps the Session, and the row says so.
            app.navigationBars.buttons.firstMatch.tap()
            expectList()
            XCTAssertTrue(app.buttons["row-aurora"].firstMatch.label.contains("sessão aberta"))
        }
        guard pad else { return }
        // A third of the window: one page at a time, as on an iPhone.
        launch(width: 375)
        tap("row-aurora")
        expectSheet("Confirmar a identidade de aurora")
        Thread.sleep(forTimeInterval: 1)
        shot("narrow-identity")
        tap("identity-trust")
        expectTerminal()
        XCTAssertTrue(app.staticTexts["sheet-title"].waitForNonExistence(timeout: 5))
        shot("narrow-open")
    }

    /// The first keys make the simulator say, for a moment, that it found a keyboard.
    @MainActor
    private func waitForKeyboardNotice() {
        let notice = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if notice.waitForExistence(timeout: 2) { XCTAssertTrue(notice.waitForNonExistence(timeout: 15)) }
    }

    @MainActor
    func testOnlyTheTrustButtonTrusts() {
        launch(theme: "dark", stillness: 3)
        tap("row-aurora")
        expectSheet("Confirmar a identidade de aurora")
        tap("identity-trust")
        XCTAssertTrue(app.staticTexts["sheet-title"].exists, "An early tap trusted")
        app.staticTexts["sheet-title"].firstMatch.press(forDuration: 0.1, thenDragTo: app.buttons["identity-refuse"].firstMatch)
        // From here on the button would trust, so nothing but its own caution stops Enter.
        Thread.sleep(forTimeInterval: 3)
        app.typeKey(.return, modifierFlags: [])
        waitForKeyboardNotice()
        XCTAssertTrue(app.staticTexts["sheet-title"].exists, "A drag or Enter closed the question")
        XCTAssertFalse(terminal.exists)
        shot("identity-dark")
        // The other form of Esc. XCTest's own Esc and Enter reach no app as a key press, so the
        // real ones remain to be checked on a device.
        app.typeKey(".", modifierFlags: .command)
        expect("Você não confiou em aurora")
        waitForKeyboardNotice()
        shot("refused")
        tap("connection-retry")
        expectSheet("Confirmar a identidade de aurora")
        tap("identity-refuse")
        expect("Você não confiou em aurora")
        tap("connection-back")
        if !pad { expectList() }
    }

    @MainActor
    func testChangedIdentityHasNoWayPast() {
        launch()
        tap("row-brisa")
        expectSheet("Confirmar a identidade de brisa")
        Thread.sleep(forTimeInterval: 1)
        tap("identity-trust")
        expectTerminal()
        disconnect()
        tap("connection-retry")
        let close = app.buttons["mismatch-close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 12))
        expectSheet("A identidade de brisa mudou")
        XCTAssertFalse(app.buttons["identity-trust"].exists)
        shot("mismatch")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertFalse(terminal.exists)
        if !pad { expectList() }
    }

    @MainActor
    func testEachRefusalSaysWhy() {
        launch()
        func trustAndRead(_ machine: String, _ text: String) {
            tap("row-" + machine)
            expectSheet("Confirmar a identidade de \(machine)")
            Thread.sleep(forTimeInterval: 1)
            tap("identity-trust")
            expect("Não foi possível conectar a \(machine)")
            XCTAssertEqual(app.staticTexts["connection-text"].label, text)
            shot(machine)
            tap("connection-back")
        }
        trustAndRead("cedro", "A máquina recusou o login sem senha. Verifique se o Tailscale SSH está ativo e permite esse usuário.")
        if pad { showList() }
        trustAndRead("duna", "A política da tailnet negou o login. Revise as regras de SSH para esta máquina e este usuário.")
        if pad { showList() }
        tap("row-fiorde")
        expect("Não foi possível conectar a fiorde")
        XCTAssertEqual(app.staticTexts["connection-text"].label,
                       "Verifique se ela está ligada, conectada ao Tailscale e com o SSH ativo.")
        shot("fiorde")
    }

    /// On an iPad in portrait the list may be under the page.
    @MainActor
    private func showList() {
        let toggle = app.buttons["show-machines"]
        if !app.buttons["row-aurora"].exists && toggle.exists { toggle.tap() }
    }

    @MainActor
    func testApprovalIsGrantedOrCancelled() throws {
        launch()
        tap("row-eco")
        expectSheet("Confirmar a identidade de eco")
        Thread.sleep(forTimeInterval: 1)
        tap("identity-trust")
        let close = app.buttons["approval-page-close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 12))
        shot("approval-page")
        // Closing the page does not cancel, and the panel opens it again.
        close.tap()
        expect("eco pede sua aprovação")
        shot("approval")
        tap("approval-open")
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        try TestSignal.send("grant")
        expectTerminal()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        disconnect()
        expect("Desconectado de eco")

        // With another Session open, giving up the approval still leads to Machines and not to it.
        if pad { showList() } else {
            tap("connection-back")
            expectList()
        }
        tap("row-aurora")
        expectSheet("Confirmar a identidade de aurora")
        Thread.sleep(forTimeInterval: 1)
        tap("identity-trust")
        expectTerminal()
        if pad { showList() } else {
            app.navigationBars.buttons.firstMatch.tap()
            expectList()
        }
        tap("row-eco")
        XCTAssertTrue(close.waitForExistence(timeout: 12))
        close.tap()
        tap("connection-cancel")
        XCTAssertTrue(terminal.waitForNonExistence(timeout: 5), "Another Session took the place of the approval")
        if !pad { expectList() } else { XCTAssertTrue(app.staticTexts["Escolha uma máquina"].waitForExistence(timeout: 5)) }

        if pad { showList() }
        tap("row-eco")
        XCTAssertTrue(close.waitForExistence(timeout: 12))
        try TestSignal.send("deny")
        expect("O acesso a eco não foi aprovado")
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        shot("approval-denied")
    }

    @MainActor
    func testLargestTextReachesEveryButton() {
        launch(theme: "dark", flags: ["-large-sample"])
        XCTAssertTrue(app.buttons["row-aurora"].waitForExistence(timeout: 10))
        // Rows below the screen do not exist yet, and the search bar floats over the last ones.
        let row = app.buttons["row-duna"]
        for _ in 0..<8 where !row.exists || row.frame.midY > app.frame.height * 0.75 {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        tap("row-duna")
        expectSheet("Confirmar a identidade de duna")
        shot("large-identity")
        XCTAssertTrue(app.buttons["identity-refuse"].isHittable)
        Thread.sleep(forTimeInterval: 1)
        // Refusing stays in sight. Trusting comes after the fingerprint, which is read from its first line to its last.
        let trust = app.buttons["identity-trust"].firstMatch
        XCTAssertGreaterThanOrEqual(trust.frame.minY, app.buttons["copy-fingerprint"].frame.maxY)
        let edge = app.buttons["identity-refuse"].frame.minY
        let fingerprint = app.descendants(matching: .any)["fingerprint"].firstMatch
        func scroll(until done: () -> Bool) -> Bool {
            for _ in 0..<16 where !done() {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52))
                start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38)),
                            withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            return done()
        }
        let reached = scroll { fingerprint.frame.minY < edge * 0.6 }
        XCTAssertTrue(reached)
        XCTAssertGreaterThan(fingerprint.frame.minY, 0)
        shot("large-fingerprint")
        let finished = scroll { app.buttons["copy-fingerprint"].frame.maxY <= edge }
        XCTAssertTrue(finished)
        shot("large-fingerprint-end")
        let last = scroll { trust.isHittable && trust.frame.maxY <= edge }
        XCTAssertTrue(last)
        tap("identity-trust")
        expect("Não foi possível conectar a duna")
        XCTAssertTrue(app.staticTexts["sheet-title"].waitForNonExistence(timeout: 5))
        // However long, it starts at its title.
        let title = app.staticTexts["connection-title"].firstMatch
        XCTAssertGreaterThanOrEqual(title.frame.minY, app.navigationBars["duna"].frame.maxY)
        XCTAssertTrue(app.buttons["connection-retry"].isHittable)
        XCTAssertTrue(app.buttons["connection-back"].isHittable)
        shot("large-failure")
    }

    /// What Release does: the list is there, and nothing logs in.
    @MainActor
    func testReleaseSaysThatLoginIsNotAvailable() {
        launch()
        XCTAssertTrue(app.buttons["row-aurora"].waitForExistence(timeout: 10))
        launch(flags: ["-sample-release"], reset: false)
        let row = app.buttons["machine"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let title = app.staticTexts["connection-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.hasSuffix("ainda não está disponível"))
        shot("release")
        tap("connection-options")
        XCTAssertTrue(app.textFields["login-user"].waitForExistence(timeout: 5))
    }
}
