import UIKit
import XCTest

/// The window, the icon, the language and the back gesture of the app as it is installed: no sample
/// argument and no Debug hook. A method ends in a feature number only when it covers the whole feature.
final class PlatformUITests: XCTestCase {
    /// Catches a URL scheme or associated domain, another minimum system or device family,
    /// a window that does not fill the screen and a keyboard over the field or the error of the form.
    @MainActor
    func testWindowWithoutLinksAndFormAboveKeyboard_P001() throws {
        let installed = try installedApp()
        XCTAssertNil(installed.info["CFBundleURLTypes"])
        XCTAssertEqual(installed.info["MinimumOSVersion"] as? String, "26.0")
        XCTAssertEqual((installed.info["UIDeviceFamily"] as? [Int])?.sorted(), [1, 2])
        // The simulator keeps the entitlements inside the executable.
        let name = try XCTUnwrap(installed.info["CFBundleExecutable"] as? String)
        let executable = try Data(contentsOf: installed.url.appendingPathComponent(name))
        XCTAssertNil(executable.range(of: Data("com.apple.developer.associated-domains".utf8)))

        XCUIDevice.shared.appearance = .light
        let app = launch()
        let screen = XCUIApplication(bundleIdentifier: "com.apple.springboard").frame
        XCTAssertEqual(app.windows.firstMatch.frame, screen)
        try expectCorners([0xFA, 0xFA, 0xF7], XCUIScreen.main.screenshot())
        attach(XCUIScreen.main.screenshot(), "platform-window")

        app.buttons["add-machine"].tap()
        let field = app.textFields["manual-address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("-bad")
        app.buttons["save"].firstMatch.tap()
        let error = app.staticTexts["invalid-address"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(field.isHittable)
        XCTAssertGreaterThan(field.frame.minY, 0)
        XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY)
        XCTAssertGreaterThan(error.frame.minY, 0)
        XCTAssertLessThanOrEqual(error.frame.maxY, keyboard.frame.minY)
        attach(XCUIScreen.main.screenshot(), "platform-form-keyboard")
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
            let image = try pixels(XCTUnwrap(picture.image.cgImage))
            // The green stroke of the icon. The placeholder of a missing icon has no green.
            let greens = image.bytes.indices.filter { $0 % 4 == 0 }.filter { index in
                let (r, g, b) = (Int(image.bytes[index]), Int(image.bytes[index + 1]), Int(image.bytes[index + 2]))
                return g > r + 20 && g > b + 20
            }.count
            XCTAssertGreaterThan(greens, image.width * image.height / 50, "Icon in \(name)")

            icon.tap()
            XCTAssertTrue(app.buttons["add-machine"].waitForExistence(timeout: 10))
            try expectCorners(surface, XCUIScreen.main.screenshot())
            attach(XCUIScreen.main.screenshot(), "platform-opened-" + name)
        }
    }

    /// Catches any text of the app or of the system in it that follows an English device, and a
    /// language choice. Nine Machines make the list searchable.
    @MainActor
    func testPortugueseOnEnglishDevice_P004() throws {
        executionTimeAllowance = 900
        let installed = try installedApp()
        XCTAssertEqual(installed.info["CFBundleLocalizations"] as? [String], ["pt-BR"])

        let names = ["alfa", "azul", "barco", "birch", "brisa", "cedar", "maple", "oficina", "willow"]
        addTeardownBlock { @MainActor in Self.remove(names) }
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
        discard(app)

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
        app.buttons["Fechar"].firstMatch.tap()

        // Only a stack has a way back from the page of a Machine.
        if UIDevice.current.userInterfaceIdiom == .phone {
            let machine = row("alfa", in: app)
            reach(machine, in: app)
            machine.tap()
            XCTAssertTrue(app.staticTexts["connection-title"].waitForExistence(timeout: 5))
            expectBack(app, previous: "Máquinas")
            expectNoEnglish(app)
            attach(XCUIScreen.main.screenshot(), "platform-back")
        }
    }

    /// Catches a back gesture that does not leave the page, one that leaves it when it is given up
    /// and a page stuck with Reduce Motion. A narrow iPad window is not covered.
    @MainActor
    func testBackGestureFromAManualMachine() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)
        executionTimeAllowance = 600
        continueAfterFailure = false
        addTeardownBlock { @MainActor in Self.remove(["cedar"]) }
        let app = launch()
        add("cedar", to: app)
        XCTAssertFalse(UIAccessibility.isReduceMotionEnabled, "Reduce Motion was already on")
        goBackByGesture(app, "motion")

        addTeardownBlock { @MainActor in Self.setReduceMotion(false) }
        app.terminate()
        Self.setReduceMotion(true)
        let reduced = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in MainActor.assumeIsolated { UIAccessibility.isReduceMotionEnabled } },
            object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reduced], timeout: 10), .completed)
        app.launch()
        goBackByGesture(app, "reduced")
    }

    /// On a wide iPad the page is beside the list and has no way back, and a drag changes nothing.
    @MainActor
    func testNoWayBackBesideTheListOnAWideIPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        addTeardownBlock { @MainActor in Self.remove(["cedar"]) }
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
        let start = title.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 400, dy: 0)))
        XCTAssertTrue(title.exists)
        XCTAssertTrue(machine.isHittable)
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
        let settled = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in MainActor.assumeIsolated { title.exists && title.frame == frame } },
            object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed, "The page did not stay")
        XCTAssertEqual(title.label, text)
        XCTAssertTrue(app.navigationBars.buttons["BackButton"].isHittable)
        attach(XCUIScreen.main.screenshot(), "platform-back-given-up-" + name)

        drag(to: 0.9)
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "The gesture did not go back")
        XCTAssertTrue(app.navigationBars["Máquinas"].waitForExistence(timeout: 5))
        XCTAssertTrue(machine.isHittable)
        attach(XCUIScreen.main.screenshot(), "platform-back-done-" + name)
    }

    /// `simctl ui` has no switch for Reduce Motion, so the test uses the one in Settings.
    @MainActor
    private static func setReduceMotion(_ on: Bool) {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        settings.terminate()
        settings.launch()
        // The iPad keeps the list of pages at the side.
        let side: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 0.15 : 0.5
        for (label, x) in [("Accessibility", side), ("Motion", 0.6)] {
            let item = settings.cells.containing(NSPredicate(format: "label == %@", label)).firstMatch
            let low = settings.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.75))
            let high = settings.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.35))
            for _ in 0..<10 where !(item.exists && item.isHittable) {
                low.press(forDuration: 0.05, thenDragTo: high, withVelocity: .slow, thenHoldForDuration: 0.1)
            }
            XCTAssertTrue(item.waitForExistence(timeout: 5), "Settings has no \(label)")
            item.tap()
        }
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
        app.buttons["save"].firstMatch.tap()
        if field.waitForNonExistence(timeout: 8) { return }
        XCTAssertTrue(app.staticTexts["Essa máquina já está na lista."].exists, "Not added: \(name)")
        discard(app)
    }

    /// Leaves the form that has something typed. The first touch may only close an open menu.
    @MainActor
    private func discard(_ app: XCUIApplication) {
        let confirm = app.alerts.buttons["Descartar"]
        for _ in 0..<3 where !confirm.exists {
            app.buttons["leave"].firstMatch.tap()
            _ = confirm.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(app.alerts.buttons["Continuar editando"].exists)
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
    }

    /// Takes out what the test added, so the next test finds the list as it was.
    @MainActor
    private static func remove(_ names: [String]) {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["add-machine"].waitForExistence(timeout: 15))
        for name in names {
            let options = app.buttons["Opções de " + name].firstMatch
            _ = options.waitForExistence(timeout: 2)
            for _ in 0..<6 where !(options.exists && options.isHittable) { app.swipeUp() }
            for _ in 0..<12 where !(options.exists && options.isHittable) { app.swipeDown() }
            guard options.exists else { continue }
            options.tap()
            app.waitForFocused(app.textFields["login-user"].firstMatch)
            let remove = app.buttons["remove"].firstMatch
            for _ in 0..<6 where !(remove.exists && remove.isHittable) { app.swipeUp() }
            remove.tap()
            // The sheet ignores a touch until its text has been still for a moment.
            let confirm = app.buttons["removal-remove"].firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            for _ in 0..<10 where confirm.exists {
                if confirm.isHittable { confirm.tap() }
                _ = confirm.waitForNonExistence(timeout: 1)
            }
            XCTAssertTrue(options.waitForNonExistence(timeout: 8), "Still in the list: \(name)")
        }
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
