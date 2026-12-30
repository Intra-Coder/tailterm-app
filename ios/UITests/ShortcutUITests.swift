import XCTest

/// The shortcut on the icon, tapped on the home screen. It uses the storage of the product, with a
/// Machine added by hand.
final class ShortcutUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()
    @MainActor private lazy var home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    /// The name under the icon.
    @MainActor private var label = ""

    override func tearDown() async throws {
        let failed = (testRun?.totalFailureCount ?? 0) > 0
        await MainActor.run {
            // The log is all that is left of a failure on the Mac.
            if failed {
                print(XCUIApplication().debugDescription)
                print(XCUIApplication(bundleIdentifier: "com.apple.springboard").debugDescription)
            }
        }
    }

    /// Adds the Machine when it is not there, and opens it once, which makes it a recent one.
    @MainActor
    private func prepare() {
        continueAfterFailure = false
        app.launch()
        label = app.label
        let add = app.buttons["add-machine"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: add)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        let manual = NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "machine", " alfa,")
        let machine = app.buttons.matching(manual).firstMatch
        if !machine.waitForExistence(timeout: 5) {
            add.tap()
            let address = app.textFields["manual-address"].firstMatch
            XCTAssertTrue(address.waitForExistence(timeout: 5))
            address.tap()
            address.typeText("alfa")
            app.buttons["save"].firstMatch.tap()
            XCTAssertTrue(machine.waitForExistence(timeout: 10))
        }
        machine.tap()
        assertThePageOfTheMachine()
        // Starts again from the list.
        app.terminate()
        app.launch()
        XCTAssertTrue(machine.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["connection-title"].exists)
    }

    @MainActor
    private func assertThePageOfTheMachine(line: UInt = #line) {
        let title = app.staticTexts["connection-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15), line: line)
        XCTAssertEqual(title.label, "Entrar em alfa ainda não está disponível", line: line)
    }

    /// From the home screen: holds the icon and taps the shortcut.
    @MainActor
    private func tapShortcut(line: UInt = #line) {
        let icon = home.icons[label].firstMatch
        XCTAssertTrue(icon.waitForExistence(timeout: 10), line: line)
        for _ in 0..<5 where !icon.isHittable { home.swipeLeft() }
        icon.press(forDuration: 1.5)
        let entry = home.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Abrir sessão em alfa")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10), line: line)
        entry.tap()
    }

    @MainActor
    func testAShortcutStartsTheAppOnTheMachine() {
        prepare()
        XCUIDevice.shared.press(.home)
        app.terminate()
        tapShortcut()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        assertThePageOfTheMachine()
    }

    @MainActor
    func testAShortcutTakesTheRunningAppToTheMachine() {
        prepare()
        XCUIDevice.shared.press(.home)
        tapShortcut()
        assertThePageOfTheMachine()
    }

    /// The notice is in the sheet that covers, and Fechar takes only the notice away.
    @MainActor
    func testAShortcutWaitsForSettingsToClose() {
        prepare()
        app.buttons["settings"].firstMatch.tap()
        let settings = app.buttons["edit-seeds"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        tapShortcut()
        let notice = app.staticTexts["shortcut-notice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertEqual(notice.label, "A sessão em alfa abre quando você fechar esta tela.")
        XCTAssertTrue(settings.isHittable)
        XCTAssertFalse(app.staticTexts["connection-title"].exists)
        shot("settings")
        app.buttons["shortcut-notice-close"].firstMatch.tap()
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
        XCTAssertTrue(settings.exists)
        app.navigationBars["Ajustes"].buttons["Fechar"].tap()
        assertThePageOfTheMachine()
    }

    /// With the keyboard up, the notice stays above it and Salvar stays in sight.
    @MainActor
    func testTheNoticeStaysAboveTheKeyboardOfAdding() {
        prepare()
        app.buttons["add-machine"].firstMatch.tap()
        let address = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        XCUIDevice.shared.press(.home)
        tapShortcut()
        let notice = app.staticTexts["shortcut-notice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Without a keyboard on the screen there is nothing to stay above")
        XCTAssertLessThanOrEqual(notice.frame.maxY, keyboard.frame.minY)
        XCTAssertTrue(app.buttons["save"].firstMatch.isHittable)
        shot("adding")
    }

    @MainActor
    private func shot(_ name: String) {
        let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        item.name = "shortcut-" + name
        item.lifetime = .keepAlways
        add(item)
    }
}
