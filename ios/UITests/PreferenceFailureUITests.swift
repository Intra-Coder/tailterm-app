import UIKit
import XCTest

final class PreferenceFailureUITests: XCTestCase {
    @MainActor
    func testRejectedOptionsKeepTheDraft() {
        continueAfterFailure = false
        let app = launch("-sample-rejected-key")
        XCTAssertTrue(app.buttons["row-bad_name"].waitForExistence(timeout: 8))
        app.buttons["row-bad_name"].tap()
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
        app.buttons["row-bad_name"].tap()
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
        openCurrentList(in: app)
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
        openCurrentList(in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertLessThan(first.frame.midY, second.frame.midY)
        XCTAssertEqual(app.switches["Mostrar com teclado físico"].firstMatch.value as? String, "1")
    }

    @MainActor
    private func openCurrentList(in app: XCUIApplication) {
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts["A lista mudou enquanto você editava"].waitForExistence(timeout: 5))
        alert.buttons["Abrir lista atual"].tap()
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
