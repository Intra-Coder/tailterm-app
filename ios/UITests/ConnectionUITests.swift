import UIKit
import XCTest

/// Identity questions and logins on the SSH server that check.sh runs on this Mac. Every name,
/// address and key is invented, and no connection leaves the loopback.
final class ConnectionUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()
    @MainActor private var events = ""
    @MainActor private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func tearDown() async throws {
        // The log is all that is left of a failure on the Mac.
        guard (testRun?.totalFailureCount ?? 0) > 0 else { return }
        await MainActor.run { print(XCUIApplication().debugDescription) }
    }

    @MainActor
    private func launch(theme: String = "light", flags: [String] = [], reset: Bool = true, holdIdentity: Bool = false,
                        width: Int? = nil) {
        continueAfterFailure = false
        XCTAssertFalse(TestSignal.ports.isEmpty, "Run ios/Scripts/check.sh")
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-sample-connections"] + (reset ? ["-reset-sample"] : []) + flags
        app.launchEnvironment = ["TAILTERM_THEME": theme, "TAILTERM_TEST_PORTS": TestSignal.ports]
        if flags.contains("-sample-query") { events = TestSignal.channel(for: app) }
        if holdIdentity {
            app.launchEnvironment["TAILTERM_STILLNESS"] = "manual"
            events = TestSignal.channel(for: app)
        }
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
    private func expect(_ title: String, within seconds: TimeInterval = 12, line: UInt = #line) {
        let text = app.staticTexts.matching(identifier: "connection-title").matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(text.exists || text.waitForExistence(timeout: seconds), "Missing: \(title). On screen: \(app.staticTexts.allElementsBoundByIndex.map(\.label))", line: line)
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

    /// Trusts at a launch that holds the question, for a test of something else than the delay.
    /// testOnlyTheTrustButtonTrusts is the one that proves it.
    @MainActor
    private func trustHeldIdentity(line: UInt = #line) {
        TestSignal.post("identity-still", on: events, line: line)
        let trust = app.buttons["identity-trust"].firstMatch
        expectation(for: NSPredicate(format: "value == %@", "sample-ready"), evaluatedWith: trust)
        waitForExpectations(timeout: 5)
        trust.tap()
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

    private func mark(_ phase: String, clip: String = "connect") throws {
        try ClipRecording.mark(clip + "-" + phase)
    }

    @MainActor
    func testCleanSearchOpensTheReportedMachine() {
        launch(flags: ["-sample-query"])
        expectSheet("Confirmar a identidade de acorn")
        let fingerprint = app.descendants(matching: .any)["fingerprint"].firstMatch
        XCTAssertTrue(fingerprint.waitForExistence(timeout: 5))
        XCTAssertFalse((fingerprint.value as? String ?? "").isEmpty)
        let trust = app.buttons["seed-trust"].firstMatch
        XCTAssertTrue(app.buttons["seed-refuse"].firstMatch.isHittable)
        XCTAssertTrue(trust.isHittable)
        XCTAssertEqual(trust.label, "Confiar e buscar a lista")
        trust.tap()
        tap("row-birch")
        expectTerminal()
        XCTAssertFalse(app.buttons["identity-trust"].exists)
        disconnect()
    }

    @MainActor
    func testFailedListApprovalShowsItsAddressUntilCancellation() {
        launch(flags: ["-sample-query", "-sample-approvals", "-sample-page-fails"])
        expectSheet("Confirmar a identidade de acorn")
        XCTAssertTrue(app.buttons["seed-refuse"].firstMatch.isHittable)
        expectAvailable("seed-trust")
        tap("seed-trust")
        let address = app.descendants(matching: .any)["search-approval-address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 12))
        let expected = "https://login.tailscale.com/a/1234abcd"
        XCTAssertTrue(address.label == expected || address.value as? String == expected)
        XCTAssertTrue(app.staticTexts["Não foi possível abrir a página"].exists)
        XCTAssertTrue(app.staticTexts["Abra este endereço em outro aparelho:"].exists)
        XCTAssertEqual(app.buttons["search-approval-open"].firstMatch.label, "Tentar abrir")
        tap("search-approval-cancel")
        XCTAssertTrue(address.waitForNonExistence(timeout: 8))
    }

    @MainActor
    func testSettingsDismissalPresentsTheQueuedQuestion() {
        launch(flags: ["-sample-query", "-sample-held-query"])
        tap("settings")
        let seeds = app.buttons["edit-seeds"].firstMatch
        XCTAssertTrue(seeds.waitForExistence(timeout: 8))
        TestSignal.queueQuestion(on: events)
        XCTAssertTrue(seeds.isHittable)
        XCTAssertFalse(app.buttons["seed-trust"].exists)
        tap("Fechar")
        expectSheet("Confirmar a identidade de acorn")
        XCTAssertFalse(seeds.exists)
        tap("seed-refuse")
    }

    @MainActor
    func testRefuseThenPullToAskAgain() {
        launch(flags: ["-sample-query"])
        expectSheet("Confirmar a identidade de acorn")
        tap("seed-refuse")
        let refuse = app.buttons["seed-refuse"].firstMatch
        XCTAssertTrue(refuse.waitForNonExistence(timeout: 8))
        pullList(until: refuse)
        // An explicit retry resumes at the next Seed in the original order.
        expectSheet("Confirmar a identidade de pine")
        tap("seed-refuse")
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
    }

    /// A third of the window: one page at a time, as on an iPhone.
    @MainActor
    func testTrustInAThirdOfTheWindow() throws {
        try XCTSkipUnless(pad)
        launch(holdIdentity: true, width: 375)
        tap("row-aurora")
        expectSheet("Confirmar a identidade de aurora")
        shot("narrow-identity")
        trustHeldIdentity()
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
    func testSeedQuestionButtonsAnswerByTouch() {
        launchSeedExample()
        let refuse = app.buttons["seed-refuse"]
        XCTAssertEqual(refuse.label, "Não confiar")
        XCTAssertTrue(refuse.isHittable)
        shot("seed-320-AX5-refuse")
        refuse.tap()
        expectSeedResult("Identidade recusada")

        tap("Mostrar pergunta")
        expectSheet("Confirmar a identidade de acorn")
        let trust = revealSeedTrust()
        XCTAssertEqual(trust.label, "Confiar e buscar a lista")
        XCTAssertTrue(refuse.isHittable)
        shot("seed-320-AX5-trust")
        trust.tap()
        expectSeedResult("Identidade aceita")
    }

    @MainActor
    func testSeedQuestionReturnLeavesTheQuestionOpen() {
        launchSeedExample()
        let trust = revealSeedTrust()
        app.typeKey(.return, modifierFlags: [])
        waitForKeyboardNotice()
        XCTAssertTrue(app.buttons["seed-refuse"].isHittable)
        XCTAssertFalse(app.staticTexts["seed-result"].exists)

        trust.tap()
        expectSeedResult("Identidade aceita")
    }

    @MainActor
    private func launchSeedExample() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-sample-seed-question"]
        app.launchEnvironment = [:]
        app.launch()
        tap("Mostrar pergunta")
        expectSheet("Confirmar a identidade de acorn")
    }

    @MainActor
    private func revealSeedTrust() -> XCUIElement {
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        let trust = app.buttons["seed-trust"]
        let refuse = app.buttons["seed-refuse"]
        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        for _ in 0..<12 {
            if trust.isHittable && trust.frame.maxY <= refuse.frame.minY { return trust }
            start.press(forDuration: 0, thenDragTo: end)
        }
        XCTAssertTrue(trust.exists && trust.isHittable)
        XCTAssertLessThanOrEqual(trust.frame.maxY, refuse.frame.minY)
        return trust
    }

    @MainActor
    private func expectSeedResult(_ label: String) {
        XCTAssertTrue(app.buttons["seed-refuse"].waitForNonExistence(timeout: 5))
        let result = app.staticTexts["seed-result"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertEqual(result.label, label)
    }

    @MainActor
    func testOnlyTheTrustButtonTrusts() {
        launch(theme: "dark", holdIdentity: true)
        tap("row-aurora")
        expectSheet("Confirmar a identidade de aurora")
        tap("identity-trust")
        XCTAssertTrue(app.staticTexts["sheet-title"].exists, "An early tap trusted")
        TestSignal.post("identity-still", on: events)
        let trust = app.buttons["identity-trust"].firstMatch
        expectation(for: NSPredicate(format: "value == %@", "sample-ready"), evaluatedWith: trust)
        waitForExpectations(timeout: 5)
        // The touch would trust now. The drag and Enter still cannot answer the question.
        app.staticTexts["sheet-title"].firstMatch.press(forDuration: 0.1, thenDragTo: app.buttons["identity-refuse"].firstMatch)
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
        let fingerprint = app.descendants(matching: .any)["fingerprint"].firstMatch
        XCTAssertTrue(fingerprint.waitForExistence(timeout: 5))
        let trusted = fingerprint.value as? String ?? ""
        XCTAssertFalse(trusted.isEmpty)
        // One fingerprint in the sheet: its button needs no more than the word on it.
        XCTAssertEqual(app.buttons["copy-fingerprint"].label, "Copiar")
        Thread.sleep(forTimeInterval: 1)
        tap("identity-trust")
        expectTerminal()
        disconnect()
        tap("connection-retry")
        let close = app.buttons["mismatch-close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 12))
        expectSheet("A identidade de brisa mudou")
        let saved = app.descendants(matching: .any)["saved-fingerprint"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        XCTAssertEqual(saved.label, "Salva neste aparelho")
        XCTAssertEqual(saved.value as? String, trusted)
        XCTAssertEqual(fingerprint.label, "Recebida agora")
        XCTAssertNotEqual(fingerprint.value as? String, trusted)
        XCTAssertLessThan(saved.frame.minY, fingerprint.frame.minY)
        XCTAssertEqual(app.buttons["copy-saved-fingerprint"].label, "Copiar a impressão salva neste aparelho")
        XCTAssertEqual(app.buttons["copy-fingerprint"].label, "Copiar a impressão recebida agora")
        // A Machine of the list: nothing in the app yet checks a new identity, so nothing is advised.
        XCTAssertFalse(app.staticTexts["mismatch-reinstalled"].exists)
        // Each fingerprint says the type of its key, under it.
        let kinds = app.staticTexts.matching(NSPredicate(format: "label == %@", "Chave Ed25519"))
        XCTAssertEqual(kinds.count, 2)
        XCTAssertGreaterThan(kinds.element(boundBy: 0).frame.minY, saved.frame.minY)
        XCTAssertLessThan(kinds.element(boundBy: 0).frame.minY, fingerprint.frame.minY)
        XCTAssertGreaterThan(kinds.element(boundBy: 1).frame.minY, fingerprint.frame.minY)
        func expectNoWayPast(line: UInt = #line) {
            XCTAssertFalse(app.buttons["identity-trust"].exists, line: line)
            for word in ["Confiar", "Continuar", "Substituir", "Redefinir"] {
                let offered = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", word))
                XCTAssertEqual(offered.count, 0, word, line: line)
            }
        }
        expectNoWayPast()
        shot("mismatch")
        // Out of the app and back, as after locking the device: the sheet stays and nothing connects by itself.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        expectSheet("A identidade de brisa mudou")
        XCTAssertFalse(terminal.exists)
        expectNoWayPast()
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertFalse(terminal.exists)
        if !pad { expectList() }
    }

    /// The list has the same name in another tailnet by the time of the second try.
    @MainActor
    func testChoosingTheMachineIsLeftToTheOwner() {
        launch(flags: ["-sample-homonym"], holdIdentity: true)
        tap("row-aurora")
        expectSheet("Confirmar a identidade de aurora")
        trustHeldIdentity()
        expectTerminal()
        XCTAssertTrue(app.staticTexts["sheet-title"].waitForNonExistence(timeout: 5))
        disconnect()
        expect("Desconectado de aurora")
        tap("connection-retry")
        // One reading for VoiceOver, title and text.
        expect("Escolha a máquina na lista. O Tailterm não conseguiu confirmar qual delas é aurora.exemplo.ts.net e não se conectou.")
        for id in ["connection-retry", "connection-back", "connection-options"] { XCTAssertFalse(app.buttons[id].exists, id) }
        shot("choose")
        tap("connection-machines")
        expectList()
        XCTAssertFalse(app.staticTexts["sheet-title"].exists)
    }

    /// On the iPad in this position the list stays beside the page.
    @MainActor
    private func turnToLandscape() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        let deadline = Date().addingTimeInterval(8)
        while window.frame.width < window.frame.height && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
    }

    /// Asks for the list again, as the owner does.
    @MainActor
    private func pullList(until element: XCUIElement, line: UInt = #line) {
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 8), "The list is not beside the page", line: line)
        for _ in 0..<4 where !element.exists {
            let top = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            top.press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
            _ = element.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(element.exists, "The list did not change", line: line)
    }

    /// The rows that the list shows as the current one, also to VoiceOver.
    @MainActor
    private var current: [String] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'row-'"))
            .allElementsBoundByIndex.filter(\.isSelected).map(\.identifier)
    }

    @MainActor
    func testDisconnectClearsTheSelectedMachineInTheSidebar() throws {
        try XCTSkipUnless(pad)
        launch(holdIdentity: true)
        turn(.landscapeLeft)
        tap("row-aurora")
        expectSheet("Confirmar a identidade de aurora")
        trustHeldIdentity()
        expectTerminal()
        XCTAssertTrue(app.staticTexts["sheet-title"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(Set(current), ["row-aurora"])
        disconnect()
        expect("Desconectado de aurora")
        XCTAssertTrue(app.buttons["row-aurora"].firstMatch.isHittable)
        XCTAssertEqual(current, [])
    }

    /// Beside the notice, the list has the Machine that was open and its homonym, and marks neither.
    @MainActor
    func testNoRowIsTheCurrentOneWhileInDoubt() throws {
        try XCTSkipUnless(pad)
        launch(flags: ["-sample-homonym", "-sample-homonym-returns"], holdIdentity: true)
        tap("row-aurora")
        expectSheet("Confirmar a identidade de aurora")
        trustHeldIdentity()
        expectTerminal()
        XCTAssertTrue(app.staticTexts["sheet-title"].waitForNonExistence(timeout: 5))
        disconnect()
        expect("Desconectado de aurora")
        tap("connection-retry")
        XCTAssertTrue(app.buttons["connection-machines"].waitForExistence(timeout: 12))
        turnToLandscape()
        let opened = app.buttons["row-" + "aurora.exemplo.ts.net"].firstMatch, other = app.buttons["row-" + "aurora.outra.ts.net"].firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 8))
        XCTAssertEqual(current, [])
        pullList(until: opened)
        // The longer list has a search field, and is drawn again with it.
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["connection-machines"].exists && other.exists)
        XCTAssertEqual(current, [])
        shot("doubt")
        // The owner says which one, and from then on the list marks it.
        opened.tap()
        expectTerminal()
        XCTAssertEqual(Set(current), ["row-" + "aurora.exemplo.ts.net"])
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
        // Nothing listens there. Where the system does not refuse at once, the login gives up only at the
        // 30 s of the contract.
        expect("Não foi possível conectar a fiorde", within: 40)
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
    private func expectAvailable(_ action: String) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"),
                                               object: app.buttons[action].firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, action)
    }

    /// Resizing preserves the list Approval and leaves the next Session question free to appear.
    @MainActor
    func testSearchApprovalTurnedAndResizedLeavesRoomForTheNextQuestion() async throws {
        try XCTSkipUnless(pad)
        let search = app.staticTexts["approval-search"].firstMatch
        let session = app.staticTexts["approval-session"].firstMatch
        startListApproval()
        let window = app.windows.firstMatch

        @MainActor
        func settle(_ reached: (CGRect) -> Bool, line: UInt = #line) async {
            let deadline = ContinuousClock.now + .seconds(8)
            var previous = window.frame
            var unchangedSince = ContinuousClock.now
            while ContinuousClock.now < deadline {
                await Task.yield()
                let frame = window.frame
                if frame != previous {
                    previous = frame
                    unchangedSince = .now
                } else if reached(frame) && ContinuousClock.now - unchangedSince >= .milliseconds(250) {
                    return
                }
            }
            XCTFail("The window did not settle in the requested shape: \(window.frame)", line: line)
        }

        attachApproval("resize-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        await settle { $0.origin == .zero && $0.width > $0.height }
        XCTAssertTrue(search.waitForExistence(timeout: 8), "The turn closed the page")
        attachApproval("resize-landscape")
        let wide = window.frame.width

        func resize(to x: CGFloat) {
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                .withOffset(CGVector(dx: -4, dy: -4))
            let target = window.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: min(x, wide - window.frame.minX - 4), dy: window.frame.height - 4))
            corner.press(forDuration: 0.3, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.5)
        }

        resize(to: 400)
        await settle { $0.width < 600 }
        attachApproval("resize-narrow")
        XCTAssertLessThan(window.frame.width, 600, "The window did not get narrow")
        resize(to: 1400)
        await settle { $0.width > 700 }
        attachApproval("resize-wide")
        XCTAssertGreaterThan(window.frame.width, 700, "The window did not get wide again")
        XCTAssertTrue(search.waitForExistence(timeout: 8), "The page was lost on the way")
        tap("approval-page-close")
        XCTAssertTrue(search.waitForNonExistence(timeout: 8))
        attachApproval("resize-closed")
        expectAvailable("search-approval-open")
        tap("search-approval-open")
        XCTAssertTrue(search.waitForExistence(timeout: 12), "The page did not come back (wide was \(wide))")
        attachApproval("resize-again")
        try TestSignal.send("list-grant")
        XCTAssertTrue(search.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["row-birch"].waitForExistence(timeout: 12), "No list")
        tap("row-birch")
        XCTAssertTrue(session.waitForExistence(timeout: 12), "The next question did not appear")
        attachApproval("resize-next")
    }

    @MainActor
    private func startListApproval(theme: String = "light", flags: [String] = []) {
        launch(theme: theme, flags: ["-sample-query", "-sample-approvals"] + flags)
        expectSheet("Confirmar a identidade de acorn")
        let key = app.descendants(matching: .any)["fingerprint"].firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        XCTAssertFalse((key.value as? String ?? "").isEmpty)
        if flags.contains("-large-sample") { revealSeedTrust().tap() }
        else { tap("seed-trust") }
        XCTAssertTrue(app.staticTexts["approval-search"].firstMatch.waitForExistence(timeout: 12))
        let heading = app.staticTexts["approval-heading"].firstMatch
        XCTAssertEqual(heading.label, "acorn pede sua aprovação")
        XCTAssertLessThan(heading.frame.maxY, app.buttons["approval-page-close"].firstMatch.frame.midY)
        if !pad { XCTAssertEqual(app.sheets.count, 0) }
    }

    @MainActor
    private func attachApproval(_ name: String) {
        let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        item.name = "TTExample-connection-approval-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    @MainActor
    func testListApprovalBesideAnOpenSessionOrInPhoneSizes() async throws {
        let search = app.staticTexts["approval-search"].firstMatch
        let open = app.buttons["search-approval-open"].firstMatch
        let cancel = app.buttons["search-approval-cancel"].firstMatch
        let title = app.staticTexts["search-approval-title"].firstMatch
        var standardHeight: CGFloat = 0
        var standardPageHeight: CGFloat = 0
        for variant in (pad ? ["ipad-sidebar"] : ["iphone-light", "iphone-dark", "iphone-AX5"]) {
            let large = variant == "iphone-AX5"
            startListApproval(theme: variant == "iphone-dark" ? "dark" : "light",
                              flags: large ? ["-large-sample"] : [])
            let pageHeight = app.staticTexts["approval-heading"].firstMatch.frame.height
            if large {
                XCTAssertGreaterThan(pageHeight, standardPageHeight)
            } else {
                standardPageHeight = pageHeight
            }
            try TestSignal.send("list-grant")
            XCTAssertTrue(search.waitForNonExistence(timeout: 10))
            XCTAssertTrue(app.buttons["row-birch"].firstMatch.waitForExistence(timeout: 12))
            if pad {
                XCUIDevice.shared.orientation = .landscapeLeft
                let window = app.windows.firstMatch
                let deadline = ContinuousClock.now + .seconds(8)
                while window.frame.width < window.frame.height && ContinuousClock.now < deadline {
                    await Task.yield()
                }
                XCTAssertGreaterThan(window.frame.width, window.frame.height)
                tap("row-birch")
                XCTAssertTrue(app.staticTexts["approval-session"].firstMatch.waitForExistence(timeout: 12))
                try TestSignal.send("grant")
                expectTerminal()
            }
            TestSignal.post("query-again", on: events)
            XCTAssertTrue(search.waitForExistence(timeout: 12))
            tap("approval-page-close")
            expectAvailable("search-approval-open")
            expectAvailable("search-approval-cancel")
            XCTAssertEqual(title.label, "acorn pede sua aprovação")
            XCTAssertEqual(open.label, "Abrir página de aprovação")
            XCTAssertLessThanOrEqual(title.frame.maxY, open.frame.minY)
            XCTAssertLessThanOrEqual(open.frame.maxY, cancel.frame.minY)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(cancel.frame))
            if pad {
                XCTAssertTrue(terminal.isHittable)
                XCTAssertLessThanOrEqual(open.frame.maxX, terminal.frame.minX)
            } else if large {
                XCTAssertGreaterThan(title.frame.height, standardHeight)
            } else {
                standardHeight = title.frame.height
            }
            attachApproval(variant)
            cancel.tap()
            XCTAssertTrue(open.waitForNonExistence(timeout: 8))
            if pad { disconnect() }
        }
    }

    @MainActor
    func testConcurrentApprovalsOnPhoneOrActivationAcrossWindowsOnPad() throws {
        if pad { try checkOtherWindowShowsFailureThenBringsTheApprovalForward() }
        else { try checkPhoneOpensSessionWhileSearchStillWaitsForApproval() }
    }

    @MainActor
    private func checkOtherWindowShowsFailureThenBringsTheApprovalForward() throws {
        startListApproval(flags: ["-sample-windows", "-sample-fail-first-activation"])
        TestSignal.post("open-window", on: events)
        let show = app.buttons["search-show-window"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 20))
        expectAvailable("search-show-window")
        XCTAssertEqual(show.label, "Responder na outra janela")
        XCTAssertEqual(app.staticTexts["search-approval-title"].firstMatch.label, "acorn pede sua aprovação")
        attachApproval("ipad-two-windows")
        show.tap()
        let failure = app.staticTexts["search-show-failed"].firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 8))
        XCTAssertEqual(failure.label, "Não foi possível mostrar a outra janela.")
        show.tap()
        expectAvailable("approval-page-close")
        tap("approval-page-close")
        expectAvailable("search-approval-cancel")
        tap("search-approval-cancel")
        XCTAssertTrue(failure.waitForNonExistence(timeout: 8))
    }

    @MainActor
    private func checkPhoneOpensSessionWhileSearchStillWaitsForApproval() throws {
        startListApproval()
        try TestSignal.send("list-grant")
        let row = app.buttons["row-birch"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        let search = app.staticTexts["approval-search"].firstMatch
        XCTAssertTrue(search.waitForNonExistence(timeout: 8))
        TestSignal.post("query-again", on: events)
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        tap("approval-page-close")
        expectAvailable("search-approval-open")
        expectAvailable("row-birch")
        row.tap()
        let pending = app.staticTexts["search-waiting"].firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 12))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
        XCTAssertTrue(pending.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["approval-session"].firstMatch.exists)
        XCTAssertEqual(app.staticTexts["approval-heading"].firstMatch.label, "birch pede sua aprovação")
        XCTAssertFalse(search.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "approval-page-close").count, 1)
        tap("approval-page-close")
        expect("birch pede sua aprovação")
        let cancel = app.buttons["connection-cancel"].firstMatch
        expectAvailable("connection-cancel")
        let bounds = app.windows.firstMatch.frame
        XCTAssertEqual(cancel.frame.minX - bounds.minX, 16, accuracy: 2)
        XCTAssertEqual(bounds.maxX - cancel.frame.maxX, 16, accuracy: 2)
        tap("connection-cancel")
        expectAvailable("search-approval-open")
        tap("search-approval-open")
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        try TestSignal.send("list-grant")
        XCTAssertTrue(search.waitForNonExistence(timeout: 10))
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertFalse(terminal.exists)
    }

    @MainActor
    func testSessionAndSearchApprovalsSurviveBackgroundAndCancelIndependently() async throws {
        let session = app.staticTexts["approval-session"].firstMatch
        let search = app.staticTexts["approval-search"].firstMatch
        let close = app.buttons.matching(identifier: "approval-page-close")
        let pending = app.staticTexts["search-waiting"].firstMatch
        let reopen = app.buttons["search-approval-open"].firstMatch
        func only(_ visible: XCUIElement, _ hidden: XCUIElement) {
            XCTAssertTrue(visible.waitForExistence(timeout: 12))
            XCTAssertTrue(hidden.waitForNonExistence(timeout: 5))
            XCTAssertEqual(close.count, 1)
        }

        for cancel in (pad ? ["neither", "session", "search"] : ["deferred"]) {
            launch(flags: ["-sample-query", "-sample-approvals"])
            expectSheet("Confirmar a identidade de acorn")
            let fingerprint = app.descendants(matching: .any)["fingerprint"].firstMatch
            XCTAssertTrue(fingerprint.waitForExistence(timeout: 8))
            XCTAssertFalse((fingerprint.value as? String ?? "").isEmpty)
            tap("seed-trust")
            only(search, session)
            try TestSignal.send("list-grant")
            XCTAssertTrue(search.waitForNonExistence(timeout: 10))
            if pad {
                XCUIDevice.shared.orientation = .landscapeLeft
                let window = app.windows.firstMatch
                let deadline = ContinuousClock.now + .seconds(8)
                while window.frame.width < window.frame.height && ContinuousClock.now < deadline {
                    await Task.yield()
                }
                XCTAssertGreaterThan(window.frame.width, window.frame.height)
            }
            tap("row-birch")
            only(session, search)
            TestSignal.post("query-again", on: events)
            if !pad {
                XCTAssertTrue(app.staticTexts["search-deferred"].firstMatch.waitForExistence(timeout: 10))
                only(session, search)
                close.firstMatch.tap()
                expect("birch pede sua aprovação")
                tap("connection-cancel")
                only(search, session)
                try TestSignal.send("list-grant")
                XCTAssertTrue(search.waitForNonExistence(timeout: 10))
                XCTAssertTrue(app.buttons["row-birch"].waitForExistence(timeout: 8))
                continue
            }
            XCTAssertTrue(pending.waitForExistence(timeout: 10))
            only(session, search)
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
            app.activate()
            XCTAssertTrue(pending.waitForExistence(timeout: 10))
            only(session, search)
            close.firstMatch.tap()
            only(search, session)
            close.firstMatch.tap()
            XCTAssertTrue(reopen.waitForExistence(timeout: 8))
            expect("birch pede sua aprovação")
            XCTAssertEqual(app.staticTexts["search-approval-title"].firstMatch.label, "acorn pede sua aprovação")
            XCTAssertEqual(reopen.label, "Abrir página de aprovação")
            XCTAssertLessThanOrEqual(reopen.frame.maxX, app.collectionViews.firstMatch.frame.maxX)
            for action in ["connection-cancel", "search-approval-cancel", "search-approval-open"] {
                expectAvailable(action)
            }
            if cancel == "session" {
                tap("connection-cancel")
                tap("search-approval-open")
                only(search, session)
                try TestSignal.send("list-grant")
                XCTAssertTrue(search.waitForNonExistence(timeout: 10))
                XCTAssertTrue(reopen.waitForNonExistence(timeout: 8))
                XCTAssertFalse(terminal.exists)
                if pad { showList() }
                XCTAssertTrue(app.buttons["row-birch"].waitForExistence(timeout: 8))
                continue
            }
            if cancel == "search" {
                tap("search-approval-cancel")
            } else {
                tap("search-approval-open")
                only(search, session)
                try TestSignal.send("list-grant")
                XCTAssertTrue(search.waitForNonExistence(timeout: 10))
            }
            XCTAssertTrue(reopen.waitForNonExistence(timeout: 8))
            expect("birch pede sua aprovação")
            XCTAssertFalse(terminal.exists)
            tap("approval-open")
            only(session, search)
            try TestSignal.send("grant")
            expectTerminal()
            XCTAssertEqual(close.count, 0)
            disconnect()
        }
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
        launch(flags: ["-sample-release", "-login-off"], reset: false)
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
