import XCTest

final class TerminalSelectionUITests: XCTestCase {
    @MainActor
    func testProgramReceivesReplies() {
        let app = launch(theme: "dark")
        let terminal = app.descendants(matching: .any)["session-terminal"].firstMatch
        expect("café", in: terminal)
        app.buttons["terminal-program"].tap()
        let ask = app.buttons["terminal-query"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        ask.tap()
        expect("Respostas recebidas", in: terminal)
        capture("respostas do terminal")
    }

    @MainActor
    func testSelectionMenusAndSharing() {
        for theme in ["light", "dark"] {
            for largest in [false, true] {
                let app = launch(theme: theme, largest: largest)
                let terminal = app.descendants(matching: .any)["session-terminal"].firstMatch
                expect("café", in: terminal)
                terminal.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 20, dy: 8)).press(forDuration: 0.8)
                let menu = app.buttons["Selecionar"].firstMatch
                let copy = app.buttons["Copiar"].firstMatch
                XCTAssertTrue(copy.waitForExistence(timeout: 5))
                XCTAssertTrue(copy.isHittable)
                capture("seleção \(theme) \(largest ? "acessibilidade" : "comum")")
                if !menu.isHittable { more(in: app).tap() }
                menu.tap()
                let line = app.buttons["Linha"].firstMatch
                XCTAssertTrue(line.waitForExistence(timeout: 5))
                line.tap()
                XCTAssertTrue(copy.waitForExistence(timeout: 5))
                let share = app.buttons["Compartilhar…"].firstMatch
                if !share.isHittable { more(in: app).tap() }
                XCTAssertTrue(share.waitForExistence(timeout: 5))
                share.tap()
                capture("compartilhar \(theme) \(largest ? "acessibilidade" : "comum")")
                app.terminate()
            }
        }
    }

    @MainActor
    private func launch(theme: String, largest: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-sample-terminal"]
        if largest {
            app.launchArguments += ["-terminal-narrow", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launchEnvironment = ["TAILTERM_THEME": theme]
        app.launch()
        return app
    }

    @MainActor
    private func expect(_ text: String, in terminal: XCUIElement) {
        let contains = NSPredicate(format: "value CONTAINS %@", text)
        let visible = XCTNSPredicateExpectation(predicate: contains, object: terminal)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 10), .completed)
    }

    @MainActor
    private func more(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "More", "Mais")).firstMatch
    }

    @MainActor
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
