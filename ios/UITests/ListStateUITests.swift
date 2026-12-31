import UIKit
import XCTest

extension XCUIApplication {
    @MainActor
    func checkValidationAboveKeyboard(_ identifier: String) {
        let error = staticTexts[identifier].firstMatch
        let keyboard = keyboards.firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.exists)
        XCTAssertGreaterThan(error.frame.maxY, 0)
        XCTAssertLessThan(error.frame.maxY, keyboard.frame.minY)
    }
}

final class ListStateUITests: XCTestCase {
    @MainActor
    func testListStatesAndRecovery() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = .portrait

        func launch(_ flags: String...) {
            app.launchArguments = ["-sample-machines"] + flags
            app.launch()
        }
        func shot(_ name: String) {
            let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            item.name = "TTExample-" + name
            item.lifetime = .keepAlways
            add(item)
        }
        func check(_ text: String) {
            let message = app.staticTexts[text].firstMatch
            XCTAssertTrue(message.exists || message.waitForExistence(timeout: 6), "Missing state")
        }
        func tap(_ id: String) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.exists || button.waitForExistence(timeout: 6), "Missing action")
            button.tap()
        }

        for theme in ["light", "dark"] {
            app.launchEnvironment = ["TAILTERM_THEME": theme]
            let prefix = theme + "-state-"
            launch("-reset-sample", "-sample-release", "-login-off")
            check("A busca de máquinas ainda não está disponível nesta versão")
            if pad { check("Escolha uma máquina") }
            check("Você pode adicionar uma máquina pelo nome.")
            shot(prefix + "release")
            launch("-sample-loading")
            check("Buscando a lista de máquinas…")
            shot(prefix + "loading")
            launch("-sample-failure")
            check("Nenhuma máquina de consulta respondeu.")
            XCTAssertFalse(app.staticTexts["Você pode adicionar uma máquina pelo nome."].exists)
            shot(prefix + "failure")
            launch("-sample-empty")
            check("Nenhuma máquina ainda")
            shot(prefix + "empty")
            launch("-sample-offline")
            check("Nenhuma máquina online.")
            shot(prefix + "offline")
            tap("Offline (10)")
            XCTAssertTrue(app.buttons["row-azul"].waitForExistence(timeout: 5))
            launch("-sample-recent")
            XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["row-barco"].firstMatch.waitForExistence(timeout: 5))
            shot(prefix + "recent")
            launch("-sample-loading")
            check("Buscando a lista de máquinas…")
            XCTAssertTrue(app.buttons["row-barco"].firstMatch.waitForExistence(timeout: 5))
            shot(prefix + "cache-loading")
            launch("-sample-failure")
            check("A lista anterior continua aqui.")
            shot(prefix + "cache-failure")
            launch("-sample-broken")
            check("Não foi possível ler as máquinas que você adicionou")
            check("Não foi possível ler as máquinas de consulta")
            shot(prefix + "warnings")
            tap("settings")
            tap("edit-seeds")
            tap("Criar nova lista")
            tap("save")
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
            shot(prefix + "repair")
            tap("Substituir")
            check("Nenhuma máquina de consulta configurada.")
            app.terminate()
        }
    }

    @MainActor
    func testResizeWhileSearching() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = false
        let app = XCUIApplication()
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        device.orientation = .portrait
        app.launchArguments = ["-sample-machines", "-reset-sample"]
        app.launchEnvironment = ["TAILTERM_WIDTH": "834", "TAILTERM_THEME": "light"]
        app.launch()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.exists || search.waitForExistence(timeout: 8))
        let dismissArea = app.buttons["dismiss-sidebar"]
        XCTAssertTrue(dismissArea.exists)
        search.tap()
        search.typeText("zul")
        let result = app.buttons["row-azul"]
        XCTAssertTrue(result.exists || result.waitForExistence(timeout: 5))
        // Native search replaces navigation bar items while editing. Verify
        // the overlay itself and the result within it, independent of the bar.
        XCTAssertTrue(dismissArea.exists)
        XCTAssertLessThanOrEqual(result.frame.width, 280)
        XCTAssertEqual(search.value as? String, "zul")
        let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        item.name = "TTExample-search-sidebar"
        item.lifetime = .keepAlways
        add(item)
        device.orientation = .landscapeLeft
        XCTAssertTrue(result.exists || result.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "zul")
        device.orientation = .portrait
        XCTAssertTrue(result.exists || result.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "zul")
        app.launchEnvironment = ["TAILTERM_WIDTH": "320", "TAILTERM_THEME": "dark"]
        app.launch()
        XCTAssertTrue(app.buttons["row-barco"].waitForExistence(timeout: 5))
        let narrow = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        narrow.name = "TTExample-narrow-list"
        narrow.lifetime = .keepAlways
        add(narrow)
    }
}

extension ListStateUITests {
    @MainActor
    func testLargestTextAndDarkForms() {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchEnvironment = ["TAILTERM_THEME": "dark"]
        app.launchArguments = ["-sample-machines", "-reset-sample", "-large-sample"]
        app.launch()
        var save: XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'save-heading-'")).firstMatch
        }
        func shot(_ name: String) {
            if ["keys", "add", "options", "seeds"].contains(name) {
                // Focusing the field can scroll the heading off screen. Read its
                // laid-out height from the persistent toolbar in this fixture.
                XCTAssertTrue(save.exists || save.waitForExistence(timeout: 4))
                let height = Int(save.identifier.dropFirst("save-heading-".count)) ?? 0
                print("Sheet heading height=\(height)")
                XCTAssertGreaterThan(height, 40)
            }
            let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            item.name = "TTExample-large-" + name
            item.lifetime = .keepAlways
            add(item)
        }
        func tap(_ id: String) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.exists || button.waitForExistence(timeout: 6))
            button.tap()
        }
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 8))
        shot("list")
        tap("add-machine")
        XCTAssertTrue(app.textFields["manual-address"].waitForExistence(timeout: 5))
        if UIDevice.current.userInterfaceIdiom == .phone {
            // Close the first keyboard presentation with its simulator typing tip.
            tap("leave")
            tap("add-machine")
            XCTAssertTrue(app.textFields["manual-address"].waitForExistence(timeout: 5))
        }
        shot("add")
        if UIDevice.current.userInterfaceIdiom == .phone {
            app.typeText("!")
            save.tap()
            app.checkValidationAboveKeyboard("invalid-address")
            shot("invalid")
            app.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        tap("leave")
        if UIDevice.current.userInterfaceIdiom == .phone {
            // At AX5 the first row starts beneath the floating search bar.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.70))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            XCTAssertTrue(app.buttons["row-barco"].isHittable)
            XCTAssertLessThan(app.buttons["row-barco"].frame.midY, app.frame.height * 0.8)
        }
        tap("row-barco")
        XCTAssertTrue(save.exists || save.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["login-user"].waitForExistence(timeout: 5))
        shot("options")
        tap("leave")
        tap("settings")
        tap("edit-seeds")
        XCTAssertTrue(app.textFields["seed-name"].waitForExistence(timeout: 5))
        shot("seeds")
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(app.keyboards.firstMatch.exists)
            app.typeText(".")
            save.tap()
            app.checkValidationAboveKeyboard("seed-error")
            shot("seed-error")
            app.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        save.tap()
        tap("settings")
        tap("edit-keys")
        XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout: 5))
        shot("keys")
    }
}

/// A device where nobody chose a Seed yet.
extension ListStateUITests {
    @MainActor
    private func start(_ app: XCUIApplication, theme: String = "light", _ flags: [String]) {
        app.launchArguments = ["-sample-machines"] + flags
        app.launchEnvironment = ["TAILTERM_THEME": theme]
        app.launch()
    }

    @MainActor
    private func keep(_ name: String, of app: XCUIApplication) {
        let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        item.name = "TTExample-unconfigured-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    @MainActor
    private func touch(_ id: String, in app: XCUIApplication, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 8), "Missing \(id)", line: line)
        button.tap()
    }

    @MainActor
    private func addByHand(_ name: String, in app: XCUIApplication) {
        touch("add-machine", in: app)
        let field = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(name)
        touch("save", in: app)
        XCTAssertTrue(app.buttons["row-" + name].firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor
    private func expectNotice(in app: XCUIApplication, line: UInt = #line) {
        let notice = app.staticTexts["Nenhuma máquina de consulta configurada."].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 8), "No notice", line: line)
        let configure = app.buttons["configure-seeds"].firstMatch
        XCTAssertTrue(configure.exists, line: line)
        XCTAssertEqual(configure.label, "Configurar máquinas de consulta", line: line)
    }

    /// At the largest size the rows start below the screen.
    @MainActor
    private func expectRow(_ name: String, in app: XCUIApplication, line: UInt = #line) {
        let row = app.buttons["row-" + name].firstMatch
        var found = row.waitForExistence(timeout: 8)
        for _ in 0..<6 where !found {
            app.collectionViews.firstMatch.swipeUp()
            found = row.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(found, "No row of \(name)", line: line)
    }

    private var looks: [(prefix: String, theme: String, flags: [String])] {
        [("light-", "light", []), ("dark-", "dark", []), ("large-", "light", ["-large-sample"])]
    }

    /// Configurar opens the Seeds with the focus on the name, and leaving saves nothing.
    @MainActor
    func testWithoutSeedsTheListAsksToBeSetUp() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        device.orientation = .portrait
        for look in looks {
            start(app, theme: look.theme, ["-reset-sample", "-sample-unconfigured"] + look.flags)
            expectNotice(in: app)
            keep(look.prefix + "none", of: app)
            if UIDevice.current.userInterfaceIdiom == .pad {
                device.orientation = .landscapeLeft
                expectNotice(in: app)
                keep(look.prefix + "wide", of: app)
                device.orientation = .portrait
            }
            touch("configure-seeds", in: app)
            let name = app.textFields["seed-name"].firstMatch
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            XCTAssertEqual(name.label, "Nome na tailnet")
            XCTAssertEqual(name.placeholderValue, "Ex.: servidor")
            // The label above the field is for the eyes: VoiceOver reads it from the field alone.
            XCTAssertFalse(app.staticTexts["Nome na tailnet"].firstMatch.exists)
            keep(look.prefix + "form", of: app)
            // Typed without touching the field.
            app.typeText("farol")
            XCTAssertEqual(name.value as? String, "farol")
            // Saving without a user takes the person to the field that is missing, however far it is.
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'save'")).firstMatch.tap()
            let user = app.textFields["seed-login"].firstMatch
            XCTAssertTrue(user.waitForExistence(timeout: 5), "No field for the user")
            expectation(for: NSPredicate(format: "hasKeyboardFocus == true"), evaluatedWith: user)
            waitForExpectations(timeout: 5)
            XCTAssertTrue(user.isHittable)
            XCTAssertLessThanOrEqual(user.frame.maxY, app.keyboards.firstMatch.frame.minY)
            let error = app.staticTexts["seed-login-error"].firstMatch
            let keyboard = app.keyboards.firstMatch
            // The sheet scrolls to it after the focus.
            let deadline = ContinuousClock.now + .seconds(5)
            while !(error.exists && error.frame.maxY <= keyboard.frame.minY), ContinuousClock.now < deadline {}
            app.checkValidationAboveKeyboard("seed-login-error")
            XCTAssertEqual(user.label, "Usuário de login das máquinas de consulta")
            XCTAssertFalse(app.staticTexts["Usuário de login das máquinas de consulta"].firstMatch.exists)
            keep(look.prefix + "missing-user", of: app)
            touch("leave", in: app)
            touch("Descartar", in: app)
            XCTAssertTrue(name.waitForNonExistence(timeout: 5))
            expectNotice(in: app)
        }
    }

    /// VoiceOver skips the labels, which the fields repeat. Here they are made reachable to be seen.
    @MainActor
    func testTheFieldLabelsStayAboveTheFields() {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        for look in looks {
            start(app, theme: look.theme, ["-reset-sample", "-sample-unconfigured", "-show-field-labels"] + look.flags)
            touch("configure-seeds", in: app)
            expectLabel("Nome na tailnet", above: app.textFields["seed-name"].firstMatch, in: app)
            app.typeText("farol")
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'save'")).firstMatch.tap()
            let user = app.textFields["seed-login"].firstMatch
            XCTAssertTrue(user.waitForExistence(timeout: 5), "No field for the user")
            expectation(for: NSPredicate(format: "hasKeyboardFocus == true"), evaluatedWith: user)
            waitForExpectations(timeout: 5)
            expectLabel("Usuário de login das máquinas de consulta", above: user, in: app)
        }
    }

    @MainActor
    private func expectLabel(_ text: String, above field: XCUIElement, in app: XCUIApplication, line: UInt = #line) {
        XCTAssertTrue(field.waitForExistence(timeout: 5), line: line)
        let label = app.staticTexts[text].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 5), "No label \(text)", line: line)
        XCTAssertLessThanOrEqual(label.frame.maxY, field.frame.minY, line: line)
    }

    /// A Machine added by hand configures no Seed, and an emptied list keeps what was found.
    @MainActor
    func testTheNoticeStaysBesideMachines() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        device.orientation = .portrait
        start(app, ["-reset-sample", "-sample-unconfigured"])
        expectNotice(in: app)
        addByHand("alfa", in: app)
        for look in looks {
            start(app, theme: look.theme, ["-sample-unconfigured"] + look.flags)
            expectNotice(in: app)
            keep(look.prefix + "manual", of: app)
            expectRow("alfa", in: app)
        }

        start(app, ["-reset-sample"])
        XCTAssertTrue(app.buttons["row-barco"].firstMatch.waitForExistence(timeout: 8))
        touch("settings", in: app)
        touch("edit-seeds", in: app)
        app.scrollSheet(to: app.buttons["Remover atlas"].firstMatch)
        touch("Remover atlas", in: app)
        touch("save", in: app)
        for look in looks {
            start(app, theme: look.theme, look.flags)
            expectNotice(in: app)
            keep(look.prefix + "cached", of: app)
            expectRow("barco", in: app)
            start(app, theme: look.theme, look.flags)
            if UIDevice.current.userInterfaceIdiom == .pad {
                device.orientation = .landscapeLeft
                expectNotice(in: app)
                keep(look.prefix + "cached-wide", of: app)
                device.orientation = .portrait
            }
        }
    }

    /// Options opens to get the user, and saving it goes on to what was asked for.
    @MainActor
    func testAMachineWithoutUserAsksForItAndGoesOn() {
        continueAfterFailure = false
        XCTAssertFalse(TestSignal.ports.isEmpty, "Run ios/Scripts/check.sh")
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        for files in [false, true] {
            app.launchArguments = ["-sample-connections", "-reset-sample", "-sample-unconfigured"]
            app.launchEnvironment = ["TAILTERM_THEME": "light", "TAILTERM_TEST_PORTS": TestSignal.ports,
                                     "TAILTERM_STILLNESS": "manual"]
            let events = TestSignal.channel(for: app)
            app.launch()
            addByHand("gaivota", in: app)
            let row = app.buttons["row-gaivota"].firstMatch
            if files {
                row.press(forDuration: 1)
                touch("Arquivos", in: app)
            } else {
                row.tap()
            }
            let user = app.textFields["login-user"].firstMatch
            XCTAssertTrue(user.waitForExistence(timeout: 8))
            app.typeText("demo")
            XCTAssertEqual(user.value as? String, "demo")
            touch("save", in: app)
            let trust = app.buttons["identity-trust"].firstMatch
            XCTAssertTrue(trust.waitForExistence(timeout: 12), "No identity question")
            TestSignal.post("identity-still", on: events)
            expectation(for: NSPredicate(format: "value == %@", "sample-ready"), evaluatedWith: trust)
            waitForExpectations(timeout: 5)
            trust.tap()
            let destination = files ? app.buttons["close-files"].firstMatch
                : app.descendants(matching: .any)["session-terminal"].firstMatch
            XCTAssertTrue(destination.waitForExistence(timeout: 12))
            app.terminate()
        }
    }
}
