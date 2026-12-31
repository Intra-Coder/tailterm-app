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

/// The files of the app on this simulator. The runner belongs to the same user of the Mac, so a
/// test reaches them from outside the app, also in Prova.
struct AppPreferences: Sendable {
    private let folder: URL
    init() throws {
        #if DEBUG
        let identifier = "tech.intrador.tailterm.teste"
        #else
        let identifier = "tech.intrador.tailterm.prova"
        #endif
        let containers = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
        let found = try FileManager.default.contentsOfDirectory(at: containers, includingPropertiesForKeys: nil).first {
            let file = $0.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
            guard let data = try? Data(contentsOf: file),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { return false }
            return info["MCMMetadataIdentifier"] as? String == identifier
        }
        folder = try XCTUnwrap(found, "No container of the app")
            .appendingPathComponent("Library/Application Support/Preferences")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Without the name of a file, the folder: at 0o500 its files are read and none is replaced.
    func permit(_ mode: Int, _ name: String = "") throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.appendingPathComponent(name).path)
    }

    func write(_ text: String, to name: String) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    func remove(_ name: String) throws {
        try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }

    func read(_ name: String) throws -> String {
        String(decoding: try Data(contentsOf: folder.appendingPathComponent(name)), as: UTF8.self)
    }

    func removeIfPresent(_ name: String) throws {
        if try FileManager.default.contentsOfDirectory(atPath: folder.path).contains(name) { try remove(name) }
    }

    /// The list of added Machines, and the registrations that trust starts from.
    private var manual: URL { folder.deletingLastPathComponent().appendingPathComponent("protected/manual") }
    private var ledger: URL {
        folder.deletingLastPathComponent().appendingPathComponent("protected/registrations/epochs")
    }

    /// An immutable file is read and not replaced, also where the app restores the permissions before a write.
    func lockManual(_ locked: Bool) throws { try lock(manual, locked) }
    func lockLedger(_ locked: Bool) throws { try lock(ledger, locked) }

    private func lock(_ file: URL, _ locked: Bool) throws {
        try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: file.path)
    }

    /// The saved Seeds, read and not replaced.
    func lockSeeds(_ locked: Bool) throws { try lock(folder.appendingPathComponent("seeds"), locked) }

    /// For the teardown, after any failure. Nothing stays locked or held, and no Seed, added or recent name is
    /// left for the next class. A step that fails does not stop the others.
    func release() throws {
        let manager = FileManager.default
        var errors: [any Error] = []
        func attempt(_ step: () throws -> Void) {
            do { try step() } catch { errors.append(error) }
        }
        for file in [manual, ledger, folder.appendingPathComponent("seeds")] where manager.fileExists(atPath: file.path) {
            attempt { try lock(file, false) }
        }
        attempt { try permit(0o755) }
        var names: [String] = []
        attempt { names = try manager.contentsOfDirectory(atPath: folder.path) }
        for name in names { attempt { try permit(0o644, name) } }
        for name in ["hold", "options", "recent", "seeds"] { attempt { try removeIfPresent(name) } }
        if manager.fileExists(atPath: manual.path) { attempt { try manager.removeItem(at: manual) } }
        if !errors.isEmpty { throw CleanupFailure(errors: errors) }
    }

    private struct CleanupFailure: Error { let errors: [any Error] }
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
            launch("-reset-sample", "-sample-release")
            check("A busca de máquinas ainda não está disponível nesta versão")
            if pad { check("Escolha uma máquina") }
            shot(prefix + "release")
            launch("-sample-loading")
            check("Buscando a lista de máquinas…")
            shot(prefix + "loading")
            launch("-sample-failure")
            check("Nenhuma máquina de consulta respondeu.")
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

extension ListStateUITests {
    @MainActor
    func testSeedSettingsValidatesAndManagesList() throws {
        // Without a saved list, what shows is the default of the app.
        try AppPreferences().removeIfPresent("seeds")
        var app = launchClean()
        openSeeds(in: app)

        XCTAssertFalse(app.buttons["move-seed-3"].exists, "The default has more than three Machines")
        for entry in ["1. acorn", "2. pine", "3. elm"] {
            let row = app.staticTexts[entry].firstMatch
            scrollSheet(to: row, in: app)
            XCTAssertTrue(row.exists)
        }

        let field = app.textFields["seed-name"].firstMatch
        let addButton = app.buttons["Adicionar"].firstMatch
        scrollSheet(to: field, in: app, down: false)
        XCTAssertFalse(addButton.isEnabled)

        let invalidSeed = "Use o nome da máquina na tailnet, como homelab ou homelab.exemplo.ts.net."
        let duplicateSeed = "Esse nome já está na lista."
        let numericSeed = "Um nome só de números não funciona sozinho. Use o nome completo, como 2024.exemplo.ts.net."
        let rejected: [(String, String)] = [
            (" PINE ", duplicateSeed),
            ("-bad", invalidSeed),
            ("bad-", invalidSeed),
            ("box.example.com", invalidSeed),
            ("2024", numericSeed),
            (String(repeating: "a", count: 64), invalidSeed),
        ]
        for (index, item) in rejected.enumerated() {
            let (entry, expected) = item
            scrollSheet(to: field, in: app, down: false)
            field.tap()
            field.typeText(entry)
            let reason = app.staticTexts["seed-error"].firstMatch
            XCTAssertTrue(reason.waitForExistence(timeout: 5), "Missing error for \(entry)")
            XCTAssertEqual(reason.label, expected, "Unexpected error for \(entry)")
            XCTAssertFalse(addButton.isEnabled, "Adicionar enabled for \(entry)")
            if index == rejected.count - 1 {
                tapButton("leave", in: app)
                let alert = app.alerts.firstMatch
                XCTAssertTrue(alert.waitForExistence(timeout: 5))
                alert.buttons["Descartar"].tap()
                XCTAssertTrue(field.waitForNonExistence(timeout: 5))
                tapButton("edit-seeds", in: app)
                XCTAssertTrue(field.waitForExistence(timeout: 8))
            } else {
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: entry.count))
                XCTAssertTrue(reason.waitForNonExistence(timeout: 5))
            }
        }

        let longSeed = "x-" + String(repeating: "a", count: 60) + "z"
        let additions: [(typed: String, rowText: String)] = [
            (" Box-1 ", "4. box-1"),
            (longSeed, "5. \(longSeed)"),
            ("Cedar.Example.TS.NET.", "6. cedar.example.ts.net"),
        ]
        for item in additions {
            addSeed(item.typed, in: app)
            let row = app.staticTexts[item.rowText].firstMatch
            scrollSheet(to: row, in: app)
            XCTAssertTrue(row.exists)
        }

        let removeBox = app.buttons["Remover box-1"].firstMatch
        scrollSheet(to: removeBox, in: app)
        removeBox.tap()
        XCTAssertTrue(app.staticTexts["4. box-1"].firstMatch.waitForNonExistence(timeout: 5))
        for rowText in ["4. \(longSeed)", "5. cedar.example.ts.net"] {
            let row = app.staticTexts[rowText].firstMatch
            scrollSheet(to: row, in: app)
            XCTAssertTrue(row.exists)
        }

        // The file cannot be replaced: the edit stays in the sheet and saves on the next try.
        let files = try AppPreferences()
        addTeardownBlock { try files.release() }
        try files.permit(0o500)
        tapButton("save", in: app)
        let failure = app.staticTexts["Não foi possível salvar as máquinas de consulta. Sua edição continua aqui."].firstMatch
        scrollSheet(to: failure, in: app, down: false)
        let kept = app.staticTexts["5. cedar.example.ts.net"].firstMatch
        scrollSheet(to: kept, in: app)
        try files.permit(0o755)
        tapButton("save", in: app)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))

        app.terminate()
        app = launchClean()
        openSeeds(in: app)
        for rowText in ["1. acorn", "2. pine", "3. elm", "4. \(longSeed)", "5. cedar.example.ts.net"] {
            let row = app.staticTexts[rowText].firstMatch
            scrollSheet(to: row, in: app)
            XCTAssertTrue(row.exists)
        }

        removeAllSeeds(in: app)
        let empty = app.staticTexts["Nenhuma máquina de consulta configurada."].firstMatch
        scrollSheet(to: empty, in: app)
        XCTAssertTrue(empty.exists)
        tapButton("save", in: app)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))

        app.terminate()
        app = launchClean()
        openSeeds(in: app)
        scrollSheet(to: empty, in: app)
        XCTAssertTrue(empty.exists)

        restoreDefaultSeeds(in: app)
        app.terminate()
    }

    /// Covers the accessible Move menu, end bounds and persistence on Seeds and Extra Keys.
    /// Drag-by-handle and edge scrolling are not exercised here.
    @MainActor
    func testReorderingSeedsAndKeysByMoveMenu() {
        var app = launchClean()
        openSeeds(in: app)
        ensureDefaultSeeds(in: app)

        let firstSeed = app.buttons["move-seed-0"].firstMatch
        scrollSheet(to: firstSeed, in: app)
        firstSeed.tap()
        XCTAssertTrue(app.buttons["Mover para baixo"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Mover para cima"].exists)
        app.buttons["Mover para baixo"].firstMatch.tap()
        for rowText in ["1. pine", "2. acorn", "3. elm"] {
            let row = app.staticTexts[rowText].firstMatch
            scrollSheet(to: row, in: app)
            XCTAssertTrue(row.exists)
        }

        let lastSeed = app.buttons["move-seed-2"].firstMatch
        scrollSheet(to: lastSeed, in: app)
        lastSeed.tap()
        XCTAssertTrue(app.buttons["Mover para cima"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Mover para baixo"].exists)
        app.buttons["Mover para cima"].firstMatch.tap()
        for rowText in ["1. pine", "2. elm", "3. acorn"] {
            let row = app.staticTexts[rowText].firstMatch
            scrollSheet(to: row, in: app)
            XCTAssertTrue(row.exists)
        }

        tapButton("save", in: app)
        XCTAssertTrue(app.textFields["seed-name"].firstMatch.waitForNonExistence(timeout: 8))

        app.terminate()
        app = launchClean()
        openSeeds(in: app)
        for rowText in ["1. pine", "2. elm", "3. acorn"] {
            let row = app.staticTexts[rowText].firstMatch
            scrollSheet(to: row, in: app)
            XCTAssertTrue(row.exists)
        }

        for name in ["elm", "acorn"] {
            let remove = app.buttons["Remover \(name)"].firstMatch
            scrollSheet(to: remove, in: app)
            remove.tap()
            XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        }
        XCTAssertFalse(app.buttons["move-seed-0"].exists)
        restoreDefaultSeeds(in: app)

        openKeys(in: app)
        restoreDefaultKeys(in: app)

        let firstKey = app.buttons["move-Escape"].firstMatch
        let secondKey = app.buttons["move-Paste"].firstMatch
        scrollSheet(to: firstKey, in: app, down: false)
        firstKey.tap()
        XCTAssertTrue(app.buttons["Mover para baixo"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Mover para cima"].exists)
        app.buttons["Mover para baixo"].firstMatch.tap()
        scrollSheet(to: firstKey, in: app)
        XCTAssertTrue(secondKey.exists && firstKey.exists)
        XCTAssertLessThan(secondKey.frame.midY, firstKey.frame.midY)

        let lastKey = app.buttons["move-PageDown"].firstMatch
        let beforeLastKey = app.buttons["move-PageUp"].firstMatch
        scrollSheet(to: lastKey, in: app)
        lastKey.tap()
        XCTAssertTrue(app.buttons["Mover para cima"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Mover para baixo"].exists)
        app.buttons["Mover para cima"].firstMatch.tap()
        scrollSheet(to: beforeLastKey, in: app)
        XCTAssertTrue(lastKey.exists && beforeLastKey.exists)
        XCTAssertLessThan(lastKey.frame.midY, beforeLastKey.frame.midY)

        tapButton("save", in: app)
        XCTAssertTrue(app.buttons["move-Escape"].firstMatch.waitForNonExistence(timeout: 8))

        app.terminate()
        app = launchClean()
        openKeys(in: app)
        scrollSheet(to: firstKey, in: app, down: false)
        XCTAssertTrue(secondKey.exists && firstKey.exists)
        XCTAssertLessThan(secondKey.frame.midY, firstKey.frame.midY)
        scrollSheet(to: beforeLastKey, in: app)
        XCTAssertTrue(lastKey.exists && beforeLastKey.exists)
        XCTAssertLessThan(lastKey.frame.midY, beforeLastKey.frame.midY)

        restoreDefaultKeys(in: app)
        tapButton("save", in: app)
        XCTAssertTrue(app.buttons["move-Escape"].firstMatch.waitForNonExistence(timeout: 8))
        app.terminate()
    }

    /// The new order stays in the sheet when the device refuses to write it, and is saved when it accepts.
    @MainActor
    func testReorderedSeedsSurviveAFailedSave() throws {
        let preferences = try AppPreferences()
        addTeardownBlock { try preferences.release() }
        var app = launchClean()
        openSeeds(in: app)
        // Saved here, so that there is a file to lock.
        restoreDefaultSeeds(in: app)
        let saved = try preferences.read("seeds")
        openSeeds(in: app)
        let first = app.buttons["move-seed-0"].firstMatch
        scrollSheet(to: first, in: app)
        first.tap()
        let down = app.buttons["Mover para baixo"].firstMatch
        XCTAssertTrue(down.waitForExistence(timeout: 5))
        down.tap()

        try preferences.lockSeeds(true)
        tapButton("save", in: app)
        let warning = app.staticTexts["Não foi possível salvar as máquinas de consulta. Sua edição continua aqui."].firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 8))
        for rowText in ["1. pine", "2. acorn", "3. elm"] {
            let row = app.staticTexts[rowText].firstMatch
            scrollSheet(to: row, in: app)
        }
        XCTAssertEqual(try preferences.read("seeds"), saved)

        try preferences.lockSeeds(false)
        tapButton("save", in: app)
        XCTAssertTrue(app.textFields["seed-name"].firstMatch.waitForNonExistence(timeout: 8))
        app.terminate()
        app = launchClean()
        openSeeds(in: app)
        for rowText in ["1. pine", "2. acorn", "3. elm"] {
            let row = app.staticTexts[rowText].firstMatch
            scrollSheet(to: row, in: app)
        }
        restoreDefaultSeeds(in: app)
        app.terminate()
    }

    /// Covers visibility in place, preview, Arrows as a single choice, last-key lock and restore defaults.
    /// Drag-by-handle is not exercised here.
    @MainActor
    func testExtraKeysVisibilityLockAndRestore() {
        var app = launchClean()
        openKeys(in: app)
        restoreDefaultKeys(in: app)
        checkRestore(enabled: false, in: app)

        let arrowCaps = ["Seta para a esquerda", "Seta para cima", "Seta para baixo", "Seta para a direita"]
        for cap in arrowCaps {
            XCTAssertTrue(app.staticTexts[cap].firstMatch.exists, "Missing arrow preview \(cap)")
        }

        let arrowsSwitch = app.switches["Setas"].firstMatch
        scrollSheet(to: arrowsSwitch, in: app)
        XCTAssertEqual(app.switches.matching(NSPredicate(format: "label == 'Setas'")).count, 1)
        XCTAssertEqual(arrowsSwitch.value as? String, "1")
        toggleSwitch(arrowsSwitch)
        XCTAssertEqual(arrowsSwitch.value as? String, "0")

        let tabMove = app.buttons["move-Tab"].firstMatch
        let arrowsMove = app.buttons["move-Arrows"].firstMatch
        let pipeMove = app.buttons["move-Pipe"].firstMatch
        scrollSheet(to: pipeMove, in: app)
        XCTAssertTrue(tabMove.exists && arrowsMove.exists && pipeMove.exists)
        XCTAssertLessThan(tabMove.frame.midY, arrowsMove.frame.midY)
        XCTAssertLessThan(arrowsMove.frame.midY, pipeMove.frame.midY)

        scrollSheet(to: app.switches["Mostrar com teclado físico"].firstMatch, in: app, down: false)
        for cap in arrowCaps {
            XCTAssertTrue(app.staticTexts[cap].firstMatch.waitForNonExistence(timeout: 5), "Arrow preview remained: \(cap)")
        }

        scrollSheet(to: arrowsSwitch, in: app)
        toggleSwitch(arrowsSwitch)
        XCTAssertEqual(arrowsSwitch.value as? String, "1")
        scrollSheet(to: app.switches["Mostrar com teclado físico"].firstMatch, in: app, down: false)
        for cap in arrowCaps {
            XCTAssertTrue(app.staticTexts[cap].firstMatch.waitForExistence(timeout: 5), "Arrow preview did not return: \(cap)")
        }

        let toHide = ["Colar", "Ctrl", "Alt", "Tab", "Setas", "Barra vertical", "Barra", "Hífen", "Til", "Home", "End", "PgUp", "PgDn"]
        for title in toHide {
            let item = app.switches[title].firstMatch
            scrollSheet(to: item, in: app)
            toggleSwitch(item)
            XCTAssertEqual(item.value as? String, "0", "Failed to hide \(title)")
        }

        let footer = app.staticTexts["Escolha as teclas mostradas sob o terminal e arraste para mudar a ordem. Vale para todas as sessões."].firstMatch
        scrollSheet(to: footer, in: app)
        XCTAssertTrue(footer.exists)

        let escape = app.switches["Esc"].firstMatch
        scrollSheet(to: escape, in: app, down: false)
        XCTAssertEqual(escape.value as? String, "1")
        XCTAssertFalse(escape.isEnabled)
        let lockReason = app.staticTexts["Pelo menos uma tecla fica visível"].firstMatch
        XCTAssertTrue(lockReason.waitForExistence(timeout: 5))
        toggleSwitch(escape)
        XCTAssertEqual(escape.value as? String, "1")

        let physical = app.switches["Mostrar com teclado físico"].firstMatch
        scrollSheet(to: physical, in: app, down: false)
        toggleSwitch(physical)
        XCTAssertEqual(physical.value as? String, "1")
        checkRestore(enabled: true, in: app)
        let moveEscape = app.buttons["move-Escape"].firstMatch
        scrollSheet(to: moveEscape, in: app)
        moveEscape.tap()
        tapButton("Mover para baixo", in: app)

        restoreDefaultKeys(in: app)
        checkRestore(enabled: false, in: app)
        XCTAssertTrue(lockReason.waitForNonExistence(timeout: 5))
        XCTAssertEqual(physical.value as? String, "0")
        let movePaste = app.buttons["move-Paste"].firstMatch
        scrollSheet(to: movePaste, in: app)
        XCTAssertTrue(escape.isEnabled)
        XCTAssertEqual(escape.value as? String, "1")
        XCTAssertEqual(app.switches["Colar"].firstMatch.value as? String, "1")
        XCTAssertTrue(moveEscape.exists && movePaste.exists)
        XCTAssertLessThan(moveEscape.frame.midY, movePaste.frame.midY)
        scrollSheet(to: physical, in: app, down: false)
        for cap in arrowCaps {
            XCTAssertTrue(app.staticTexts[cap].firstMatch.waitForExistence(timeout: 5))
        }

        let alt = app.switches["Alt"].firstMatch
        scrollSheet(to: alt, in: app)
        toggleSwitch(alt)
        XCTAssertEqual(alt.value as? String, "0")
        // Hiding one key alone is already something to restore.
        checkRestore(enabled: true, in: app)
        // Only the physical keyboard differs from the default.
        scrollSheet(to: alt, in: app)
        toggleSwitch(alt)
        checkRestore(enabled: false, in: app)
        scrollSheet(to: physical, in: app, down: false)
        toggleSwitch(physical)
        checkRestore(enabled: true, in: app)
        scrollSheet(to: physical, in: app, down: false)
        toggleSwitch(physical)
        scrollSheet(to: alt, in: app)
        toggleSwitch(alt)
        XCTAssertEqual(alt.value as? String, "0")
        tapButton("save", in: app)
        XCTAssertTrue(moveEscape.waitForNonExistence(timeout: 8))

        app.terminate()
        app = launchClean()
        openKeys(in: app)
        scrollSheet(to: alt, in: app)
        XCTAssertEqual(alt.value as? String, "0")

        restoreDefaultKeys(in: app)
        tapButton("save", in: app)
        XCTAssertTrue(moveEscape.waitForNonExistence(timeout: 8))
        app.terminate()
    }

    /// Back, Continuar editando and Descartar in Máquinas de consulta and in Teclas extras.
    @MainActor
    func testDiscardAsksOnEveryPreferenceSheet() {
        let app = launchClean()
        openSeeds(in: app)
        ensureDefaultSeeds(in: app)
        let field = app.textFields["seed-name"].firstMatch

        // Nothing changed: the Back of the system, without a question.
        XCTAssertFalse(app.buttons["leave"].exists)
        app.navigationBars.containing(.button, identifier: "save").buttons.firstMatch.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        tapButton("edit-seeds", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 8))

        addSeed("box-1", in: app)
        let added = app.staticTexts["4. box-1"].firstMatch
        scrollSheet(to: added, in: app)
        swipeSheetDown(in: app)
        XCTAssertTrue(added.exists, "The sheet closed with a change in it")
        answerDiscard("Continuar editando", in: app)
        scrollSheet(to: added, in: app)
        answerDiscard("Descartar", in: app)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        tapButton("edit-seeds", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertFalse(added.exists)
        app.navigationBars.containing(.button, identifier: "save").buttons.firstMatch.tap()

        tapButton("edit-keys", in: app)
        XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout: 8))
        restoreDefaultKeys(in: app)
        tapButton("save", in: app)
        openKeys(in: app)
        let alt = app.switches["Alt"].firstMatch
        scrollSheet(to: alt, in: app)
        toggleSwitch(alt)
        XCTAssertEqual(alt.value as? String, "0")
        answerDiscard("Continuar editando", in: app)
        XCTAssertEqual(alt.value as? String, "0")
        answerDiscard("Descartar", in: app)
        XCTAssertTrue(alt.waitForNonExistence(timeout: 8))
        tapButton("edit-keys", in: app)
        scrollSheet(to: alt, in: app)
        XCTAssertEqual(alt.value as? String, "1")
        app.terminate()
    }

    @MainActor
    private func answerDiscard(_ answer: String, in app: XCUIApplication, line: UInt = #line) {
        tapButton("leave", in: app, line: line)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts["Descartar as alterações?"].waitForExistence(timeout: 5), line: line)
        alert.buttons[answer].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5), line: line)
    }

    @MainActor
    private func swipeSheetDown(in app: XCUIApplication) {
        let bar = app.navigationBars.containing(.button, identifier: "leave").firstMatch
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: end)
    }

    /// The handle of the system, held at an edge until the list scrolls under it. Each drag goes to a row
    /// that was out of sight before it.
    @MainActor
    func testHandleDragScrollsAtTheEdge() {
        var app = XCUIApplication()
        defer { XCUIDevice.shared.orientation = .portrait }
        func relaunch() {
            app.terminate()
            app = launchClean()
            // A form sheet of the iPad in portrait may show every row, and then nothing has to scroll.
            if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        }
        func inSight(_ element: XCUIElement) -> Bool { element.exists && element.isHittable }

        relaunch()
        openKeys(in: app)
        restoreDefaultKeys(in: app)
        var escape: XCUIElement { app.buttons["move-Escape"].firstMatch }
        var paste: XCUIElement { app.buttons["move-Paste"].firstMatch }
        var last: XCUIElement { app.buttons["move-PageDown"].firstMatch }
        scrollSheet(to: escape, in: app)
        XCTAssertFalse(inSight(last), "Every key fits, nothing to scroll")
        drag("move-Escape", toBottom: true, in: app)
        XCTAssertTrue(inSight(escape) && last.exists, "The list did not scroll to the end")
        XCTAssertLessThan(last.frame.midY, escape.frame.midY)
        tapButton("save", in: app)
        XCTAssertTrue(escape.waitForNonExistence(timeout: 8))

        relaunch()
        openKeys(in: app)
        scrollSheet(to: escape, in: app)
        XCTAssertLessThan(last.frame.midY, escape.frame.midY)
        XCTAssertFalse(inSight(paste), "The top is already in sight")
        drag("move-Escape", toBottom: false, in: app)
        XCTAssertTrue(inSight(escape) && paste.exists, "The list did not scroll back")
        XCTAssertLessThan(escape.frame.midY, paste.frame.midY)
        restoreDefaultKeys(in: app)
        tapButton("save", in: app)
        XCTAssertTrue(escape.waitForNonExistence(timeout: 8))

        openSeeds(in: app)
        ensureDefaultSeeds(in: app)
        for index in 1...12 { addSeed("box-\(index)", in: app) }
        // With a change in the sheet, the drag that sends the keyboard away does not close it.
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        scrollSheet(to: app.buttons["move-seed-0"].firstMatch, in: app, down: false)
        XCTAssertFalse(inSight(app.staticTexts["15. box-12"].firstMatch), "Every Machine fits, nothing to scroll")
        drag("move-seed-0", toBottom: true, in: app)
        let moved = app.staticTexts["15. acorn"].firstMatch
        XCTAssertTrue(moved.waitForExistence(timeout: 5), "acorn did not reach the end")
        tapButton("save", in: app)
        XCTAssertTrue(app.textFields["seed-name"].firstMatch.waitForNonExistence(timeout: 8))

        relaunch()
        openSeeds(in: app)
        scrollSheet(to: app.staticTexts["15. acorn"].firstMatch, in: app)
        restoreDefaultSeeds(in: app)
        app.terminate()
    }

    @MainActor
    private func drag(_ identifier: String, toBottom: Bool, in app: XCUIApplication, line: UInt = #line) {
        let cell = app.cells.containing(.button, identifier: identifier).firstMatch
        let list = app.collectionViews.containing(.button, identifier: identifier).firstMatch
        XCTAssertTrue(cell.exists && list.exists, "No row to drag", line: line)
        // The handle is at the trailing edge of the row.
        let handle = cell.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -24, dy: 0))
        let bar = app.navigationBars.containing(.button, identifier: "save").firstMatch
        let y = toBottom ? min(list.frame.maxY, app.frame.maxY - 34) - 8 : max(list.frame.minY, bar.frame.maxY) + 8
        let end = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: handle.screenPoint.x - app.frame.minX, dy: y - app.frame.minY))
        handle.press(forDuration: 0.5, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 5)
    }

    @MainActor
    private func launchClean() -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = []
        app.launchEnvironment = [:]
        app.launch()
        let settings = app.buttons["settings"].firstMatch
        expectation(for: NSPredicate(format: "exists == true AND isEnabled == true"), evaluatedWith: settings)
        waitForExpectations(timeout: 12)
        return app
    }

    @MainActor
    private func tapButton(_ id: String, in app: XCUIApplication, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 8), "Missing button \(id)", line: line)
        button.tap()
    }

    @MainActor
    private func openSeeds(in app: XCUIApplication, line: UInt = #line) {
        tapButton("settings", in: app, line: line)
        tapButton("edit-seeds", in: app, line: line)
        XCTAssertTrue(app.textFields["seed-name"].firstMatch.waitForExistence(timeout: 8), line: line)
    }

    @MainActor
    private func openKeys(in app: XCUIApplication, line: UInt = #line) {
        tapButton("settings", in: app, line: line)
        tapButton("edit-keys", in: app, line: line)
        XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout: 8), line: line)
    }

    @MainActor
    private func addSeed(_ entry: String, in app: XCUIApplication, line: UInt = #line) {
        let field = app.textFields["seed-name"].firstMatch
        let addButton = app.buttons["Adicionar"].firstMatch
        scrollSheet(to: field, in: app, down: false, line: line)
        field.tap()
        field.typeText(entry)
        XCTAssertFalse(app.staticTexts["seed-error"].exists, "Unexpected seed error for \(entry)", line: line)
        XCTAssertTrue(addButton.isEnabled, "Adicionar disabled for \(entry)", line: line)
        addButton.tap()
    }

    @MainActor
    private func removeAllSeeds(in app: XCUIApplication, line: UInt = #line) {
        let query = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remover '"))
        for _ in 0..<20 {
            if !query.firstMatch.exists {
                let empty = app.staticTexts["Nenhuma máquina de consulta configurada."].firstMatch
                if empty.exists { break }
                let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52))
                let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
                low.press(forDuration: 0.05, thenDragTo: high, withVelocity: XCUIGestureVelocity(rawValue: 600), thenHoldForDuration: 0.1)
                if !query.firstMatch.exists { break }
            }
            let button = query.firstMatch
            scrollSheet(to: button, in: app, line: line)
            let label = button.label
            button.tap()
            XCTAssertTrue(app.buttons[label].firstMatch.waitForNonExistence(timeout: 5), line: line)
        }
    }

    @MainActor
    private func ensureDefaultSeeds(in app: XCUIApplication, line: UInt = #line) {
        let expected = ["1. acorn", "2. pine", "3. elm"]
        if expected.allSatisfy({ app.staticTexts[$0].firstMatch.exists }) &&
            !app.buttons["move-seed-3"].exists {
            return
        }
        restoreDefaultSeeds(in: app, line: line)
        openSeeds(in: app, line: line)
    }

    @MainActor
    private func restoreDefaultSeeds(in app: XCUIApplication, line: UInt = #line) {
        removeAllSeeds(in: app, line: line)
        for name in ["acorn", "pine", "elm"] {
            addSeed(name, in: app, line: line)
        }
        tapButton("save", in: app, line: line)
        XCTAssertTrue(app.textFields["seed-name"].firstMatch.waitForNonExistence(timeout: 8), line: line)
    }

    @MainActor
    private func restoreDefaultKeys(in app: XCUIApplication, line: UInt = #line) {
        let more = app.buttons["Mais opções"].firstMatch
        scrollSheet(to: more, in: app, down: false, line: line)
        more.tap()
        let restore = app.buttons["Restaurar padrão"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 8), line: line)
        // Already the default: a touch outside only closes the menu.
        if restore.isEnabled { restore.tap() }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap() }
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5), line: line)
    }

    @MainActor
    private func checkRestore(enabled: Bool, in app: XCUIApplication, line: UInt = #line) {
        let more = app.buttons["Mais opções"].firstMatch
        scrollSheet(to: more, in: app, down: false, line: line)
        more.tap()
        let restore = app.buttons["Restaurar padrão"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 8), line: line)
        XCTAssertEqual(restore.isEnabled, enabled, line: line)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5), line: line)
    }

    @MainActor
    private func toggleSwitch(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }

    @MainActor
    private func scrollSheet(to element: XCUIElement, in app: XCUIApplication, down: Bool = true, line: UInt = #line) {
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.54))
        let slow = XCUIGestureVelocity(rawValue: 600)
        for _ in 0..<24 where !element.exists || !element.isHittable {
            (down ? low : high).press(forDuration: 0.05, thenDragTo: down ? high : low, withVelocity: slow, thenHoldForDuration: 0.1)
        }
        if !element.exists || !element.isHittable {
            for _ in 0..<24 where !element.exists || !element.isHittable {
                (down ? high : low).press(forDuration: 0.05, thenDragTo: down ? low : high, withVelocity: slow, thenHoldForDuration: 0.1)
            }
        }
        XCTAssertTrue(element.exists && element.isHittable, "Out of reach: \(element)", line: line)
    }
}
