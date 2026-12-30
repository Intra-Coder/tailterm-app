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

        // The registrations are unreadable too, so adding would only fail.
        launch("-reset-sample", "-sample-broken")
        check("Elas não foram apagadas.")
        XCTAssertTrue(app.buttons["Tentar de novo"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["replace-manual"].exists)
        XCTAssertFalse(app.staticTexts["Se não voltarem, adicione-as de novo."].exists)
        shot("registry")

        launch("-reset-sample", "-sample-broken-names")
        check("Se não voltarem, adicione-as de novo.")
        shot("names")
        tap("replace-manual")
        let field = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        // The first of the list: rows below the screen do not exist yet.
        field.typeText("alfa")
        tap("save")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        tap("Substituir")
        XCTAssertTrue(field.waitForNonExistence(timeout: 8), "The sheet stayed open: saving failed")
        XCTAssertTrue(app.buttons["row-alfa"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Elas não foram apagadas."].exists)

        // What Release says when a Machine is tapped.
        launch("-sample-release")
        tap("machine")
        check("Esta versão ainda não consegue conferir a identidade das máquinas.")
        shot("unavailable")
        app.terminate()
    }
}
