import XCTest
import UIKit

final class MachineUITests: XCTestCase {
    @MainActor
    func testMachinePreferencesSurviveRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-sample-machines", "-reset-sample"]
        app.launchEnvironment = ["TAILTERM_THEME": "light"]
        app.launch()
        func tap(_ id: String) {
            let item = app.buttons[id].firstMatch
            XCTAssertTrue(item.exists || item.waitForExistence(timeout: 8), "Missing control \(id)")
            item.tap()
        }
        func enter(_ id: String, _ text: String) {
            let field = app.textFields[id].firstMatch
            XCTAssertTrue(field.exists || field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(text)
        }
        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            attachment.name = "TTExample-" + name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.exists || search.waitForExistence(timeout: 10))
        shot("list")
        continueAfterFailure = true
        try auditList(app)
        continueAfterFailure = false
        search.tap()
        search.typeText("zul")
        XCTAssertTrue(app.buttons["row-azul"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["row-oficina"].exists)
        shot("search")
        search.typeText("semresultado")
        XCTAssertTrue(app.buttons["Limpar a busca"].waitForExistence(timeout: 5))
        shot("no-match")
        app.terminate()
        app.launchArguments = ["-sample-machines"]
        app.launch()
        if !pad { try mark("add-start") }
        tap("add-machine")
        enter("manual-address", "!")
        tap("save")
        app.checkValidationAboveKeyboard("invalid-address")
        shot("invalid")
        let address = app.textFields["manual-address"]
        address.tap()
        address.typeText(XCUIKeyboardKey.delete.rawValue + "alfa")
        shot("add")
        tap("save")
        XCTAssertTrue(app.buttons["row-alfa"].waitForExistence(timeout: 5))
        if !pad { try mark("add-stop") }
        tap("row-alfa")
        enter("login-user", "piloto")
        tap("leave")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        shot("discard")
        tap("Descartar")
        tap("row-alfa")
        XCTAssertNotEqual(app.textFields["login-user"].value as? String, "piloto")
        enter("login-user", "piloto")
        let login = app.textFields["login-user"]
        XCTAssertEqual(login.value as? String, "piloto")
        login.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let tmux = app.switches["tmux"].firstMatch
        tmux.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(tmux.value as? String, "1")
        XCTAssertEqual(login.value as? String, "piloto")
        shot("options")
        tap("save")
        tap("settings")
        tap("edit-seeds")
        // Only the end is wrong, so that taking it out is enough.
        enter("seed-name", "farol_")
        tap("save")
        app.checkValidationAboveKeyboard("seed-error")
        shot("seed-error")
        app.textFields["seed-name"].typeText(XCUIKeyboardKey.delete.rawValue)
        shot("seeds")
        if pad { try mark("seeds-start") }
        tap("save")
        if pad { try mark("seeds-stop") }
        tap("settings")
        tap("edit-keys")
        let first = app.buttons["move-Escape"]
        let second = app.buttons["move-Paste"]
        XCTAssertTrue(first.exists || first.waitForExistence(timeout: 5))
        if pad { try mark("keys-start") }
        first.tap()
        tap("Mover para baixo")
        XCTAssertLessThan(second.frame.midY, first.frame.midY)
        shot("keys")
        tap("save")
        if pad { try mark("keys-stop") }
        app.terminate()
        app.launch()
        tap("row-alfa")
        XCTAssertTrue(app.textFields["login-user"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["login-user"].value as? String, "piloto")
        XCTAssertEqual(app.switches["tmux"].firstMatch.value as? String, "1")
        tap("leave")
        tap("settings")
        tap("edit-seeds")
        XCTAssertTrue(app.staticTexts["2. farol"].waitForExistence(timeout: 5))
        tap("save")
        tap("settings")
        tap("edit-keys")
        XCTAssertTrue(first.exists || first.waitForExistence(timeout: 5))
        XCTAssertLessThan(second.frame.midY, first.frame.midY)
    }

    private func mark(_ phase: String) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tailterm-" + phase)
        if phase.hasSuffix("-stop") { Thread.sleep(forTimeInterval: 1) }
        try Data().write(to: file)
        if phase.hasSuffix("-start") { Thread.sleep(forTimeInterval: 2) }
    }
}
