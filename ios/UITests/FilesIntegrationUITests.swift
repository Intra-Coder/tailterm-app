import UIKit
import XCTest

final class FilesIntegrationUITests: XCTestCase {
    @MainActor
    func testOpeningFromRowsLinksAndPath() {
        let app = open()
        defer { app.terminate() }
        tap(row("Guia.md", in: app))
        expect(app.staticTexts["Guia da Máquina"])
        let image = app.descendants(matching: .any).matching(identifier: "preview-image")
            .matching(NSPredicate(format: "label == %@", "Paisagem")).firstMatch
        expect(image)
        tap(app.buttons["preview-edit"])
        let text = app.textViews["editor.text"]
        expect(text)
        XCTAssertTrue((text.value as? String)?.contains("Guia da Máquina") == true)
        tap(app.buttons["editor.menu"])
        tap(app.buttons["editor.preview"])
        expect(app.staticTexts["Guia da Máquina"])
        shot(app, "markdown")
        tap(app.buttons["editor.close"])

        tap(row("Atalho", in: app))
        expect(app.staticTexts["editor.name"])
        XCTAssertTrue((text.value as? String)?.contains("Texto de exemplo.") == true)
        tap(app.buttons["editor.close"])
        tap(app.buttons["edit-path"])
        let path = app.textFields["files-path"]
        expect(path)
        path.typeText("/demo/Exemplos/Guia.pdf\n")
        expect(app.descendants(matching: .any)["transfer-pdf"])
        tap(app.buttons["transfer-viewer-back"])
        tap(row("Paisagem.png", in: app))
        expect(app.descendants(matching: .any)["transfer-image"])
        tap(app.buttons["transfer-viewer-back"])
        tap(row("Dados.bin", in: app))
        expect(app.staticTexts["Tipo não suportado"])
        tap(app.buttons["transfer-unsupported-close"])
        expect(row("Guia.md", in: app))
    }

    @MainActor
    func testEditorKeepsTextAcrossPlacementAndAsksBeforeBack() {
        let app = open()
        defer { app.terminate() }
        tap(row("Notas.txt", in: app))
        let text = app.textViews["editor.text"]
        expect(text)
        text.tap()
        text.typeText(" Rascunho")
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(text)
        XCTAssertTrue((text.value as? String)?.contains("Rascunho") == true)
        if UIDevice.current.userInterfaceIdiom == .pad {
            let expand = app.buttons["file-expand"]
            expect(expand)
            tap(expand)
            expect(text)
            XCTAssertTrue((text.value as? String)?.contains("Rascunho") == true)
        }
        tap(app.buttons["editor.close"])
        expect(app.buttons["Continuar editando"])
        shot(app, "unsaved")
        tap(app.buttons["Continuar editando"])
        XCTAssertTrue((text.value as? String)?.contains("Rascunho") == true)
    }

    @MainActor
    func testDownloadAfterDropUsesTheNewConnection() {
        let app = open()
        defer { app.terminate() }
        tap(row("Queda.png", in: app))
        let failure = app.descendants(matching: .any)["transfer-error"]
        expect(failure)
        XCTAssertTrue(failure.label.contains("A conexão caiu"))
        shot(app, "download-drop")
        tap(app.buttons["transfer-retry"])
        expect(app.descendants(matching: .any)["transfer-image"])
        tap(app.buttons["transfer-viewer-back"])
        expect(row("Queda.png", in: app))
    }

    @MainActor
    func testChangedIdentityEndsTheFileAndKeepsTheDraft() throws {
        let app = open("brisa")
        defer { app.terminate() }
        tap(row("Notas.txt", in: app))
        let text = app.textViews["editor.text"]
        expect(text)
        text.tap()
        text.typeText(" Rascunho")
        try TestSignal.send("cut-files")
        tap(app.buttons["file-reconnect"])
        expect(app.descendants(matching: .any)["fingerprint"].firstMatch)
        XCTAssertTrue(text.waitForNonExistence(timeout: 10))
        shot(app, "identity-change")
        tap(app.buttons["mismatch-close"])
        tap(app.buttons["transfer-close"])
        let kept = app.staticTexts["files-return-notice"]
        expect(kept)
        XCTAssertEqual(kept.label, "Uma cópia de Notas.txt ficou neste aparelho.")
    }

    @MainActor
    private func open(_ machine: String = "aurora") -> XCUIApplication {
        continueAfterFailure = false
        XCTAssertFalse(TestSignal.ports.isEmpty)
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-test-files-server"]
        app.launchEnvironment = ["TAILTERM_TEST_PORTS": TestSignal.ports]
        app.launch()

        let actions = app.buttons["actions-" + machine].firstMatch
        if !actions.waitForExistence(timeout: 8) {
            tap(app.buttons["add-machine"])
            let name = app.textFields["manual-address"]
            expect(name)
            name.tap()
            name.typeText(machine)
            tap(app.buttons["save"].firstMatch)
        }
        tap(actions)
        tap(app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "browse-files", "Arquivos")).firstMatch)
        let trust = app.buttons["identity-trust"].firstMatch
        let examples = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Exemplos,")).firstMatch
        if !examples.exists, trust.waitForExistence(timeout: 6) { tap(trust) }
        tap(examples)
        return app
    }

    @MainActor
    private func row(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ",")).firstMatch
    }

    @MainActor
    private func expect(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 12), file: file, line: line)
    }

    @MainActor
    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        expect(element, file: file, line: line)
        XCTAssertTrue(element.isHittable, file: file, line: line)
        element.tap()
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "TTExample-files-integration-" + name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
