import UIKit
import XCTest

extension XCUIApplication {
    @MainActor
    func checkValidationAboveKeyboard(_ identifier: String) {
        let error = staticTexts[identifier].firstMatch
        let keyboard = keyboards.firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.exists)
        XCTAssertGreaterThan(error.frame.maxY, 0)
        XCTAssertLessThan(error.frame.maxY, keyboard.frame.minY)
    }
}

final class ListStateUITests: XCTestCase {
    @MainActor
    func testListStatesAndRecovery() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = .portrait

        func launch(_ flags: String...) {
            app.launchArguments = ["-sample-machines"] + flags
            app.launch()
        }
        func shot(_ name: String) {
            let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            item.name = "TTExample-" + name
            item.lifetime = .keepAlways
            add(item)
        }
        func check(_ text: String) {
            let message = app.staticTexts[text].firstMatch
            XCTAssertTrue(message.exists || message.waitForExistence(timeout: 6), "Missing state")
        }
        func tap(_ id: String) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.exists || button.waitForExistence(timeout: 6), "Missing action")
            button.tap()
        }

        for theme in ["light", "dark"] {
            app.launchEnvironment = ["TAILTERM_THEME": theme]
            let prefix = theme + "-state-"
            launch("-reset-sample", "-sample-release", "-login-off")
            check("A busca de máquinas ainda não está disponível nesta versão")
            if pad { check("Escolha uma máquina") }
            check("Você pode adicionar uma máquina pelo nome.")
            shot(prefix + "release")
            launch("-sample-loading")
            check("Buscando a lista de máquinas…")
            shot(prefix + "loading")
            launch("-sample-failure")
            check("Nenhuma máquina de consulta respondeu.")
            XCTAssertFalse(app.staticTexts["Você pode adicionar uma máquina pelo nome."].exists)
            shot(prefix + "failure")
            launch("-sample-empty")
            check("Nenhuma máquina ainda")
            shot(prefix + "empty")
            launch("-sample-offline")
            check("Nenhuma máquina online.")
            shot(prefix + "offline")
            tap("Offline (10)")
            XCTAssertTrue(app.buttons["row-azul"].waitForExistence(timeout: 5))
            launch("-sample-recent")
            XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["row-barco"].firstMatch.waitForExistence(timeout: 5))
            shot(prefix + "recent")
            launch("-sample-loading")
            check("Buscando a lista de máquinas…")
            XCTAssertTrue(app.buttons["row-barco"].firstMatch.waitForExistence(timeout: 5))
            shot(prefix + "cache-loading")
            launch("-sample-failure")
            check("A lista anterior continua aqui.")
            shot(prefix + "cache-failure")
            launch("-sample-broken")
            check("Não foi possível ler as máquinas que você adicionou")
            check("Não foi possível ler as máquinas de consulta")
            shot(prefix + "warnings")
            tap("settings")
            tap("edit-seeds")
            tap("Criar nova lista")
            tap("save")
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
            shot(prefix + "repair")
            tap("Substituir")
            check("Nenhuma máquina de consulta configurada.")
            app.terminate()
        }
    }

    @MainActor
    func testResizeWhileSearching() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = false
        let app = XCUIApplication()
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        device.orientation = .portrait
        app.launchArguments = ["-sample-machines", "-reset-sample"]
        app.launchEnvironment = ["TAILTERM_WIDTH": "834", "TAILTERM_THEME": "light"]
        app.launch()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.exists || search.waitForExistence(timeout: 8))
        let dismissArea = app.buttons["dismiss-sidebar"]
        XCTAssertTrue(dismissArea.exists)
        search.tap()
        search.typeText("zul")
        let result = app.buttons["row-azul"]
        XCTAssertTrue(result.exists || result.waitForExistence(timeout: 5))
        // Native search replaces navigation bar items while editing. Verify
        // the overlay itself and the result within it, independent of the bar.
        XCTAssertTrue(dismissArea.exists)
        XCTAssertLessThanOrEqual(result.frame.width, 280)
        XCTAssertEqual(search.value as? String, "zul")
        let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        item.name = "TTExample-search-sidebar"
        item.lifetime = .keepAlways
        add(item)
        device.orientation = .landscapeLeft
        XCTAssertTrue(result.exists || result.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "zul")
        device.orientation = .portrait
        XCTAssertTrue(result.exists || result.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "zul")
        app.launchEnvironment = ["TAILTERM_WIDTH": "320", "TAILTERM_THEME": "dark"]
        app.launch()
        XCTAssertTrue(app.buttons["row-barco"].waitForExistence(timeout: 5))
        let narrow = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        narrow.name = "TTExample-narrow-list"
        narrow.lifetime = .keepAlways
        add(narrow)
    }
}

extension ListStateUITests {
    @MainActor
    func testLargestTextAndDarkForms() {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchEnvironment = ["TAILTERM_THEME": "dark"]
        app.launchArguments = ["-sample-machines", "-reset-sample", "-large-sample"]
        app.launch()
        var save: XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'save-heading-'")).firstMatch
        }
        func shot(_ name: String) {
            if ["keys", "add", "options", "seeds"].contains(name) {
                // Focusing the field can scroll the heading off screen. Read its
                // laid-out height from the persistent toolbar in this fixture.
                XCTAssertTrue(save.exists || save.waitForExistence(timeout: 4))
                let height = Int(save.identifier.dropFirst("save-heading-".count)) ?? 0
                print("Sheet heading height=\(height)")
                XCTAssertGreaterThan(height, 40)
            }
            let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            item.name = "TTExample-large-" + name
            item.lifetime = .keepAlways
            add(item)
        }
        func tap(_ id: String) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.exists || button.waitForExistence(timeout: 6))
            button.tap()
        }
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 8))
        shot("list")
        tap("add-machine")
        XCTAssertTrue(app.textFields["manual-address"].waitForExistence(timeout: 5))
        if UIDevice.current.userInterfaceIdiom == .phone {
            // Close the first keyboard presentation with its simulator typing tip.
            tap("leave")
            tap("add-machine")
            XCTAssertTrue(app.textFields["manual-address"].waitForExistence(timeout: 5))
        }
        shot("add")
        if UIDevice.current.userInterfaceIdiom == .phone {
            app.typeText("!")
            save.tap()
            app.checkValidationAboveKeyboard("invalid-address")
            shot("invalid")
            app.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        tap("leave")
        if UIDevice.current.userInterfaceIdiom == .phone {
            // At AX5 the first row starts beneath the floating search bar.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.70))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            XCTAssertTrue(app.buttons["row-barco"].isHittable)
            XCTAssertLessThan(app.buttons["row-barco"].frame.midY, app.frame.height * 0.8)
        }
        tap("row-barco")
        XCTAssertTrue(save.exists || save.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["login-user"].waitForExistence(timeout: 5))
        shot("options")
        tap("leave")
        tap("settings")
        tap("edit-seeds")
        XCTAssertTrue(app.textFields["seed-name"].waitForExistence(timeout: 5))
        shot("seeds")
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(app.keyboards.firstMatch.exists)
            app.typeText(".")
            save.tap()
            app.checkValidationAboveKeyboard("seed-error")
            shot("seed-error")
            app.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        save.tap()
        tap("settings")
        tap("edit-keys")
        XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout: 5))
        shot("keys")
    }
}
