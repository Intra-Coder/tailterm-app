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
        launch("-sample-release", "-login-off")
        tap("machine")
        check("Esta versão ainda não consegue conferir a identidade das máquinas.")
        shot("unavailable")
        app.terminate()
    }
}
