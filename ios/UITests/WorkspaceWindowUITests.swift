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

    private func mark(_ phase: String, clip: String = "windows") throws {
        if phase == "stop" { Thread.sleep(forTimeInterval: 1) }
        try Data().write(to: FileManager.default.temporaryDirectory.appendingPathComponent("tailterm-" + clip + "-" + phase))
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
        XCTAssertTrue(front("session-terminal").exists)
        try mark("stop")
    }

    // MARK: Remover in one window, with an edit in the other

    /// There is no way to ask for a tile. A person drags the corner of a window that fills the screen, and then
    /// moves it by its bar. The corner is only touched there: from below a smaller window, the same drag opens
    /// the overview of the system. When the simulator does not follow, one window stays over the other, and the
    /// test goes on. Returns where the window of this element ended.
    @MainActor
    private func put(_ id: String, left: Bool, besides other: CGRect = .null) -> CGRect {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let screen = board.coordinate(withNormalizedOffset: .zero), size = board.frame.size
        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { screen.withOffset(CGVector(dx: x, dy: y)) }
        func place() -> CGRect {
            let found = front(id).frame, center = CGPoint(x: found.midX, y: found.midY)
            let all = app.windows.allElementsBoundByIndex.map(\.frame).filter { $0.contains(center) }
            // Exactly over the other window, both have the same frame.
            let own = all.filter { $0 != other }
            return (own.isEmpty ? all : own).min { $0.width * $0.height < $1.width * $1.height } ?? .null
        }
        var frame = place()
        // Without knowing where it is, any drag could open the overview.
        guard !frame.isNull else { return frame }
        if frame.width > size.width * 0.95 && frame.height > size.height * 0.95 {
            point(size.width - 6, size.height - 6).press(forDuration: 0.3, thenDragTo: point(size.width * 0.6, size.height * 0.8),
                                                         withVelocity: .default, thenHoldForDuration: 0.3)
            Thread.sleep(forTimeInterval: 1.5)
            frame = place()
        }
        if !frame.isNull && frame.width < size.width * 0.7 {
            let middle = left ? frame.width / 2 + 12 : size.width - frame.width / 2 - 12
            point(frame.midX, frame.minY + 10).press(forDuration: 0.2, thenDragTo: point(middle, frame.minY + 10),
                                                     withVelocity: .default, thenHoldForDuration: 0.5)
            Thread.sleep(forTimeInterval: 1.5)
            frame = place()
        }
        print("Window on the \(left ? "left" : "right"): \(NSCoder.string(for: frame)) in \(NSCoder.string(for: size))")
        return frame
    }

    /// Both windows may ask about Remover at once. This is the one nearest to where the other was just touched.
    @MainActor
    private func near(_ x: CGFloat, _ id: String, line: UInt = #line) -> XCUIElement {
        let first = front(id, line: line)
        return app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex
            .filter { $0.exists && $0.isHittable }.min { abs($0.frame.midX - x) < abs($1.frame.midX - x) } ?? first
    }

    /// Scrolls the Options that have this field, and not the other window, until Remover can be touched.
    @MainActor
    private func remover(below field: XCUIElement, line: UInt = #line) -> XCUIElement {
        let screen = XCUIApplication(bundleIdentifier: "com.apple.springboard").coordinate(withNormalizedOffset: .zero)
        let place = field.frame
        let low = screen.withOffset(CGVector(dx: place.midX, dy: place.midY + 150))
        let high = screen.withOffset(CGVector(dx: place.midX, dy: place.midY - 100))
        let all = app.buttons.matching(identifier: "remove")
        for _ in 0..<8 where !all.allElementsBoundByIndex.contains(where: { $0.exists && $0.isHittable }) {
            low.press(forDuration: 0.05, thenDragTo: high, withVelocity: .default, thenHoldForDuration: 0.1)
        }
        return front("remove", line: line)
    }

    @MainActor
    func testTheWindowWithAnEditHearsAboutTheRemoval() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-sample-machines", "-sample-removal", "-reset-sample", "-sample-windows-removal"]
        app.launchEnvironment = ["TAILTERM_THEME": "light"]
        app.launch()
        let row = "row-nas.tail1234.ts.net"
        let first = put(row, left: true)
        front(row).tap()
        let field = front("login-user")
        field.tap()
        field.typeText("piloto\n")
        remover(below: field).tap()
        XCTAssertTrue(front("removal-remove").exists)
        // The second window opens a second later, with its own list. The rows of the first are behind its sheet.
        Thread.sleep(forTimeInterval: 4)
        _ = put(row, left: false, besides: first)
        try mark("start", clip: "taken")
        shot("before-removal")
        front(row).tap()
        let open = remover(below: front("login-user")), x = open.frame.midX
        open.tap()
        // The sheet comes up, and then its button waits half a second.
        Thread.sleep(forTimeInterval: 2)
        near(x, "removal-remove").tap()
        let touched = Date()
        let gone = app.alerts.staticTexts["nas.tail1234.ts.net não está mais na lista"].firstMatch
        let close = app.alerts.buttons["Fechar"].firstMatch
        if !gone.waitForExistence(timeout: 8) || !close.isHittable {
            // One over the other. The second closes by itself, and the first is then the only one.
            Thread.sleep(forTimeInterval: 11)
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(gone.waitForExistence(timeout: 8), shown)
        // Remover left both windows, and the notice is over the Options that had the edit.
        none("removal-remove")
        count(app.textFields, "login-user", 1)
        XCTAssertTrue(gone.exists, shown)
        shot("after-removal")
        close.tap()
        XCTAssertTrue(gone.waitForNonExistence(timeout: 8))
        XCTAssertTrue(front("row-farol").exists)
        none("login-user")
        none(row)
        try mark("stop", clip: "taken")

        // The second window closes ten seconds after it removed. The first one is then alone, with its own list.
        Thread.sleep(forTimeInterval: max(0, 13 - Date().timeIntervalSince(touched)))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        XCTAssertTrue(front("row-farol").exists)
        count(app.buttons, "row-farol", 1)
        none("login-user")
        none(row)
    }

    /// In every window, and not only in the one in front.
    @MainActor
    private func count(_ kind: XCUIElementQuery, _ id: String, _ wanted: Int, line: UInt = #line) {
        let all = kind.matching(identifier: id), limit = Date().addingTimeInterval(8)
        while all.count != wanted && Date() < limit { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(all.count, wanted, "\(id). \(shown)", line: line)
    }

    @MainActor
    private func none(_ id: String, line: UInt = #line) { count(app.descendants(matching: .any), id, 0, line: line) }
}
