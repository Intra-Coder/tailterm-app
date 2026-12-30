import UIKit
import XCTest

/// The window, the icon, the language and the back gesture of the app as it is installed: no sample
/// argument and no Debug hook. A method ends in a feature number only when it covers the whole feature.
/// None does: the installed app cannot reach the screens behind a login, and the simulator does not
/// show the frames of the launch screen or of a transition.
final class PlatformUITests: XCTestCase {
    /// The names typed into the form and not yet seen out of the list.
    @MainActor private static var added: [String] = []
    /// The frame of the window before it was narrowed, until it is seen back.
    @MainActor private static var full: CGRect?

    /// Catches a URL scheme or associated domain, another minimum system or device family,
    /// a window that does not fill the screen and a keyboard over the field or the error of the form.
    @MainActor
    func testWindowWithoutLinksAndFormAboveKeyboard() throws {
        executionTimeAllowance = 900
        let installed = try installedApp()
        XCTAssertNil(installed.info["CFBundleURLTypes"])
        XCTAssertEqual(installed.info["MinimumOSVersion"] as? String, "26.0")
        XCTAssertEqual((installed.info["UIDeviceFamily"] as? [Int])?.sorted(), [1, 2])
        // The simulator keeps the entitlements inside the executable.
        let name = try XCTUnwrap(installed.info["CFBundleExecutable"] as? String)
        let executable = try Data(contentsOf: installed.url.appendingPathComponent(name))
        XCTAssertFalse(executable.isEmpty)
        XCTAssertNil(executable.range(of: Data("com.apple.developer.associated-domains".utf8)))

        XCUIDevice.shared.appearance = .light
        let app = launch()
        let screen = XCUIApplication(bundleIdentifier: "com.apple.springboard").frame
        XCTAssertEqual(app.windows.firstMatch.frame, screen)
        try expectCorners([0xFA, 0xFA, 0xF7], XCUIScreen.main.screenshot())
        attach(XCUIScreen.main.screenshot(), "platform-window")

        addTeardownBlock { @MainActor in Self.removeAdded() }
        add("cedar", to: app)
        expectSheetsAboveKeyboard(app, "portrait")

        // An iPhone with a cut out screen keeps at each side in landscape what its bar leaves at the top
        // in portrait. Without such a value there is nothing to compare with, and the test fails.
        var side: CGFloat?
        if UIDevice.current.userInterfaceIdiom == .phone {
            let bar = app.navigationBars["Máquinas"].firstMatch
            XCTAssertTrue(bar.waitForExistence(timeout: 5))
            let top = bar.frame.minY - app.windows.firstMatch.frame.minY
            XCTAssertGreaterThanOrEqual(top, 44, "The app shows no margin to hold the sides to: \(top)")
            side = top
        }
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        for (orientation, shape) in [(UIDeviceOrientation.landscapeLeft, "landscape-left"),
                                     (.landscapeRight, "landscape-right")] {
            turn(app, to: orientation)
            let window = app.windows.firstMatch.frame
            for button in [app.buttons["add-machine"], app.buttons["settings"]] {
                XCTAssertTrue(button.isHittable)
                XCTAssertFalse(button.frame.isEmpty)
                XCTAssertTrue(window.contains(button.frame), "\(button.identifier) leaves the window")
                if let side {
                    XCTAssertGreaterThanOrEqual(button.frame.minX, window.minX + side, "\(button.identifier) in \(shape)")
                    XCTAssertLessThanOrEqual(button.frame.maxX, window.maxX - side, "\(button.identifier) in \(shape)")
                }
            }
            attach(XCUIScreen.main.screenshot(), "platform-window-" + shape)
            expectSheetsAboveKeyboard(app, shape)
            // Through portrait: from one landscape to the other the frame would not tell that it turned.
            turn(app, to: .portrait)
        }

        if UIDevice.current.userInterfaceIdiom == .pad {
            narrowWindow(of: app)
            expectSheetsAboveKeyboard(app, "narrow")
        }
    }

    /// The sheets with a field that the installed app can open: the form, the Options and the Machines asked.
    @MainActor
    private func expectSheetsAboveKeyboard(_ app: XCUIApplication, _ shape: String) {
        app.buttons["add-machine"].tap()
        let address = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("-bad")
        app.buttons["save"].firstMatch.tap()
        let error = app.staticTexts["invalid-address"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        expectAboveKeyboard([address, error], in: app, "platform-form-" + shape)
        discard(app)

        let options = app.buttons["Opções de cedar"].firstMatch
        reach(options, in: app)
        options.tap()
        let user = app.textFields["login-user"].firstMatch
        app.waitForFocused(user)
        expectAboveKeyboard([user], in: app, "platform-options-" + shape)
        app.buttons["leave"].firstMatch.tap()
        XCTAssertTrue(user.waitForNonExistence(timeout: 5), "The Options did not close")
        Self.expectList(app)

        app.buttons["settings"].tap()
        let seeds = app.buttons["edit-seeds"]
        XCTAssertTrue(seeds.waitForExistence(timeout: 5))
        seeds.tap()
        let name = app.textFields["seed-name"].firstMatch
        app.waitForFocused(name)
        expectAboveKeyboard([name], in: app, "platform-seeds-" + shape)
        // Nothing was typed, so the way back is the one of the system.
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        let close = app.buttons["Fechar"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(seeds.waitForNonExistence(timeout: 5), "The settings did not close")
        Self.expectList(app)
    }

    @MainActor
    private func expectAboveKeyboard(_ elements: [XCUIElement], in app: XCUIApplication, _ name: String) {
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8), "No keyboard in \(name)")
        let window = app.windows.firstMatch.frame
        // A keyboard out of the screen, or only its bar, would leave everything above it.
        XCTAssertGreaterThan(keyboard.frame.height, 100, "No keyboard on the screen in \(name)")
        XCTAssertLessThan(keyboard.frame.minY, window.maxY, "No keyboard on the screen in \(name)")
        for element in elements {
            XCTAssertTrue(element.isHittable, "\(element) in \(name)")
            XCTAssertGreaterThan(element.frame.minY, window.minY, name)
            XCTAssertLessThanOrEqual(element.frame.maxY, keyboard.frame.minY, "Behind the keyboard in \(name)")
            XCTAssertGreaterThanOrEqual(element.frame.minX, window.minX, name)
            XCTAssertLessThanOrEqual(element.frame.maxX, window.maxX, name)
        }
        attach(XCUIScreen.main.screenshot(), name)
    }

    /// Catches a missing or wrong icon, a launch screen without its color or its mark, and the same
    /// mark or color in light and dark. It does not see the frame of the launch screen itself.
    @MainActor
    func testIconAndLaunchScreenAssets() throws {
        continueAfterFailure = false
        let installed = try installedApp()
        let icons = installed.info["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        XCTAssertEqual(primary?["CFBundleIconName"] as? String, "AppIcon")
        let screen = installed.info["UILaunchScreen"] as? [String: Any]
        XCTAssertEqual(screen?["UIColorName"] as? String, "Surface")
        XCTAssertEqual(screen?["UIImageName"] as? String, "Mark")
        let bundle = try XCTUnwrap(Bundle(url: installed.url))
        let title = try XCTUnwrap(installed.info["CFBundleDisplayName"] as? String)

        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        let looks: [(XCUIDevice.Appearance, UIUserInterfaceStyle, [Int], [Int], String)] = [
            (.light, .light, [0xFA, 0xFA, 0xF7], [0x30, 0x36, 0x3D], "light"),
            (.dark, .dark, [0x0D, 0x10, 0x15], [0xF4, 0xF4, 0xEE], "dark"),
        ]
        for (appearance, style, surface, ink, name) in looks {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let color = try XCTUnwrap(UIColor(named: "Surface", in: bundle, compatibleWith: traits))
            var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            XCTAssertTrue(color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha))
            XCTAssertEqual([red, green, blue].map { Int(($0 * 255).rounded()) }, surface, name)
            let mark = try XCTUnwrap(UIImage(named: "Mark", in: bundle, compatibleWith: traits))
            let drawing = UIGraphicsImageRenderer(size: mark.size).image { _ in mark.draw(at: .zero) }
            let strokes = try pixels(XCTUnwrap(drawing.cgImage))
            XCTAssertGreaterThan(strokes.bytes.indices.filter { $0 % 4 == 0 }.filter { index in
                strokes.bytes[index + 3] == 255 && near(Array(strokes.bytes[index..<index + 3]), ink)
            }.count, 50, "Mark in \(name)")

            XCUIDevice.shared.appearance = appearance
            let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let app = XCUIApplication()
            app.terminate()
            XCUIDevice.shared.press(.home)
            let icon = board.icons[title].firstMatch
            for _ in 0..<5 where !(icon.exists && icon.isHittable) { board.swipeLeft() }
            XCTAssertTrue(icon.exists && icon.isHittable, "No icon on the Home Screen")
            let picture = icon.screenshot()
            attach(picture, "platform-icon-" + name)
            try expectStrokes(picture, name)

            icon.tap()
            XCTAssertTrue(app.buttons["add-machine"].waitForExistence(timeout: 10))
            try expectCorners(surface, XCUIScreen.main.screenshot())
            attach(XCUIScreen.main.screenshot(), "platform-opened-" + name)
        }
    }

    /// Another icon, even a green one, does not have the chevron, the tail and the dark surface at these
    /// points of the drawing of 1024. The picture of an icon may have its label under it.
    @MainActor
    private func expectStrokes(_ picture: XCUIScreenshot, _ name: String) throws {
        let image = try pixels(XCTUnwrap(picture.image.cgImage))
        let side = min(image.width, image.height)
        let left = (image.width - side) / 2
        let places: [(String, [(Int, Int)], (Int, Int, Int) -> Bool)] = [
            ("chevron", [(228, 270), (470, 455), (228, 640)], { r, g, b in min(r, g, b) > 180 }),
            ("tail", [(370, 782), (640, 782), (800, 648), (726, 540)], { r, g, b in g > r + 20 && g > b + 20 }),
            ("surface", [(120, 512), (600, 250), (870, 300), (512, 920)], { r, g, b in max(r, g, b) < 90 }),
        ]
        for (part, points, matches) in places {
            for (x, y) in points {
                let start = ((y * side / 1024) * image.width + left + x * side / 1024) * 4
                let (r, g, b) = (Int(image.bytes[start]), Int(image.bytes[start + 1]), Int(image.bytes[start + 2]))
                XCTAssertTrue(matches(r, g, b), "Icon in \(name): \(part) at \(x),\(y) is \(r),\(g),\(b)")
            }
        }
    }

    /// Catches any text of the app or of the system in it that follows an English device, and a
    /// language choice. Nine Machines make the list searchable.
    @MainActor
    func testPortugueseOnEnglishDevice() throws {
        executionTimeAllowance = 900
        let installed = try installedApp()
        XCTAssertEqual(installed.info["CFBundleLocalizations"] as? [String], ["pt-BR"])

        let names = ["alfa", "azul", "barco", "birch", "brisa", "cedar", "maple", "oficina", "willow"]
        addTeardownBlock { @MainActor in Self.removeAdded() }
        let app = launch(english: true)
        for name in names { add(name, to: app) }
        XCTAssertTrue(app.navigationBars["Máquinas"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["add-machine"].label, "Adicionar máquina")
        XCTAssertEqual(app.buttons["settings"].label, "Ajustes")

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("al")
        let cancel = app.buttons.matching(NSPredicate(format: "label IN {'Cancelar', 'Fechar'}")).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "No Portuguese button leaves the search")
        expectNoEnglish(app)
        attach(XCUIScreen.main.screenshot(), "platform-search")
        cancel.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))

        app.buttons["add-machine"].tap()
        let field = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Nome na tailnet ou endereço 100.x"].exists)
        XCTAssertEqual(app.buttons["leave"].label, "Cancelar")
        XCTAssertEqual(app.buttons["save"].label, "Salvar")
        field.tap()
        field.typeText("alfa")
        field.doubleTap()
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Copiar'")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "No selection menu in Portuguese")
        expectNoEnglish(app)
        attach(XCUIScreen.main.screenshot(), "platform-selection-menu")
        discard(app, menu: copy)

        app.buttons["settings"].tap()
        XCTAssertTrue(app.buttons["edit-seeds"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Máquinas de consulta"].exists)
        XCTAssertTrue(app.buttons["Teclas extras"].exists)
        XCTAssertTrue(app.buttons["Fechar"].exists)
        let language = NSPredicate(format: "label CONTAINS[c] 'idioma' OR label CONTAINS[c] 'language'")
        XCTAssertFalse(app.descendants(matching: .any).matching(language).firstMatch.exists)
        expectNoEnglish(app)
        app.buttons["edit-keys"].tap()
        let toggle = app.switches.firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        expectBack(app, previous: "Ajustes")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let leave = app.buttons["leave"]
        XCTAssertTrue(leave.waitForExistence(timeout: 5))
        XCTAssertEqual(leave.label, "Voltar")
        expectNoEnglish(app)
        discard(app)

        app.buttons["edit-seeds"].tap()
        app.waitForFocused(app.textFields["seed-name"].firstMatch)
        XCTAssertTrue(app.buttons["Adicionar"].exists)
        XCTAssertEqual(app.buttons["save"].label, "Salvar")
        expectNoEnglish(app)
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        app.buttons["Fechar"].firstMatch.tap()
        XCTAssertTrue(app.buttons["edit-seeds"].waitForNonExistence(timeout: 5))

        // The menu of a held row, the Options and the question about Remover.
        let machine = row("alfa", in: app)
        reach(machine, in: app)
        machine.press(forDuration: 1.2)
        let held = app.buttons["Opções"].firstMatch
        XCTAssertTrue(held.waitForExistence(timeout: 5), "No menu in Portuguese on the row")
        expectNoEnglish(app)
        attach(XCUIScreen.main.screenshot(), "platform-row-menu")
        held.tap()
        app.waitForFocused(app.textFields["login-user"].firstMatch)
        XCTAssertEqual(app.buttons["save"].label, "Salvar")
        expectNoEnglish(app)
        let remove = app.buttons["remove"].firstMatch
        app.scrollSheet(to: remove)
        remove.tap()
        let cancelRemoval = app.buttons["removal-close"].firstMatch
        XCTAssertTrue(cancelRemoval.waitForExistence(timeout: 5))
        XCTAssertEqual(cancelRemoval.label, "Cancelar")
        expectNoEnglish(app)
        attach(XCUIScreen.main.screenshot(), "platform-removal")
        cancelRemoval.tap()
        XCTAssertTrue(cancelRemoval.waitForNonExistence(timeout: 5))
        app.buttons["leave"].firstMatch.tap()
        Self.expectList(app)

        // The page of a Machine, on both devices. Only a stack has a way back from it.
        reach(machine, in: app)
        machine.tap()
        XCTAssertTrue(app.staticTexts["connection-title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["connection-options"].label, "Opções da máquina")
        expectNoEnglish(app)
        attach(XCUIScreen.main.screenshot(), "platform-connection")
        if UIDevice.current.userInterfaceIdiom == .phone { expectBack(app, previous: "Máquinas") }
    }

    /// Catches a back gesture that does not leave the page, one that leaves it when it is given up, a
    /// double touch that opens two pages and a page stuck with Reduce Motion. On the iPad, in a window
    /// as narrow as an iPhone.
    @MainActor
    func testBackGestureFromAManualMachine() throws {
        executionTimeAllowance = 900
        continueAfterFailure = false
        addTeardownBlock { @MainActor in Self.removeAdded() }
        // What the switch says is what the device does. This process is not asked.
        Self.setReduceMotion(false)
        let app = launch()
        add("cedar", to: app)
        if UIDevice.current.userInterfaceIdiom == .pad { narrowWindow(of: app) }
        goBackByGesture(app, "motion")

        addTeardownBlock { @MainActor in Self.setReduceMotion(false) }
        app.terminate()
        Self.setReduceMotion(true)
        app.launch()
        if UIDevice.current.userInterfaceIdiom == .pad { narrowWindow(of: app) }
        goBackByGesture(app, "reduced")
    }

    /// On a wide iPad the page is beside the list and has no way back, and a drag from the edge of the
    /// screen or of the page changes nothing.
    @MainActor
    func testNoWayBackBesideTheListOnAWideIPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = false
        addTeardownBlock { @MainActor in Self.removeAdded() }
        let app = launch()
        add("cedar", to: app)
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        let machine = row("cedar", in: app)
        reach(machine, in: app)
        machine.tap()
        let title = app.staticTexts["connection-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(machine.isHittable)
        XCTAssertFalse(app.navigationBars.buttons["BackButton"].exists)
        let page = app.navigationBars["cedar"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(page.frame.minX, app.windows.firstMatch.frame.minX + 100, "The page is not beside the list")
        let window = app.windows.firstMatch
        let frame = title.frame
        for x in [2, page.frame.minX - window.frame.minX + 2] {
            let edge = window.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x, dy: window.frame.height / 2))
            edge.press(forDuration: 0.1, thenDragTo: edge.withOffset(CGVector(dx: 500, dy: 0)),
                       withVelocity: .slow, thenHoldForDuration: 0.5)
            XCTAssertTrue(title.waitForExistence(timeout: 2), "The page left after a drag at \(x)")
            XCTAssertEqual(title.frame, frame)
            XCTAssertTrue(machine.isHittable)
        }
    }

    @MainActor
    private func goBackByGesture(_ app: XCUIApplication, _ name: String) {
        let machine = row("cedar", in: app)
        reach(machine, in: app)
        machine.tap()
        let title = app.staticTexts["connection-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars.buttons["BackButton"].waitForExistence(timeout: 5))
        let text = title.label
        let frame = title.frame
        let window = app.windows.firstMatch
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 2, dy: 0))
        func drag(to fraction: CGFloat) {
            let end = window.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
            // Holding at the end leaves no speed: only the distance decides.
            edge.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
        }
        drag(to: 0.25)
        XCTAssertTrue(Self.eventually(5) { title.exists && title.frame == frame }, "The page did not stay")
        XCTAssertEqual(title.label, text)
        XCTAssertTrue(app.navigationBars.buttons["BackButton"].isHittable)
        attach(XCUIScreen.main.screenshot(), "platform-back-given-up-" + name)

        drag(to: 0.9)
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "The gesture did not go back")
        XCTAssertTrue(app.navigationBars["Máquinas"].waitForExistence(timeout: 5))
        XCTAssertTrue(machine.isHittable)
        attach(XCUIScreen.main.screenshot(), "platform-back-done-" + name)

        // The second touch falls while the page comes in: one way back is still enough.
        machine.doubleTap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "A double touch opened more than one page")
        XCTAssertTrue(machine.isHittable)
    }

    /// Waits on the main run loop, where the runner also hears of a change of a setting.
    @MainActor
    private static func eventually(_ seconds: TimeInterval, until condition: () -> Bool) -> Bool {
        let limit = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            if Date() > limit { return false }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        return true
    }

    /// Gives the window of the iPad the width of an iPhone by its corner, as a person does. The app is
    /// told nothing. It fails when the simulator does not follow.
    @MainActor
    private func narrowWindow(of app: XCUIApplication) {
        let window = app.windows.firstMatch
        let screen = XCUIApplication(bundleIdentifier: "com.apple.springboard").frame
        if Self.full == nil {
            let start = window.frame
            XCTAssertTrue(!screen.isEmpty && start == screen, "The window did not start filling the screen: \(start)")
            Self.full = start
        }
        addTeardownBlock { @MainActor in Self.restoreWindow() }
        if window.frame.width > 500 {
            Self.dragCorner(of: window.frame, to: CGPoint(x: screen.width * 0.35, y: screen.height * 0.8))
        }
        XCTAssertTrue(Self.eventually(8) { window.frame.width > 0 && window.frame.width <= 500 },
                      "The window did not become narrow: \(window.frame). Windowed apps must be on in the simulator.")
    }

    /// The simulator keeps the frame of a window, so the next test needs it back: the same size and place.
    /// When the corner does not give it back, windowed apps are turned off, which fills the screen.
    @MainActor
    private static func restoreWindow() {
        guard let start = full else { return }
        let app = XCUIApplication()
        app.activate()
        let window = app.windows.firstMatch
        if window.waitForExistence(timeout: 8) && window.frame != start && !window.frame.isEmpty {
            dragCorner(of: window.frame, to: CGPoint(x: start.maxX - 1, y: start.maxY - 1))
        }
        if eventually(8, until: { window.frame == start }) {
            full = nil
            return
        }
        let left = window.frame
        app.terminate()
        let settings = openSettings(["Multitasking & Gestures"])
        let fullScreen = settings.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Full Screen Apps'")).firstMatch
        XCTAssertTrue(fullScreen.waitForExistence(timeout: 5), "The window stayed at \(left) and Settings cannot fill it")
        fullScreen.tap()
        settings.terminate()
        app.launch()
        guard eventually(8, until: { window.frame == start }) else {
            XCTFail("The window stayed at \(window.frame) and the next tests inherit it")
            return
        }
        full = nil
        XCTFail("The corner left the window at \(left). Windowed apps were turned off to fill the screen.")
    }

    @MainActor
    private static func dragCorner(of frame: CGRect, to end: CGPoint) {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard").coordinate(withNormalizedOffset: .zero)
        board.withOffset(CGVector(dx: frame.maxX - 6, dy: frame.maxY - 6))
            .press(forDuration: 0.3, thenDragTo: board.withOffset(CGVector(dx: end.x, dy: end.y)),
                   withVelocity: .default, thenHoldForDuration: 0.3)
    }

    /// Settings in English, opened page by page.
    @MainActor
    private static func openSettings(_ pages: [String]) -> XCUIApplication {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        settings.terminate()
        settings.launch()
        // The iPad keeps the list of pages at the side.
        let side: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 0.15 : 0.5
        for (index, label) in pages.enumerated() {
            let x = index == 0 ? side : 0.6
            let item = settings.cells.containing(NSPredicate(format: "label == %@", label)).firstMatch
            let low = settings.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.75))
            let high = settings.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.35))
            for _ in 0..<10 where !(item.exists && item.isHittable) {
                low.press(forDuration: 0.05, thenDragTo: high, withVelocity: .slow, thenHoldForDuration: 0.1)
            }
            XCTAssertTrue(item.waitForExistence(timeout: 5), "Settings has no \(label)")
            item.tap()
        }
        return settings
    }

    /// `simctl ui` has no switch for Reduce Motion, so the test uses the one in Settings.
    @MainActor
    private static func setReduceMotion(_ on: Bool) {
        let settings = openSettings(["Accessibility", "Motion"])
        let toggle = settings.switches["Reduce Motion"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if (toggle.value as? String == "1") != on {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        let done = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", on ? "1" : "0"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 5), .completed)
        settings.terminate()
    }

    /// The list is in front: no sheet covers it and the app is alive.
    @MainActor
    private static func expectList(_ app: XCUIApplication, line: UInt = #line) {
        let add = app.buttons["add-machine"].firstMatch
        XCTAssertTrue(eventually(8) { add.exists && add.isHittable }, "The list is not in front", line: line)
    }

    @MainActor
    private func turn(_ app: XCUIApplication, to orientation: UIDeviceOrientation, line: UInt = #line) {
        XCUIDevice.shared.orientation = orientation
        let window = app.windows.firstMatch
        XCTAssertTrue(Self.eventually(8) {
            let frame = window.frame
            return !frame.isEmpty && (frame.width > frame.height) == orientation.isLandscape
        }, "The app did not turn", line: line)
    }

    @MainActor
    private func launch(english: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        if english { app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] }
        app.launch()
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true"), object: app.buttons["add-machine"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        let screen = XCUIApplication(bundleIdentifier: "com.apple.springboard").frame
        XCTAssertTrue(Self.eventually(8) { !screen.isEmpty && app.windows.firstMatch.frame == screen },
                      "The window does not fill the screen: another run left it altered")
        return app
    }

    @MainActor
    private func row(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let manual = NSPredicate(format: "identifier == 'machine' AND label CONTAINS %@", " \(name),")
        return app.buttons.matching(manual).firstMatch
    }

    @MainActor
    private func reach(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !(element.exists && element.isHittable) { app.swipeUp() }
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeDown() }
        XCTAssertTrue(element.exists && element.isHittable, "Out of reach: \(element)")
    }

    /// By the form of the app. One left by a run that stopped halfway is used as it is.
    @MainActor
    private func add(_ name: String, to app: XCUIApplication) {
        app.buttons["add-machine"].tap()
        let field = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(name)
        Self.added.append(name)
        app.buttons["save"].firstMatch.tap()
        if !field.waitForNonExistence(timeout: 8) {
            XCTAssertTrue(app.staticTexts["Essa máquina já está na lista."].exists, "Not added: \(name)")
            discard(app)
        }
        Self.expectList(app)
    }

    /// Leaves the form that has something typed, with one touch: a second one would hide a touch ignored.
    /// An open menu takes the first touch, so it is closed first.
    @MainActor
    private func discard(_ app: XCUIApplication, menu: XCUIElement? = nil) {
        if let menu {
            // The heading of the form, which takes no action.
            app.staticTexts["Nome na tailnet ou endereço 100.x"].tap()
            XCTAssertTrue(menu.waitForNonExistence(timeout: 5), "The menu did not close")
        }
        app.buttons["leave"].firstMatch.tap()
        let confirm = app.alerts.buttons["Descartar"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Leaving did not ask about what was typed")
        XCTAssertTrue(app.alerts.buttons["Continuar editando"].exists)
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
    }

    /// Takes out what the tests added, so the next one finds the list as it was. A name leaves `added`
    /// only when a list read again does not show it: after a failure half way it is tried again.
    @MainActor
    private static func removeAdded() {
        let names = Set(added).sorted()
        guard !names.isEmpty else { return }
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        var problems: [String] = []
        relaunch(app)
        for name in names {
            let options = app.buttons["Opções de " + name].firstMatch
            _ = options.waitForExistence(timeout: 2)
            for _ in 0..<6 where !(options.exists && options.isHittable) { app.swipeUp() }
            for _ in 0..<12 where !(options.exists && options.isHittable) { app.swipeDown() }
            guard options.exists && options.isHittable else {
                problems.append("found no \(name) to remove")
                continue
            }
            options.tap()
            app.waitForFocused(app.textFields["login-user"].firstMatch)
            let remove = app.buttons["remove"].firstMatch
            app.scrollSheet(to: remove)
            remove.tap()
            let confirm = app.buttons["removal-remove"].firstMatch
            guard confirm.waitForExistence(timeout: 5) else {
                problems.append("no question about removing \(name)")
                relaunch(app)
                continue
            }
            // The button ignores a touch for half a second after it appears.
            Thread.sleep(forTimeInterval: 1.5)
            confirm.tap()
            let add = app.buttons["add-machine"].firstMatch
            if !(confirm.waitForNonExistence(timeout: 8) && eventually(8, until: { add.exists && add.isHittable })) {
                problems.append("the touch on Remover of \(name) did not come back to the list")
                relaunch(app)
            }
        }
        // Rows out of the screen do not exist, so the whole list is passed.
        relaunch(app)
        var shown = Set<String>()
        for step in 0..<7 {
            if step > 0 { app.swipeUp() }
            for name in names where app.buttons["Opções de " + name].exists { shown.insert(name) }
        }
        added.removeAll { !shown.contains($0) }
        problems += shown.sorted().map { "\($0) is still in the list" }
        XCTAssertTrue(problems.isEmpty, "The cleanup: " + problems.joined(separator: "; "))
    }

    /// The app started again with its list read: only then can a Machine be added.
    @MainActor
    private static func relaunch(_ app: XCUIApplication) {
        app.terminate()
        app.launch()
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true"), object: app.buttons["add-machine"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
    }

    /// The back button of the system says either "Voltar" or the title of the page before.
    @MainActor
    private func expectBack(_ app: XCUIApplication, previous: String) {
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(["Voltar", previous].contains(back.label), "Back button says \(back.label)")
    }

    @MainActor
    private func expectNoEnglish(_ app: XCUIApplication) {
        let english = NSPredicate(format: "label IN %@", [
            "Cancel", "Back", "Close", "Copy", "Cut", "Paste", "Select", "Select All", "Clear text", "Settings",
            "Add", "Save", "Remove", "Delete", "Done", "Edit", "Options", "Search", "Share", "Look Up", "Translate",
        ])
        for query in [app.buttons, app.menuItems, app.staticTexts] {
            let found = query.matching(english).firstMatch
            XCTAssertFalse(found.exists, "In English: \(found.exists ? found.label : "")")
        }
    }

    /// The app installed beside the runner. A simulator lets one read the other.
    @MainActor
    private func installedApp() throws -> (url: URL, info: [String: Any]) {
        #if DEBUG
        let identifier = "tech.intrador.tailterm.teste"
        #else
        let identifier = "tech.intrador.tailterm.prova"
        #endif
        let manager = FileManager.default
        let containers = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        for container in try manager.contentsOfDirectory(at: containers, includingPropertiesForKeys: nil) {
            let items = (try? manager.contentsOfDirectory(at: container, includingPropertiesForKeys: nil)) ?? []
            for item in items where item.pathExtension == "app" {
                guard let data = try? Data(contentsOf: item.appendingPathComponent("Info.plist")),
                      let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      info["CFBundleIdentifier"] as? String == identifier else { continue }
                return (item, info)
            }
        }
        return try XCTUnwrap(nil as (url: URL, info: [String: Any])?, "\(identifier) is not beside the runner")
    }

    @MainActor
    private func pixels(_ image: CGImage) throws -> (bytes: [UInt8], width: Int, height: Int) {
        let (width, height) = (image.width, image.height)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        return (bytes, width, height)
    }

    @MainActor
    private func near(_ found: [UInt8], _ expected: [Int]) -> Bool {
        zip(found, expected).allSatisfy { abs(Int($0) - $1) <= 3 }
    }

    /// A letterbox or a strip of another color shows at the corners of the screen.
    @MainActor
    private func expectCorners(_ color: [Int], _ screenshot: XCUIScreenshot) throws {
        let image = try pixels(XCTUnwrap(screenshot.image.cgImage))
        for (x, y) in [(4, 4), (image.width - 5, 4), (4, image.height - 5), (image.width - 5, image.height - 5)] {
            let start = (y * image.width + x) * 4
            let found = Array(image.bytes[start..<start + 3])
            XCTAssertTrue(near(found, color), "Corner \(x),\(y) is \(found), not \(color)")
        }
    }

    @MainActor
    private func attach(_ screenshot: XCUIScreenshot, _ name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
