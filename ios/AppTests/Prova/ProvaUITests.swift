import XCTest

final class ProvaUITests: XCTestCase {
    @MainActor
    func testManualMachineSurvivesRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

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
        XCTAssertTrue(machine.waitForExistence(timeout: 10))
    }
}
