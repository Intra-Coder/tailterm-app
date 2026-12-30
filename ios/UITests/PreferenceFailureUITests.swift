import UIKit
import XCTest

final class PreferenceFailureUITests: XCTestCase {
    @MainActor
    func testRejectedOptionsKeepTheDraft() {
        continueAfterFailure = false
        let app = launch("-sample-rejected-save")
        XCTAssertTrue(app.buttons["row-barco"].waitForExistence(timeout: 8))
        app.buttons["row-barco"].tap()
        let field = app.textFields["login-user"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("piloto\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        app.buttons["save"].tap()
        let warning = app.staticTexts["Não foi possível salvar as opções. Tente novamente."]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "piloto")
        shot("rejected", of: app)
        app.buttons["leave"].tap()
        app.buttons["Descartar"].tap()
        app.buttons["row-barco"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertNotEqual(field.value as? String, "piloto")
    }

    @MainActor
    func testSeedRepairConflictKeepsDraftOrOpensCurrentList() {
        continueAfterFailure = false
        let app = launch("-sample-broken", "-sample-repair-race")
        XCTAssertTrue(app.staticTexts["Não foi possível ler as máquinas de consulta"].waitForExistence(timeout: 8))
        app.buttons["settings"].tap()
        app.buttons["edit-seeds"].tap()
        app.buttons["Criar nova lista"].tap()
        let field = app.textFields["seed-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("farol")
        for choice in ["Continuar editando", "Abrir lista atual"] {
            app.buttons["save"].tap()
            app.buttons["Substituir"].tap()
            let alert = app.alerts.firstMatch
            XCTAssertTrue(alert.staticTexts["A lista mudou enquanto você editava"].waitForExistence(timeout: 5))
            XCTAssertTrue(alert.staticTexts["Nada foi substituído."].exists)
            if choice == "Continuar editando" { shot("conflict", of: app) }
            alert.buttons[choice].tap()
            if choice == "Continuar editando" {
                XCTAssertEqual(field.value as? String, "farol")
            }
        }
        XCTAssertTrue(app.staticTexts["1. brisa"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(field.value as? String, "farol")
        shot("current", of: app)
        app.terminate()
        checkOptionsAndKeysAfterConflict()
    }

    /// A name made of digits needs the rest, and one that was already saved says why it does not answer.
    @MainActor
    func testANameOfDigitsNeedsTheRest() {
        continueAfterFailure = false
        let text = "Um nome só de números não funciona sozinho. Use o nome completo, como 123.exemplo.ts.net."
        for large in [false, true] {
            let app = large ? launch("-sample-digits", "-large-sample") : launch("-sample-digits")
            XCTAssertTrue(app.buttons["settings"].waitForExistence(timeout: 8))
            app.buttons["settings"].tap()
            app.buttons["edit-seeds"].tap()
            let field = app.textFields["seed-name"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertEqual(field.label, "Nome na tailnet")
            let silent = app.staticTexts["silent-seed"].firstMatch
            app.scrollSheet(to: silent)
            XCTAssertEqual(silent.label, "Não pode ser consultada. Remova e adicione com o nome completo.")
            shot(large ? "large-digits-saved" : "digits-saved", of: app)
            app.scrollSheet(to: field, down: false)
            field.tap()
            field.typeText("123")
            XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 5))
            shot(large ? "large-digits" : "digits", of: app)
            app.terminate()
        }
        let app = launch()
        XCTAssertTrue(app.buttons["add-machine"].waitForExistence(timeout: 8))
        app.buttons["add-machine"].tap()
        let field = app.textFields["manual-address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("123\n")
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 5))
    }

    /// Removed in another window. The first alert, and the reading that it offers, find out that it left.
    @MainActor
    func testOptionsOfAMachineThatLeftSaveNothing() {
        continueAfterFailure = false
        for first in [false, true] {
            let app = launch("-sample-removal", first ? "-sample-removed-later" : "-sample-removed-race")
            let row = app.buttons["row-nas.tail1234.ts.net"].firstMatch
            for _ in 0..<14 where !row.exists || !row.isHittable { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
            row.tap()
            let field = app.textFields["login-user"]
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            field.tap()
            field.typeText("piloto\n")
            app.buttons["save"].tap()
            if first {
                // Long enough for the other window, with this alert open.
                RunLoop.current.run(until: Date().addingTimeInterval(2))
                openCurrent(in: app, "As opções mudaram enquanto você editava", text: "Suas alterações não foram salvas.", "Abrir opções atuais")
            }
            let gone = app.alerts.staticTexts["nas.tail1234.ts.net não está mais na lista"]
            XCTAssertTrue(gone.waitForExistence(timeout: 8))
            XCTAssertEqual(app.alerts.firstMatch.buttons.count, 1)
            shot(first ? "removed-later" : "removed", of: app)
            app.alerts.firstMatch.buttons["Fechar"].tap()
            XCTAssertTrue(field.waitForNonExistence(timeout: 8))
            XCTAssertTrue(row.waitForNonExistence(timeout: 8))
            app.terminate()
        }
    }

    @MainActor
    private func checkOptionsAndKeysAfterConflict() {
        let app = launch("-sample-repair-race")
        XCTAssertTrue(app.buttons["row-barco"].waitForExistence(timeout: 8))
        app.buttons["row-barco"].tap()
        XCTAssertTrue(app.buttons["Criar novas opções"].waitForExistence(timeout: 5))
        app.buttons["Criar novas opções"].tap()
        let login = app.textFields["login-user"]
        XCTAssertTrue(login.waitForExistence(timeout: 5))
        login.tap()
        login.typeText("piloto")
        app.buttons["save"].tap()
        app.buttons["Substituir"].tap()
        // Options are not a list.
        openCurrent(in: app, "As opções mudaram enquanto você editava", text: "Suas alterações não foram salvas.", "Abrir opções atuais")
        XCTAssertTrue(login.waitForExistence(timeout: 5))
        XCTAssertEqual(login.value as? String, "marujo")
        app.buttons["leave"].tap()
        app.buttons["settings"].tap()
        app.buttons["edit-keys"].tap()
        let first = app.buttons["move-Escape"]
        let second = app.buttons["move-Paste"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.tap()
        app.buttons["Mover para baixo"].tap()
        XCTAssertLessThan(second.frame.midY, first.frame.midY)
        app.buttons["save"].tap()
        openCurrent(in: app, "A lista mudou enquanto você editava", text: "Nada foi substituído.", "Abrir lista atual")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertLessThan(first.frame.midY, second.frame.midY)
        XCTAssertEqual(app.switches["Mostrar com teclado físico"].firstMatch.value as? String, "1")
    }

    @MainActor
    private func openCurrent(in app: XCUIApplication, _ title: String, text: String, _ button: String) {
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts[title].waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts[text].exists)
        alert.buttons[button].tap()
    }

    @MainActor
    private func shot(_ name: String, of app: XCUIApplication) {
        let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        item.name = "TTExample-preference-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    @MainActor
    private func launch(_ flags: String...) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-sample-machines", "-reset-sample"] + flags
        app.launch()
        return app
    }
}

private extension XCUIApplication {
    /// Scrolls the sheet in front until the element can be touched. A swipe starts on the keyboard of
    /// the small iPhone and moves nothing, so this drags only the part above it. Each file has its own:
    /// a shared one would make every draft run all the interface tests.
    @MainActor
    func scrollSheet(to element: XCUIElement, down: Bool = true, line: UInt = #line) {
        let high = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        let low = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let slow = XCUIGestureVelocity(rawValue: 600)
        for _ in 0..<30 where !element.exists || !element.isHittable {
            (down ? low : high).press(forDuration: 0.05, thenDragTo: down ? high : low, withVelocity: slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(element.exists && element.isHittable, "Out of reach: \(element)", line: line)
    }
}
