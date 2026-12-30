import UIKit
import XCTest

/// The notice about the added Machines, alone in its class so that a draft runs only this.
final class ManualNoticeUITests: XCTestCase {
    @MainActor
    func testAddingIsOfferedOnlyWhenItWorks() {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchEnvironment = ["TAILTERM_THEME": "light"]

        func launch(_ flags: String...) {
            app.launchArguments = ["-sample-machines"] + flags
            app.launch()
        }
        func shot(_ name: String) {
            let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            item.name = "TTExample-notice-" + name
            item.lifetime = .keepAlways
            add(item)
        }
        func check(_ text: String) {
            XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 8), "Missing state")
        }
        func tap(_ id: String) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 8), "Missing action")
            button.tap()
        }

        // Typing without a tap only works in a field that has the focus.
        func checkFocus() {
            let field = app.textFields["manual-address"].firstMatch
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "The field lost the focus")
            app.typeText("x")
            XCTAssertEqual(field.value as? String, "alfax")
            app.typeText(XCUIKeyboardKey.delete.rawValue)
            XCTAssertEqual(field.value as? String, "alfa")
        }

        // The registrations are damaged too, so adding would only fail.
        launch("-reset-sample", "-sample-broken-names", "-sample-broken-registry")
        check("Primeiro, redefina a confiança.")
        check("Por segurança, novas conexões estão bloqueadas. Seus textos não salvos continuam neste aparelho.")
        XCTAssertTrue(app.buttons["reset-trust"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["replace-manual"].exists)
        XCTAssertFalse(app.buttons["add-machine"].firstMatch.isEnabled)
        shot("registry")

        launch("-reset-sample", "-sample-broken-names")
        check("Para usá-las, adicione-as de novo.")
        shot("names")
        tap("replace-manual")
        let field = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        // The first of the list: rows below the screen do not exist yet.
        field.typeText("alfa")
        tap("save")
        XCTAssertTrue(app.alerts["Substituir a lista ilegível?"].waitForExistence(timeout: 5))
        shot("replace")
        // A no leaves the text there and the field ready.
        app.alerts.buttons["Cancelar"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
        checkFocus()
        tap("save")
        XCTAssertTrue(app.alerts["Substituir a lista ilegível?"].waitForExistence(timeout: 5))
        tap("Substituir")
        XCTAssertTrue(field.waitForNonExistence(timeout: 8), "The sheet stayed open: saving failed")
        XCTAssertTrue(app.buttons["row-alfa"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Para usá-las, adicione-as de novo."].exists)
        // The same name again: the reason appears and the field is ready too.
        tap("add-machine")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("alfa")
        tap("save")
        check("Essa máquina já está na lista.")
        checkFocus()

        // Another window replaces the list while the question waits. Only the phone shows the largest letters.
        for large in UIDevice.current.userInterfaceIdiom == .pad ? [false] : [false, true] {
            let size = large ? ["-large-sample"] : []
            app.launchArguments = ["-sample-machines", "-reset-sample", "-sample-broken-names", "-sample-repair-race"] + size
            app.launch()
            let add = app.buttons["replace-manual"].firstMatch
            XCTAssertTrue(add.waitForExistence(timeout: 8))
            for _ in 0..<4 where !add.isHittable { app.swipeUp(velocity: .slow) }
            add.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText("alfa")
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'save'")).firstMatch.tap()
            let alert = app.alerts["Substituir a lista ilegível?"]
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            alert.buttons["Substituir"].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
            let title = app.staticTexts["add-warning"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 8))
            for _ in 0..<20 where !title.isHittable { Thread.sleep(forTimeInterval: 0.25) }
            XCTAssertTrue(title.isHittable, "The warning is out of sight")
            XCTAssertEqual(title.label, "A lista mudou enquanto você editava")
            XCTAssertFalse(app.keyboards.firstMatch.exists, "The keyboard opened by itself")
            if !large {
                check("Nada foi substituído. Tente de novo para adicionar alfa.")
                XCTAssertEqual(field.value as? String, "alfa")
            }
            shot(large ? "conflict-large" : "conflict")
            let again = app.buttons["add-again"].firstMatch
            for _ in 0..<4 where !again.isHittable { app.swipeUp(velocity: .slow) }
            again.tap()
            XCTAssertTrue(title.waitForNonExistence(timeout: 8))
            XCTAssertFalse(alert.exists, "Asked again about a list that can be read")
            XCTAssertTrue(field.waitForNonExistence(timeout: 8), "The sheet stayed open: saving failed")
            if !large { for name in ["row-alfa", "row-brisa"] { XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 8)) } }
        }

        // What Release says when a Machine is tapped.
        launch("-sample-release")
        tap("machine")
        check("Esta versão ainda não consegue conferir a identidade das máquinas.")
        shot("unavailable")
        app.terminate()
    }

    @MainActor
    func testAddingValidatesTheAddress_P030() {
        var app = launchClean()
        removeAllManualMachines(in: app)

        // Footer shows the default Login user and Cancel works empty or with text.
        tapButton("add-machine", in: app)
        let field = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Para uma máquina que nenhuma máquina de consulta lista. Entra como alex, sem senha nem chave."].firstMatch.exists)
        tapButton("leave", in: app)
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)

        tapButton("add-machine", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("willow")
        tapButton("leave", in: app)
        let discard = app.alerts.firstMatch
        XCTAssertTrue(discard.staticTexts["Descartar as alterações?"].waitForExistence(timeout: 5))
        discard.buttons["Continuar editando"].tap()
        XCTAssertTrue(discard.waitForNonExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "willow")
        tapButton("leave", in: app)
        XCTAssertTrue(discard.staticTexts["Descartar as alterações?"].waitForExistence(timeout: 5))
        discard.buttons["Descartar"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Opções de willow"].firstMatch.exists)

        // Invalid entries keep the typed text and display the validation example.
        let genericError = "Digite um nome da tailnet (como homelab ou homelab.exemplo.ts.net) ou um endereço 100.x da tailnet."
        let numericError = "Um nome só de números não funciona sozinho. Use o nome completo, como 2024.exemplo.ts.net."
        let rejected: [(String, String)] = [
            ("fd7a:115c:a1e0::1", genericError),
            ("192.168.0.1", genericError),
            ("198.51.100.3", genericError),
            ("100.064.1.1", genericError),
            ("box.example.com", genericError),
            ("-bad", genericError),
            ("bad-", genericError),
            (String(repeating: "a", count: 64), genericError),
            ("2024", numericError),
        ]
        for (entry, expected) in rejected {
            tapButton("add-machine", in: app)
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            field.tap()
            field.typeText(entry)
            tapButton("save", in: app)
            let reason = app.staticTexts["invalid-address"].firstMatch
            XCTAssertTrue(reason.waitForExistence(timeout: 5), "Missing error for \(entry)")
            XCTAssertEqual(reason.label, expected, "Unexpected error for \(entry)")
            XCTAssertEqual(field.value as? String, entry)
            tapButton("leave", in: app)
            XCTAssertTrue(discard.waitForExistence(timeout: 5))
            discard.buttons["Descartar"].tap()
            XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        }

        // Valid entries normalize spaces, case and trailing dot, and survive relaunch.
        let longLabel = "a-" + String(repeating: "b", count: 60) + "z"
        let accepted: [(typed: String, optionsName: String, expectedLabel: String)] = [
            (" HomeLab. ", "homelab", "homelab"),
            ("100.64.0.0", "100.64.0.0", "100.64.0.0"),
            ("100.127.255.255", "100.127.255.255", "100.127.255.255"),
            ("Maple.Example.TS.NET.", "maple", "maple.example.ts.net"),
            (longLabel, longLabel, longLabel),
        ]
        for item in accepted {
            addManualMachine(item.typed, in: app)
            verifyListed(optionsName: item.optionsName, expectedLabel: item.expectedLabel, in: app)
        }

        app.terminate()
        app = launchClean()
        for item in accepted {
            verifyListed(optionsName: item.optionsName, expectedLabel: item.expectedLabel, in: app)
        }
        removeAllManualMachines(in: app)
        app.terminate()
    }

    @MainActor
    func testAutoTmuxAppliesPerMachine_P033() {
        var app = launchClean()
        removeAllManualMachines(in: app)

        addManualMachine("birch", in: app)
        addManualMachine("cedar", in: app)

        openOptions(of: "birch", in: app)
        let tmux = app.switches["tmux"].firstMatch
        scrollSheet(to: tmux, in: app)
        XCTAssertEqual(tmux.label, "Iniciar tmux automaticamente")
        XCTAssertEqual(tmux.value as? String, "0")
        let explanation = app.staticTexts["Ao conectar e ao reconectar, entra na sessão tmux “mobile” da máquina, criando-a se ainda não existir."].firstMatch
        scrollSheet(to: explanation, in: app)
        XCTAssertTrue(explanation.exists)
        scrollSheet(to: tmux, in: app, down: false)
        tmux.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(tmux.value as? String, "1")
        tapButton("save", in: app)
        XCTAssertTrue(app.textFields["login-user"].firstMatch.waitForNonExistence(timeout: 8))

        app.terminate()
        app = launchClean()

        openOptions(of: "birch", in: app)
        scrollSheet(to: tmux, in: app)
        XCTAssertEqual(tmux.value as? String, "1")
        tapButton("leave", in: app)
        XCTAssertTrue(app.textFields["login-user"].firstMatch.waitForNonExistence(timeout: 8))

        openOptions(of: "cedar", in: app)
        scrollSheet(to: tmux, in: app)
        XCTAssertEqual(tmux.value as? String, "0")
        tapButton("leave", in: app)
        XCTAssertTrue(app.textFields["login-user"].firstMatch.waitForNonExistence(timeout: 8))

        openOptions(of: "birch", in: app)
        scrollSheet(to: tmux, in: app)
        tmux.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(tmux.value as? String, "0")
        tapButton("save", in: app)
        XCTAssertTrue(app.textFields["login-user"].firstMatch.waitForNonExistence(timeout: 8))

        app.terminate()
        app = launchClean()
        openOptions(of: "birch", in: app)
        scrollSheet(to: tmux, in: app)
        XCTAssertEqual(tmux.value as? String, "0")
        tapButton("leave", in: app)
        XCTAssertTrue(app.textFields["login-user"].firstMatch.waitForNonExistence(timeout: 8))

        removeAllManualMachines(in: app)
        app.terminate()
    }

    @MainActor
    private func launchClean() -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = []
        app.launchEnvironment = [:]
        app.launch()
        let add = app.buttons["add-machine"].firstMatch
        expectation(for: NSPredicate(format: "exists == true AND isEnabled == true"), evaluatedWith: add)
        waitForExpectations(timeout: 12)
        return app
    }

    @MainActor
    private func tapButton(_ id: String, in app: XCUIApplication, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 8), "Missing button \(id)", line: line)
        button.tap()
    }

    @MainActor
    private func addManualMachine(_ entry: String, in app: XCUIApplication, line: UInt = #line) {
        tapButton("add-machine", in: app, line: line)
        let field = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8), line: line)
        field.tap()
        field.typeText(entry)
        tapButton("save", in: app, line: line)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8), "Sheet did not close after adding \(entry)", line: line)
    }

    @MainActor
    private func verifyListed(optionsName: String, expectedLabel: String, in app: XCUIApplication, line: UInt = #line) {
        let options = app.buttons["Opções de \(optionsName)"].firstMatch
        reachRow(options, in: app, line: line)
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'machine' AND label CONTAINS %@", expectedLabel)).firstMatch
        XCTAssertTrue(row.exists || row.waitForExistence(timeout: 5), "Missing row containing \(expectedLabel)", line: line)
    }

    @MainActor
    private func openOptions(of name: String, in app: XCUIApplication, line: UInt = #line) {
        let options = app.buttons["Opções de \(name)"].firstMatch
        reachRow(options, in: app, line: line)
        options.tap()
        let login = app.textFields["login-user"].firstMatch
        XCTAssertTrue(login.waitForExistence(timeout: 8), line: line)
        if app.keyboards.firstMatch.exists {
            login.typeText("\n")
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), line: line)
        }
    }

    @MainActor
    private func removeAllManualMachines(in app: XCUIApplication, line: UInt = #line) {
        let query = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Opções de '"))
        for _ in 0..<20 {
            if !query.firstMatch.exists {
                let list = app.collectionViews.firstMatch
                if list.exists { list.swipeDown(velocity: .fast) }
                if !query.firstMatch.exists { break }
            }
            let options = query.firstMatch
            reachRow(options, in: app, line: line)
            let label = options.label
            options.tap()
            let login = app.textFields["login-user"].firstMatch
            XCTAssertTrue(login.waitForExistence(timeout: 8), line: line)
            if app.keyboards.firstMatch.exists {
                login.typeText("\n")
                XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), line: line)
            }
            let remove = app.buttons["remove"].firstMatch
            scrollSheet(to: remove, in: app, line: line)
            remove.tap()
            let title = app.staticTexts["sheet-title"].firstMatch
            let confirm = app.buttons["removal-remove"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 8), line: line)
            XCTAssertTrue(confirm.waitForExistence(timeout: 8), line: line)
            var closed = false
            for _ in 0..<10 {
                if confirm.exists && confirm.isHittable { confirm.tap() }
                if title.waitForNonExistence(timeout: 1) {
                    closed = true
                    break
                }
            }
            XCTAssertTrue(closed, "Removal sheet did not close for \(label)", line: line)
            XCTAssertTrue(login.waitForNonExistence(timeout: 8), line: line)
            XCTAssertTrue(app.buttons[label].firstMatch.waitForNonExistence(timeout: 8), line: line)
        }
        XCTAssertFalse(query.firstMatch.exists, "Manual machines remained after cleanup", line: line)
    }

    @MainActor
    private func reachRow(_ element: XCUIElement, in app: XCUIApplication, line: UInt = #line) {
        let list = app.collectionViews.firstMatch
        for _ in 0..<10 where !element.exists || !element.isHittable {
            list.swipeUp(velocity: .slow)
        }
        for _ in 0..<10 where !element.exists || !element.isHittable {
            list.swipeDown(velocity: .slow)
        }
        XCTAssertTrue(element.exists && element.isHittable, "Row out of reach: \(element)", line: line)
    }

    @MainActor
    private func scrollSheet(to element: XCUIElement, in app: XCUIApplication, down: Bool = true, line: UInt = #line) {
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.54))
        let slow = XCUIGestureVelocity(rawValue: 600)
        for _ in 0..<24 where !element.exists || !element.isHittable {
            (down ? low : high).press(forDuration: 0.05, thenDragTo: down ? high : low, withVelocity: slow, thenHoldForDuration: 0.1)
        }
        if !element.exists || !element.isHittable {
            for _ in 0..<24 where !element.exists || !element.isHittable {
                (down ? high : low).press(forDuration: 0.05, thenDragTo: down ? low : high, withVelocity: slow, thenHoldForDuration: 0.1)
            }
        }
        XCTAssertTrue(element.exists && element.isHittable, "Out of reach: \(element)", line: line)
    }
}
