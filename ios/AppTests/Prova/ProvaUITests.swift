import XCTest

final class ProvaUITests: XCTestCase {
    @MainActor
    private func refuseSearch(_ app: XCUIApplication) {
        let decline = app.buttons["seed-refuse"].firstMatch
        XCTAssertTrue(decline.waitForExistence(timeout: 20))
        decline.tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 8))
    }

    /// A new install asks nothing until the person writes down the Seeds.
    @MainActor
    private func configureSeeds(_ names: [String], in app: XCUIApplication) {
        let configure = app.buttons["configure-seeds"].firstMatch
        XCTAssertTrue(configure.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["seed-trust"].exists)
        configure.tap()
        XCTAssertTrue(app.textFields["seed-name"].firstMatch.waitForExistence(timeout: 8))
        // The sheet opens with the focus on the name.
        for name in names { app.typeText(name + "\n") }
        let user = app.textFields["seed-login"].firstMatch
        for _ in 0..<4 where !user.exists || !user.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)),
                withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        user.tap()
        user.typeText("alex\n")
        app.buttons["save"].firstMatch.tap()
    }

    @MainActor
    func testManualMachineSurvivesRelaunch() {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["PROVA_DISPOSABLE"] == "1" else {
            return XCTFail("Prova requires the disposable CI runner")
        }
        let app = XCUIApplication()
        app.launch()
        configureSeeds(["acorn", "pine"], in: app)
        refuseSearch(app)

        // The product has no sample flags. Pulling must still request a fresh decision.
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        let top = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        top.press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        let title = app.staticTexts["sheet-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        XCTAssertEqual(title.label, "Confirmar a identidade de pine")
        refuseSearch(app)

        let add = app.buttons["add-machine"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: add)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        XCTAssertFalse(app.buttons["machine"].firstMatch.exists)
        XCTAssertFalse(app.buttons["machine-1"].exists)

        add.tap()
        let address = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("alfa")
        app.buttons["save"].firstMatch.tap()

        let manual = NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "machine", " alfa,")
        let machine = app.buttons.matching(manual).firstMatch
        XCTAssertTrue(machine.waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        refuseSearch(app)
        XCTAssertTrue(machine.waitForExistence(timeout: 10))
    }

    @MainActor
    func testSearchAndTerminal_P013() {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["PROVA_DISPOSABLE"] == "1" else {
            return XCTFail("Prova requires the disposable CI runner")
        }
        let app = XCUIApplication()
        app.launch()
        configureSeeds(["acorn"], in: app)
        let title = app.staticTexts["sheet-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        XCTAssertEqual(title.label, "Confirmar a identidade de acorn")
        let fingerprint = app.descendants(matching: .any)["fingerprint"].firstMatch
        XCTAssertTrue(fingerprint.waitForExistence(timeout: 5))
        XCTAssertFalse((fingerprint.value as? String ?? "").isEmpty)
        let trust = app.buttons["seed-trust"].firstMatch
        XCTAssertTrue(app.buttons["seed-refuse"].firstMatch.isHittable)
        XCTAssertTrue(trust.isHittable)
        XCTAssertEqual(trust.label, "Confiar e buscar a lista")
        trust.tap()
        func row(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "machine", " " + name + ",")).firstMatch
        }
        XCTAssertTrue(row("birch").waitForExistence(timeout: 15))
        let machine = row("acorn")
        XCTAssertTrue(machine.waitForExistence(timeout: 5))
        machine.tap()
        let terminal = app.descendants(matching: .any)["session-terminal"].firstMatch
        func expect(_ output: String) {
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", output), object: terminal)
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 15), .completed)
        }
        expect("demo:~$")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        app.typeText("ola\n")
        expect("Olá do servidor de teste.")
    }
}
