import UIKit
import XCTest

/// Two real windows of the app on the iPad. The app opens the second and closes the first by itself,
/// because XCTest can do neither. It runs after all the others: the window it leaves is another one.
final class WorkspaceWindowUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()

    /// Both windows have the same elements. Only those of the window in front can be tapped.
    @MainActor
    private func front(_ id: String, timeout: TimeInterval = 12, line: UInt = #line) -> XCUIElement {
        let all = app.descendants(matching: .any).matching(identifier: id)
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let found = all.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return found }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < deadline
        XCTFail("Nothing in front with \(id). \(shown)", line: line)
        return all.firstMatch
    }

    @MainActor
    private func expect(_ title: String, line: UInt = #line) {
        let text = app.staticTexts.matching(identifier: "connection-title").matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 12), "Missing: \(title). \(shown)", line: line)
    }

    /// What a failure found instead. All of it is sample data.
    @MainActor
    private var shown: String {
        "State \(app.state.rawValue): " + app.staticTexts.allElementsBoundByIndex.prefix(12).map { $0.label }.joined(separator: " | ")
    }

    /// The whole screen of the disposable simulator: both windows may show.
    @MainActor
    private func shot(_ name: String) {
        let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        item.name = "TTExample-connection-windows-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    private func mark(_ phase: String) throws {
        if phase == "stop" { Thread.sleep(forTimeInterval: 1) }
        try Data().write(to: FileManager.default.temporaryDirectory.appendingPathComponent("tailterm-windows-" + phase))
        if phase == "start" { Thread.sleep(forTimeInterval: 2) }
    }

    @MainActor
    func testTheQuestionIsShownAndPassesOn() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        continueAfterFailure = false
        XCTAssertFalse(TestSignal.ports.isEmpty, "Run ios/Scripts/check.sh")
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-sample-connections", "-reset-sample", "-sample-windows"]
        app.launchEnvironment = ["TAILTERM_THEME": "light", "TAILTERM_TEST_PORTS": TestSignal.ports]
        app.launch()
        front("row-aurora").tap()
        XCTAssertTrue(front("identity-trust").exists)

        // The second window opens a second later, in front, with its own list.
        Thread.sleep(forTimeInterval: 5)
        front("row-aurora", timeout: 20).tap()
        expect("Responda na outra janela")
        XCTAssertEqual(front("connection-text").label,
                       "Diga lá se você confia em aurora. A resposta vale para esta janela também.")
        // Cancelling here answers nothing there: the question still waits when this window asks again.
        front("connection-cancel").tap()
        front("row-aurora").tap()
        expect("Responda na outra janela")
        try mark("start")
        shot("waiting")

        front("connection-show").tap()
        XCTAssertTrue(front("identity-trust").exists)
        shot("shown")
        // That window closes by itself. The one that waited gets the question, and nobody refused.
        XCTAssertTrue(app.buttons["connection-show"].waitForNonExistence(timeout: 15))
        // Closing the front window leaves the Home Screen there. The app opens on the only window left.
        Thread.sleep(forTimeInterval: 1)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        let trust = front("identity-trust")
        shot("passed")
        trust.tap()
        expect("Conectado a aurora")
        try mark("stop")
    }
}
