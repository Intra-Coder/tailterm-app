import UIKit
import XCTest

/// "Tirar da lista manual" and "Remover". Every name and address is invented.
final class RemovalUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()
    @MainActor private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    @MainActor private var events = ""
    private let gone = "nas.tail1234.ts.net"

    override func tearDown() async throws {
        let failed = (testRun?.totalFailureCount ?? 0) > 0
        await MainActor.run {
            // The log is all that is left of a failure on the Mac.
            if failed { print(XCUIApplication().debugDescription) }
            XCUIDevice.shared.orientation = .portrait
        }
    }

    @MainActor
    private func launch(_ flags: [String] = [], theme: String = "light", width: Int? = nil) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-sample-machines", "-sample-removal", "-reset-sample"] + flags
        app.launchEnvironment = ["TAILTERM_THEME": theme]
        app.launchEnvironment["TAILTERM_WIDTH"] = width.map(String.init)
        events = TestSignal.channel(for: app)
        app.launch()
    }

    @MainActor
    private func button(_ id: String, line: UInt = #line) -> XCUIElement {
        let found = app.buttons[id].firstMatch
        XCTAssertTrue(found.exists || found.waitForExistence(timeout: 8), "Missing \(id)", line: line)
        return found
    }

    /// Rows below the screen do not exist yet. The first collection is the list, also with a sheet over it.
    @MainActor
    private func reachRow(_ element: XCUIElement, line: UInt = #line) {
        for _ in 0..<14 where !element.exists || !element.isHittable {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(element.exists, line: line)
    }

    @MainActor
    private func options(_ row: String, line: UInt = #line) {
        // At the largest size the small iPhone shows what is above the rows, and no row yet.
        let ready = NSPredicate(format: "identifier BEGINSWITH 'row-' OR label BEGINSWITH 'Lista obtida de '")
        XCTAssertTrue(app.descendants(matching: .any).matching(ready).firstMatch.waitForExistence(timeout: 12), line: line)
        let found = app.buttons["row-" + row].firstMatch
        reachRow(found, line: line)
        found.tap()
        XCTAssertTrue(app.textFields["login-user"].firstMatch.waitForExistence(timeout: 8), line: line)
    }

    @MainActor
    private func title(_ text: String, line: UInt = #line) {
        let found = app.staticTexts["sheet-title"].firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: 8), line: line)
        let same = NSPredicate(format: "label == %@", text)
        expectation(for: same, evaluatedWith: found)
        waitForExpectations(timeout: 40)
    }

    @MainActor
    private func shot(_ name: String) {
        let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        item.name = "TTExample-removal-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    /// At the largest size Cancelar stays at the bottom, and the text and Remover pass behind it. A touch on
    /// a Remover still half covered would cancel.
    @MainActor
    private func reachRemover(line: UInt = #line) {
        let last = button("removal-remove", line: line), edge = button("removal-close", line: line).frame.minY
        app.scrollSheet(to: last, above: edge, line: line)
        XCTAssertLessThanOrEqual(last.frame.maxY, edge, line: line)
    }

    /// The button waits half a second, so that a touch meant for the text before does not count.
    @MainActor
    private func confirm() {
        let remove = button("removal-remove")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        remove.tap()
    }

    /// HM28 and HM29. The sentence says what the row does, and it does that.
    @MainActor
    func testTheManualMarkGoes() {
        launch()
        options("farol")
        let effect = app.staticTexts["unmark-effect"].firstMatch
        app.scrollSheet(to: effect)
        XCTAssertTrue(effect.label.hasPrefix("Ela continua na lista enquanto a consulta a informar."))
        XCTAssertFalse(app.buttons["remove"].exists)
        shot("unmark-stays")
        button("unmark").tap()
        XCTAssertTrue(effect.waitForNonExistence(timeout: 8))
        app.scrollSheet(to: app.textFields["login-user"].firstMatch, down: false)
        button("leave").tap()
        options("mar")
        app.scrollSheet(to: effect)
        XCTAssertTrue(effect.label.hasPrefix("Ela sai da lista, porque a consulta não a oferece para conexão."))
        // Named without an identity: the sheet never says that it was left out.
        let remove = app.buttons["remove"].firstMatch
        app.scrollSheet(to: remove)
        remove.tap()
        title("Remover mar.tail1234.ts.net?")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH 'Ela apareceu na última consulta, respondida por atlas' AND label ENDSWITH 'mas sem identidade para conferir.'"
        )).firstMatch.exists)
        shot("unidentified")
        button("removal-close").tap()
        let unmark = app.buttons["unmark"].firstMatch
        app.scrollSheet(to: unmark, down: false)
        button("unmark").tap()
        XCTAssertTrue(app.buttons["row-mar"].firstMatch.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["row-farol"].firstMatch.waitForExistence(timeout: 8))
    }

    /// HM29 with something typed: one question, and "Continuar editando" can still save.
    @MainActor
    func testWhatWasTypedOutlivesTheRow() {
        launch()
        for keeps in [true, false] {
            let row = keeps ? gone : "mar", name = keeps ? gone : "mar"
            options(row)
            let field = app.textFields["login-user"].firstMatch
            field.tap()
            field.typeText("piloto\n")
            let unmark = app.buttons["unmark"].firstMatch
            app.scrollSheet(to: unmark)
            unmark.tap()
            let alert = app.alerts.firstMatch
            XCTAssertTrue(alert.staticTexts["Descartar as alterações?"].waitForExistence(timeout: 8))
            XCTAssertTrue(alert.staticTexts["\(name) já saiu da lista. O que você mudou nas opções não foi salvo."].exists)
            shot(keeps ? "typed-row-left" : "typed-row-left-again")
            alert.buttons[keeps ? "Continuar editando" : "Descartar"].tap()
            if keeps {
                XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
                button("save").tap()
            }
            XCTAssertTrue(field.waitForNonExistence(timeout: 8))
            XCTAssertTrue(app.buttons["row-farol"].firstMatch.waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["row-" + row].firstMatch.exists)
        }
    }

    /// Cancel keeps all. Remover takes the row away and leaves its homonym.
    @MainActor
    func testRemoverAsksAndRemoves() {
        launch()
        options(gone)
        let remove = app.buttons["remove"].firstMatch
        app.scrollSheet(to: remove)
        XCTAssertTrue(app.buttons["unmark"].exists)
        shot("options")
        remove.tap()
        title("Remover \(gone)?")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Ela não apareceu na última consulta, respondida por atlas'")).firstMatch.exists)
        for lost in ["opções", "identidade salva"] { XCTAssertTrue(app.staticTexts[lost].exists, lost) }
        XCTAssertFalse(app.staticTexts["textos não salvos"].exists)
        XCTAssertLessThan(button("removal-close").frame.minY, button("removal-remove").frame.minY)
        shot("question")
        turn(.landscapeLeft)
        XCTAssertTrue(button("removal-remove").isHittable)
        shot("question-landscape")
        turn(.portrait)
        button("removal-close").tap()
        app.scrollSheet(to: remove)
        remove.tap()
        title("Remover \(gone)?")
        confirm()
        XCTAssertTrue(app.buttons["row-" + gone].firstMatch.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["sheet-title"].exists)
        // Its homonym was typed by the short name, and is now the only one.
        options("nas")
        app.scrollSheet(to: remove)
        XCTAssertFalse(app.buttons["unmark"].exists)
        remove.tap()
        title("Remover nas?")
        XCTAssertTrue(app.staticTexts["Ela sai da lista."].exists)
        shot("typed")
    }

    /// HM31. The search arrives with the question open.
    @MainActor
    func testASearchThatNamesItCancels() {
        launch(["-sample-removal-returns"])
        options(gone)
        let remove = app.buttons["remove"].firstMatch
        app.scrollSheet(to: remove)
        remove.tap()
        title("Remover \(gone)?")
        TestSignal.post("report-machine", on: events)
        title("\(gone) apareceu na consulta")
        XCTAssertTrue(app.staticTexts["Nada foi apagado."].exists)
        XCTAssertFalse(app.buttons["removal-remove"].exists)
        shot("appeared")
        button("removal-close").tap()
        XCTAssertTrue(app.staticTexts["unmark-effect"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(remove.exists)
    }

    /// HM32. Only directions, there and back.
    @MainActor
    func testASeedLeavesTheSeedsFirst() {
        launch()
        options("atlas")
        let remove = app.buttons["remove"].firstMatch
        app.scrollSheet(to: remove)
        remove.tap()
        title("atlas também é máquina de consulta")
        XCTAssertTrue(app.staticTexts["Adicione outra antes, para a lista continuar funcionando."].exists)
        XCTAssertFalse(app.buttons["removal-remove"].exists)
        shot("seed")
        button("removal-seeds").tap()
        XCTAssertTrue(app.textFields["seed-name"].firstMatch.waitForExistence(timeout: 8))
        // The list has a bar too, and a small window shows the title in the page, not in the bar.
        app.navigationBars.containing(.button, identifier: "save").buttons.firstMatch.tap()
        XCTAssertTrue(app.textFields["seed-name"].firstMatch.waitForNonExistence(timeout: 8))
        app.scrollSheet(to: app.textFields["login-user"].firstMatch, down: false)
        XCTAssertFalse(app.staticTexts["sheet-title"].exists)
        button("leave").tap()
        XCTAssertTrue(app.buttons["row-atlas"].firstMatch.waitForExistence(timeout: 8))
    }

    /// The frame changes before the screen stops turning.
    @MainActor
    private func turn(_ orientation: UIDeviceOrientation, line: UInt = #line) {
        XCUIDevice.shared.orientation = orientation
        let window = app.windows.firstMatch, limit = Date().addingTimeInterval(8)
        func done() -> Bool { (window.frame.width > window.frame.height) == orientation.isLandscape }
        while !done() && Date() < limit { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        XCTAssertTrue(done(), line: line)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
    }

    /// The sheet of Remover is open here, and another window takes the Machine out.
    @MainActor
    private func takenOut(_ how: String, typing: Bool) -> XCUIElement {
        launch(["-sample-taken-" + how])
        options(gone)
        let field = app.textFields["login-user"].firstMatch
        if typing {
            field.tap()
            field.typeText("piloto\n")
        }
        let remove = app.buttons["remove"].firstMatch
        app.scrollSheet(to: remove)
        remove.tap()
        title("Remover \(gone)?")
        TestSignal.post("take-machine-out", on: events)
        XCTAssertTrue(app.staticTexts["sheet-title"].firstMatch.waitForNonExistence(timeout: 20))
        return field
    }

    @MainActor
    func testARemovalElsewhereSaysThatTheEditWasNotSaved() {
        let field = takenOut("removed", typing: true)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts["\(gone) não está mais na lista"].waitForExistence(timeout: 8))
        XCTAssertTrue(alert.staticTexts["Suas alterações não foram salvas."].exists)
        XCTAssertEqual(alert.buttons.count, 1)
        shot("taken-removed")
        alert.buttons["Fechar"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.buttons["row-" + gone].firstMatch.exists)
    }

    @MainActor
    func testAnEditOutlivesTheRowTakenOutElsewhere() {
        let field = takenOut("unmarked", typing: true)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts["Descartar as alterações?"].waitForExistence(timeout: 8))
        XCTAssertTrue(alert.staticTexts["\(gone) já saiu da lista. O que você mudou nas opções não foi salvo."].exists)
        shot("taken-unmarked")
        alert.buttons["Continuar editando"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        button("save").tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor
    func testWithoutAnEditOptionsClosesByItself() {
        let field = takenOut("removed", typing: false)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertTrue(app.buttons["row-farol"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["row-" + gone].firstMatch.exists)
    }

    /// The last row left, so the title takes the focus, and it had scrolled away with the list.
    @MainActor
    func testTheTitleComesBackAfterTheLastRow() {
        launch(["-large-sample"], width: pad ? 320 : nil)
        options(gone)
        // The keyboard would cover part of the button.
        if app.keyboards.firstMatch.waitForExistence(timeout: 3) { app.typeText("\n") }
        let remove = app.buttons["remove"].firstMatch
        app.scrollSheet(to: remove, above: app.frame.maxY - 80)
        remove.tap()
        title("Remover \(gone)?")
        reachRemover()
        confirm()
        XCTAssertTrue(app.buttons["row-" + gone].firstMatch.waitForNonExistence(timeout: 8))
        let heading = app.staticTexts["Todas as máquinas · 4"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertTrue(heading.isHittable)
    }

    /// The files are made to fail from outside the app, with no example and no hook. A removal that cannot
    /// start asks to try again, one that stops midway asks to finish, and recents that cannot be read
    /// neither hold it back nor bring the name again.
    @MainActor
    func testAFailedRemovalAsksAgainAndFinishes() throws {
        continueAfterFailure = false
        let files = try AppPreferences()
        addTeardownBlock { files.release() }
        XCUIDevice.shared.orientation = .portrait

        func launch() {
            app.launchArguments = []
            app.launchEnvironment = [:]
            app.launch()
            let add = button("add-machine")
            expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: add)
            waitForExpectations(timeout: 12)
        }
        let field = app.textFields["manual-address"].firstMatch
        let login = app.textFields["login-user"].firstMatch
        func add(_ name: String) {
            button("add-machine").tap()
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            field.tap()
            field.typeText(name)
            button("save").tap()
            XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        }
        func open(_ name: String) {
            let options = app.buttons["Opções de " + name].firstMatch
            reachRow(options)
            options.tap()
            XCTAssertTrue(login.waitForExistence(timeout: 8))
        }
        /// With a login of its own, so that there are Options to erase.
        func addWithOptions(_ name: String) {
            add(name)
            open(name)
            login.tap()
            login.typeText("piloto")
            button("save").tap()
            XCTAssertTrue(login.waitForNonExistence(timeout: 8))
        }
        func ask(_ name: String) {
            open(name)
            if app.keyboards.firstMatch.waitForExistence(timeout: 3) { login.typeText("\n") }
            let remove = app.buttons["remove"].firstMatch
            for _ in 0..<8 where !remove.exists || !remove.isHittable {
                let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.54))
                let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
                low.press(forDuration: 0.05, thenDragTo: high, withVelocity: .slow, thenHoldForDuration: 0.1)
            }
            remove.tap()
            title("Remover \(name)?")
        }
        /// The sheet ignores a touch in its first half second.
        func touch(_ id: String, until done: () -> Bool, line: UInt = #line) {
            let target = app.buttons[id].firstMatch
            for _ in 0..<10 where !done() {
                if target.exists && target.isHittable { target.tap() }
                _ = app.staticTexts["sheet-title"].firstMatch.waitForNonExistence(timeout: 1)
            }
            XCTAssertTrue(done(), "Nothing came of \(id)", line: line)
        }
        let sheet = app.staticTexts["sheet-title"].firstMatch
        func gone(_ name: String) {
            XCTAssertTrue(login.waitForNonExistence(timeout: 8))
            XCTAssertTrue(app.buttons["Opções de " + name].firstMatch.waitForNonExistence(timeout: 8))
        }

        launch()
        addWithOptions("cedar")
        ask("cedar")
        try files.permit(0o000, "options")
        let again = app.buttons["removal-again"].firstMatch
        touch("removal-remove") { again.exists }
        title("Não foi possível remover cedar")
        XCTAssertTrue(app.staticTexts["Nada foi apagado."].exists)
        try files.permit(0o644, "options")
        touch("removal-again") { !sheet.exists }
        gone("cedar")

        addWithOptions("willow")
        app.terminate()
        try files.write(#"["willow"]"#, to: "recent")
        launch()
        let recents = app.staticTexts["Recentes"].firstMatch
        XCTAssertTrue(recents.waitForExistence(timeout: 8))
        ask("willow")
        try files.permit(0o000, "recent")
        try files.permit(0o500)
        touch("removal-remove") { again.exists }
        title("A remoção de willow não terminou")
        try files.permit(0o755)
        touch("removal-again") { !sheet.exists }
        gone("willow")

        app.terminate()
        try files.permit(0o644, "recent")
        launch()
        add("willow")
        XCTAssertTrue(app.buttons["Opções de willow"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(recents.exists)
        ask("willow")
        touch("removal-remove") { !sheet.exists }
        gone("willow")
        app.terminate()
    }

    private func mark(_ phase: String) throws {
        try ClipRecording.mark(phase)
    }

    /// The two ways out of the list, one after the other. Recorded on the iPhone.
    @MainActor
    func testBothWaysOutOfTheList() throws {
        guard !pad else { return }
        launch()
        XCTAssertTrue(app.buttons["row-farol"].firstMatch.waitForExistence(timeout: 12))
        try mark("unmark-start")
        let list = app.collectionViews.firstMatch
        for _ in 0..<2 { list.swipeUp(velocity: .slow) }
        for _ in 0..<2 { list.swipeDown(velocity: .slow) }
        options(gone)
        let field = app.textFields["login-user"].firstMatch
        field.tap()
        field.typeText("piloto\n")
        let unmark = app.buttons["unmark"].firstMatch
        app.scrollSheet(to: unmark)
        unmark.tap()
        let keep = app.alerts.buttons["Continuar editando"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 1)
        keep.tap()
        XCTAssertTrue(keep.waitForNonExistence(timeout: 5))
        button("save").tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.buttons["row-" + gone].firstMatch.exists)
        try mark("unmark-stop")

        try mark("remove-start")
        options("mar")
        let remove = app.buttons["remove"].firstMatch
        for confirms in [false, true] {
            app.scrollSheet(to: remove)
            remove.tap()
            title("Remover mar.tail1234.ts.net?")
            Thread.sleep(forTimeInterval: 1)
            if confirms { confirm() } else { button("removal-close").tap() }
            XCTAssertTrue(app.staticTexts["sheet-title"].firstMatch.waitForNonExistence(timeout: 8))
        }
        XCTAssertTrue(app.buttons["row-mar"].firstMatch.waitForNonExistence(timeout: 8))
        try mark("remove-stop")
    }

    /// 253 letters, 320 points and the largest size: nothing is cut. Only Cancelar is always in sight,
    /// and Remover comes after all that would be lost.
    @MainActor
    func testTheLongestNameFits() {
        launch(["-sample-removal-long", "-large-sample"], theme: "dark", width: pad ? 320 : nil)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'row-longa'")).firstMatch
        reachRow(row)
        row.tap()
        let remove = app.buttons["remove"].firstMatch
        XCTAssertTrue(app.textFields["login-user"].firstMatch.waitForExistence(timeout: 8))
        app.scrollSheet(to: remove)
        remove.tap()
        let title = app.staticTexts["sheet-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.label.count, "Remover ?".count + 253)
        XCTAssertGreaterThanOrEqual(title.frame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(title.frame.maxX, app.frame.maxX)
        XCTAssertGreaterThan(title.frame.height, 200)
        XCTAssertTrue(button("removal-close").isHittable)
        let last = button("removal-remove"), lost = app.staticTexts["opções"].firstMatch
        XCTAssertTrue(lost.exists)
        XCTAssertGreaterThanOrEqual(last.frame.minY, lost.frame.maxY)
        shot("large-question")
        reachRemover()
        XCTAssertTrue(button("removal-close").isHittable)
        shot("large-question-end")
    }
}

private extension XCUIApplication {
    /// Scroll the front form by starting between controls, out of the keyboard and fixed buttons.
    @MainActor
    func scrollSheet(to element: XCUIElement, down: Bool = true, above edge: CGFloat? = nil, line: UInt = #line) {
        let deadline = ContinuousClock.now + .seconds(10)
        let keyboard = keyboards.firstMatch, keyboardWasOpen = keyboard.exists
        func reached() -> Bool {
            element.exists && element.isHittable && (edge.map { element.frame.maxY <= $0 } ?? true)
        }

        for _ in 0..<8 {
            if reached() { return }
            if ContinuousClock.now >= deadline { break }
            let decision = descendants(matching: .any)["sample-decision-scroll"].firstMatch
            let inDecision = decision.exists
            let form = inDecision ? decision : descendants(matching: .any)["sample-preference-form"].firstMatch
            guard form.exists else { break }
            let window = frame
            let bounds = form.frame.intersection(window)
            guard !bounds.isEmpty else { break }
            let safe = buttons["removal-close"].firstMatch
            var bottom = bounds.maxY
            if keyboard.exists { bottom = min(bottom, keyboard.frame.minY) }
            if inDecision, safe.exists { bottom = min(bottom, safe.frame.minY) }
            guard bottom > bounds.minY else { break }
            let viewport = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bottom - bounds.minY)
            let controls = [form.buttons, textFields, secureTextFields, switches, form.links]
                .flatMap(\.allElementsBoundByIndex).map(\.frame)
            guard ContinuousClock.now < deadline, let drag = sheetDrag(in: viewport, avoiding: controls, down: down) else { break }
            let screen = coordinate(withNormalizedOffset: .zero)
            func point(_ location: CGPoint) -> XCUICoordinate {
                screen.withOffset(CGVector(dx: location.x - window.minX, dy: location.y - window.minY))
            }
            point(drag.start).press(forDuration: 0.05, thenDragTo: point(drag.end), withVelocity: XCUIGestureVelocity(rawValue: 600),
                                    thenHoldForDuration: 0.1)
            if !keyboardWasOpen, keyboard.exists { break }
        }
        if reached() && (keyboardWasOpen || !keyboard.exists) { return }
        let window = frame
        let visible = staticTexts.allElementsBoundByIndex.filter { $0.frame.intersects(window) }.prefix(12).map(\.label)
        let controls = buttons.allElementsBoundByIndex.filter { $0.frame.intersects(window) }.prefix(12).map(\.identifier)
        XCTFail("Out of reach: \(element). Keyboard: \(keyboard.exists). Text: \(visible). Buttons: \(controls).", line: line)
    }
}

private func sheetDrag(in viewport: CGRect, avoiding controls: [CGRect], down: Bool) -> (start: CGPoint, end: CGPoint)? {
    let area = viewport.insetBy(dx: 8, dy: 8)
    guard area.height >= 80, area.width > 0 else { return nil }
    let obstacles = controls.map { $0.insetBy(dx: -5, dy: -5) }
    let rows: [CGFloat] = down ? [0.83, 0.70, 0.57, 0.44] : [0.17, 0.30, 0.43, 0.56]
    let columns: [CGFloat] = [0.2, 0.5, 0.8]
    let points = rows.flatMap { row in
        columns.map { column in
            CGPoint(x: area.minX + area.width * column, y: area.minY + area.height * row)
        }
    }
    guard let start = points.first(where: { point in !obstacles.contains(where: { $0.contains(point) }) }) else { return nil }
    return (start, CGPoint(x: start.x, y: down ? area.minY : area.maxY))
}
