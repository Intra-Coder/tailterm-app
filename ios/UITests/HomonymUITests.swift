import UIKit
import XCTest

/// Machines with the same short name. Every name and address is invented.
final class HomonymUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()
    @MainActor private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private let one = "nas.tail1234.ts.net", two = "nas.tail5678.ts.net"

    @MainActor
    private func launch(_ flags: [String] = [], sample: String = "-sample-machines", theme: String = "light",
                        width: Int? = nil, reset: Bool = true) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = [sample] + (reset ? ["-reset-sample"] : []) + flags
        app.launchEnvironment = ["TAILTERM_THEME": theme]
        app.launchEnvironment["TAILTERM_WIDTH"] = width.map(String.init)
        if sample == "-sample-connections" {
            XCTAssertFalse(TestSignal.ports.isEmpty, "Run ios/Scripts/check.sh")
            app.launchEnvironment["TAILTERM_TEST_PORTS"] = TestSignal.ports
        }
        app.launch()
    }

    @MainActor
    private func button(_ id: String, line: UInt = #line) -> XCUIElement {
        let found = app.buttons[id].firstMatch
        XCTAssertTrue(found.exists || found.waitForExistence(timeout: 8), "Missing \(id)", line: line)
        return found
    }

    /// Rows below the screen do not exist yet, and the search bar floats over the last ones.
    @MainActor
    private func reach(_ id: String, line: UInt = #line) -> XCUIElement {
        let row = app.buttons[id].firstMatch
        for _ in 0..<14 where !row.exists || row.frame.midY > app.frame.height * 0.75 {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        return button(id, line: line)
    }

    @MainActor
    private func text(_ label: String, line: UInt = #line) {
        let found = app.staticTexts[label].firstMatch
        XCTAssertTrue(found.exists || found.waitForExistence(timeout: 8), "Missing: \(label)", line: line)
    }

    @MainActor
    private func shot(_ name: String) {
        let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        item.name = "TTExample-homonym-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    /// Nothing is wider than its column, which is what a scroll to the side would need.
    @MainActor
    private func fits(_ element: XCUIElement, line: UInt = #line) {
        // A sheet has its own column over the one of the list.
        let holds = NSPredicate(format: "identifier == %@", element.identifier)
        let column = app.collectionViews.containing(holds).firstMatch.frame.insetBy(dx: -1, dy: 0)
        XCTAssertGreaterThanOrEqual(element.frame.minX, column.minX, line: line)
        XCTAssertLessThanOrEqual(element.frame.maxX, column.maxX, line: line)
    }

    /// Scrolled to the middle, no title stays over the rows that pass below it.
    @MainActor
    private func apart(line: UInt = #line) {
        let title = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Todas as máquinas'")).firstMatch
        guard title.exists else { return }
        let place = title.frame
        for row in app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'row-'")).allElementsBoundByIndex {
            XCTAssertFalse(row.frame.intersects(place), "The title is over \(row.identifier.prefix(20))", line: line)
        }
    }

    @MainActor
    func testRowsAndOptionsTellThemApart() {
        launch(["-sample-homonyms"])
        XCTAssertTrue(button("row-farol").label.contains("100.64.0.4"))
        XCTAssertEqual(reach("row-" + one).label, "nas, \(one), online, entra como demo")
        XCTAssertTrue(app.buttons["Opções de nas, \(one)"].exists)
        apart()
        shot("list")
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("nas")
        _ = reach("row-" + one)
        shot("search")
        _ = reach("row-" + two)
        search.tap()
        search.typeText(".tail5678")
        XCTAssertTrue(app.buttons["row-" + one].waitForNonExistence(timeout: 5))
        XCTAssertEqual(button("row-" + two).label, "nas, \(two), offline, entra como demo")
        button("row-" + two).tap()
        text("Opções de nas")
        let name = button("machine-identity")
        XCTAssertEqual(name.label, two)
        XCTAssertGreaterThan(name.frame.minY, app.staticTexts["Opções de nas"].firstMatch.frame.minY)
        XCTAssertLessThan(name.frame.minY, app.textFields["login-user"].firstMatch.frame.minY)
        // The address left the row and stays here.
        XCTAssertTrue(app.buttons["100.64.0.2"].exists)
        shot("options")
    }

    /// 253 letters in 320 points, at the largest size and at the normal one.
    @MainActor
    func testTheLongestNameFits() {
        for flags in [["-sample-homonyms", "-large-sample"], ["-sample-homonyms"]] {
            launch(flags, theme: flags.count > 1 ? "dark" : "light", width: pad ? 320 : nil)
            XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 8))
            let long = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'row-nas.abc'")).firstMatch
            for _ in 0..<14 where !long.exists { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
            XCTAssertTrue(long.exists)
            fits(long)
            // One line would be about 20 points. This name needs many.
            XCTAssertGreaterThan(long.frame.height, 100)
            apart()
            shot(flags.count > 1 ? "large-list" : "narrow-list")
            long.tap()
            let name = button("machine-identity")
            XCTAssertEqual(name.label.count, 253)
            fits(name)
            XCTAssertGreaterThan(name.frame.height, 60)
            shot(flags.count > 1 ? "large-options" : "narrow-options")
            app.terminate()
        }
    }

    @MainActor
    func testRowsThatDoNotConnectSayWhy() {
        for large in [false, true] {
            launch(["-sample-invalid"] + (large ? ["-sample-nameless", "-large-sample"] : []), width: large && pad ? 320 : nil)
            XCTAssertTrue(app.buttons["row-farol"].firstMatch.waitForExistence(timeout: 8))
            let rows = app.descendants(matching: .any).matching(identifier: "unavailable")
            let note = app.staticTexts["nameless"].firstMatch
            for _ in 0..<8 where !note.exists { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
            XCTAssertEqual(note.label, large ? "2 máquinas sem nome válido não aparecem." : "1 máquina sem nome válido não aparece.")
            if !large {
                XCTAssertEqual(rows.allElementsBoundByIndex.map(\.label), [
                    "casa_nova, indisponível, Nome inválido na rede. Corrija no Tailscale e atualize a lista.",
                    "porto, indisponível, A consulta informou esta máquina mais de uma vez. Atualize a lista.",
                ])
                XCTAssertGreaterThan(rows.firstMatch.frame.minY, app.buttons["row-farol"].firstMatch.frame.maxY - 1)
                rows.firstMatch.tap()
                XCTAssertFalse(app.buttons["leave"].waitForExistence(timeout: 1))
            }
            fits(note)
            shot(large ? "large-unavailable" : "unavailable")
            app.terminate()
        }
    }

    /// HM12. One homonym, then two, and the answers that write nothing.
    @MainActor
    func testAddingARepeatedShortNameAsksFirst() {
        for large in [false, true] {
            launch(["-sample-homonyms"] + (large ? ["-large-sample"] : []), width: large && pad ? 320 : nil)
            button("add-machine").tap()
            let field = app.textFields["manual-address"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            field.tap()
            field.typeText("farol\n")
            let title = app.staticTexts["homonyms"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 8))
            XCTAssertEqual(title.label, "Já existe uma máquina chamada farol")
            text("farol.tail1234.ts.net")
            XCTAssertTrue(button("use-listed").isEnabled)
            shot(large ? "large-add-one" : "add-one")
            // Editing takes the question away and keeps the text.
            // The field is below the question.
            app.scrollSheet(to: field)
            field.tap()
            field.typeText(XCUIKeyboardKey.delete.rawValue)
            XCTAssertTrue(title.waitForNonExistence(timeout: 5))
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "nas\n")
            XCTAssertTrue(title.waitForExistence(timeout: 8))
            let listed = app.buttons["use-listed"].firstMatch
            app.scrollSheet(to: listed)
            XCTAssertFalse(listed.isEnabled)
            let choice = app.buttons["homonym-" + two].firstMatch
            app.scrollSheet(to: choice, down: false)
            fits(choice)
            choice.tap()
            XCTAssertTrue(choice.isSelected)
            app.scrollSheet(to: listed)
            XCTAssertTrue(listed.isEnabled)
            shot(large ? "large-add-two" : "add-two")
            button("use-listed").tap()
            // The chosen one is Offline: its group opens and the row is in sight.
            XCTAssertTrue(app.buttons["row-" + two].firstMatch.waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["row-nas"].exists)
            app.terminate()
        }
    }

    /// HM12, with the address that a search reported for a row.
    @MainActor
    func testAddingAnAddressOfTheListAsksFirst() {
        for large in [false, true] {
            launch(["-sample-homonyms"] + (large ? ["-large-sample"] : []), width: large && pad ? 320 : nil)
            button("add-machine").tap()
            let field = app.textFields["manual-address"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            field.tap()
            field.typeText("100.64.0.4\n")
            let title = app.staticTexts["homonyms"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 8))
            XCTAssertEqual(title.label, "Já existe uma máquina com o endereço 100.64.0.4")
            text("farol.tail1234.ts.net")
            shot(large ? "large-add-address" : "add-address")
            // In the sheet, which is over the list.
            let anyway = app.buttons["add-anyway"].firstMatch
            app.scrollSheet(to: anyway)
            button("add-anyway").tap()
            XCTAssertTrue(title.waitForNonExistence(timeout: 8))
            _ = reach("row-100.64.0.4")
            app.terminate()
        }
    }

    @MainActor
    func testIdentityShowsTheWholeName() {
        for large in [false, true] {
            launch(large ? ["-large-sample"] : [], sample: "-sample-connections")
            button("row-aurora").tap()
            let title = app.staticTexts["sheet-title"].firstMatch, name = app.staticTexts["machine-identity"].firstMatch
            guard name.waitForExistence(timeout: 12) else {
                let screen = ["connection-title", "connection-text"].compactMap { id in
                    let text = app.staticTexts[id].firstMatch
                    return text.exists ? text.label : nil
                }
                XCTFail("Missing identity question. \(screen)")
                return
            }
            XCTAssertEqual(title.label, "Confirmar a identidade de aurora")
            XCTAssertEqual(name.label, "aurora.exemplo.ts.net")
            text("A identidade de aurora não está salva neste aparelho. A impressão digital deve ser igual à que a própria máquina mostra.")
            XCTAssertGreaterThanOrEqual(name.frame.minY, title.frame.maxY)
            XCTAssertLessThan(name.frame.maxY, button("identity-refuse").frame.minY)
            if !large { XCTAssertLessThan(name.frame.maxY, app.staticTexts["fingerprint"].firstMatch.frame.minY) }
            shot(large ? "large-identity" : "identity")
            button("identity-refuse").tap()
            app.terminate()
        }
    }
}

private extension XCUIApplication {
    /// Scrolls the sheet in front until the element can be touched. A swipe starts on the keyboard of
    /// the small iPhone and moves nothing, so this drags only the part above it. Each file has its own:
    /// a shared one would make every draft run all the interface tests.
    @MainActor
    func scrollSheet(to element: XCUIElement, down: Bool = true, line: UInt = #line) {
        let high = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        let low = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let slow = XCUIGestureVelocity(rawValue: 600)
        for _ in 0..<30 where !element.exists || !element.isHittable {
            (down ? low : high).press(forDuration: 0.05, thenDragTo: down ? high : low, withVelocity: slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(element.exists && element.isHittable, "Out of reach: \(element)", line: line)
    }
}
