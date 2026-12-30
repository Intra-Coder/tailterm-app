import UIKit
import XCTest

final class FilesIntegrationUITests: XCTestCase {
    @MainActor
    func testOpeningFromRowsLinksAndPath() {
        let app = open()
        defer { app.terminate() }
        openRow("Guia.md", in: app)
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

        openRow("Atalho", in: app)
        expect(app.staticTexts["editor.name"])
        XCTAssertTrue((text.value as? String)?.contains("Texto de exemplo.") == true)
        tap(app.buttons["editor.close"])
        tap(app.buttons["edit-path"])
        let path = app.textFields["files-path"]
        expect(path)
        path.typeText("/demo/Exemplos/Guia.pdf\n")
        expect(app.descendants(matching: .any)["transfer-pdf"])
        tap(app.buttons["transfer-viewer-back"])
        openRow("Paisagem.png", in: app)
        expect(app.descendants(matching: .any)["transfer-image"])
        tap(app.buttons["transfer-viewer-back"])
        openRow("Dados.bin", in: app)
        expect(app.staticTexts["Tipo não suportado"])
        tap(app.buttons["transfer-unsupported-close"])
        expect(row("Guia.md", in: app))
    }

    @MainActor
    func testEditorKeepsTextAcrossPlacementAndAsksBeforeBack() {
        let app = open()
        defer { app.terminate() }
        openRow("Notas.txt", in: app)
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
        openRow("Queda.png", in: app)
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
        openRow("Notas.txt", in: app)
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
    func testSavePersistsOnTheMachine() {
        let app = open()
        defer { app.terminate() }
        openRow("Publicar.txt", in: app)
        let text = edit(in: app, adding: " Texto publicado")
        save(in: app)
        expectStatus("Salvo", in: app)
        shot(app, "file-saved")

        tap(app.buttons["editor.close"])
        openRow("Publicar.txt", in: app)
        expectText("Texto publicado", in: text)
        expectStatus("Salvo", in: app)
    }

    @MainActor
    func testSaveConflictWaitsForExplicitOverwrite() {
        let app = open()
        defer { app.terminate() }
        openRow("Conflito.txt", in: app)
        let text = edit(in: app, adding: " Versão escolhida")
        save(in: app)
        expect(app.staticTexts["O arquivo mudou na máquina"])
        expectStatus("Não salvo", in: app)
        shot(app, "file-conflict")

        tap(app.buttons["Sobrescrever"])
        tap(app.buttons["file-overwrite-confirm"])
        expectStatus("Salvo", in: app)
        tap(app.buttons["editor.close"])
        openRow("Conflito.txt", in: app)
        expectText("Versão escolhida", in: text)
    }

    @MainActor
    func testSaveRefusesTheRemoteLock() {
        let app = open()
        defer { app.terminate() }
        openRow("Ocupada", in: app)
        openRow("Notas.txt", in: app)
        let text = edit(in: app, adding: " Texto sob trava")
        save(in: app)
        expectNotice("Outro salvamento reservou", status: "Não salvo", in: app)
        shot(app, "file-locked")
        dismissNotice(in: app)
        expectText("Texto sob trava", in: text)

        tap(app.buttons["editor.close"])
        tap(app.buttons["Descartar"])
        openRow("Notas.txt", in: app)
        expectText("Texto com trava.", in: text)
        XCTAssertFalse((text.value as? String)?.contains("Texto sob trava") == true)
    }

    @MainActor
    func testDropDuringStagingLeavesTheOriginal() {
        let app = open()
        defer { app.terminate() }
        openRow("Envio", in: app)
        openRow("Notas.txt", in: app)
        let text = edit(in: app, adding: " Texto durante o envio")
        save(in: app)
        expectNotice("A conexão caiu antes de trocar o arquivo.", status: "Não salvo", in: app)
        XCTAssertFalse(app.buttons["editor.verify"].exists)
        shot(app, "file-staging-drop")
        dismissNotice(in: app)
        expectText("Texto durante o envio", in: text)

        tap(app.buttons["file-reconnect"])
        XCTAssertTrue(app.buttons["file-reconnect"].waitForNonExistence(timeout: 12))
        tap(app.buttons["editor.close"])
        tap(app.buttons["Descartar"])
        openRow("Notas.txt", in: app)
        expectText("linha de exemplo", in: text)
        XCTAssertFalse((text.value as? String)?.contains("Texto durante o envio") == true)
    }

    @MainActor
    func testUnknownPublicationIsVerifiedAfterRelaunch() {
        let app = open()
        openRow("Interromper.txt", in: app)
        let text = edit(in: app, adding: " Texto sem resposta")
        save(in: app)
        expectNotice("Não sabemos se Interromper.txt foi salvo", status: "Não confirmado", in: app)
        shot(app, "file-unconfirmed")
        dismissNotice(in: app)
        expectText("Texto sem resposta", in: text)
        app.terminate()

        let reopened = open()
        defer { reopened.terminate() }
        openRow("Interromper.txt", in: reopened)
        let recovered = reopened.textViews["editor.text"]
        expectText("Texto sem resposta", in: recovered)
        expectNotice("Não sabemos se Interromper.txt foi salvo", status: "Não confirmado", in: reopened)
        tap(reopened.buttons["editor.verify"])
        expect(reopened.staticTexts["Interromper.txt já tem o seu texto"])
        shot(reopened, "file-confirmed")
        dismissNotice(in: reopened)
        expectStatus("Salvo", in: reopened)
    }

    @MainActor
    private func edit(in app: XCUIApplication, adding change: String) -> XCUIElement {
        let text = app.textViews["editor.text"]
        tap(text)
        text.typeText(change)
        expectText(change.trimmingCharacters(in: .whitespaces), in: text)
        return text
    }

    @MainActor
    private func save(in app: XCUIApplication) {
        let button = app.buttons["editor.save"]
        wait(button, for: NSPredicate(format: "exists == true AND enabled == true"))
        tap(button)
    }

    @MainActor
    private func expectNotice(_ label: String, status: String, in app: XCUIApplication) {
        let message = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        let compact = app.buttons["editor.notice.open"]
        let either = app.descendants(matching: .any).matching(NSPredicate(
            format: "(identifier == %@ AND label == %@) OR label BEGINSWITH %@",
            "editor.notice.open", status, label
        )).firstMatch
        expect(either)
        if !message.exists { tap(compact) }
        expect(message)
    }

    @MainActor
    private func dismissNotice(in app: XCUIApplication) {
        let close = app.buttons["Voltar ao editor"]
        if close.exists { tap(close) }
    }

    @MainActor
    private func expectStatus(_ status: String, in app: XCUIApplication) {
        wait(app.staticTexts["editor.status"], for: NSPredicate(format: "exists == true AND label == %@", status))
    }

    @MainActor
    private func expectText(_ expected: String, in element: XCUIElement) {
        wait(element, for: NSPredicate(format: "exists == true AND value CONTAINS %@", expected))
    }

    @MainActor
    private func wait(_ element: XCUIElement, for predicate: NSPredicate, file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 12), .completed, file: file, line: line)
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
    private func openRow(_ name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let list = app.scrollViews["folder-entries"]
        expect(list, file: file, line: line)
        let entry = row(name, in: app)
        for _ in 0..<3 {
            if entry.exists && entry.isHittable { break }
            list.swipeUp()
        }
        for _ in 0..<3 {
            if entry.exists && entry.isHittable { break }
            list.swipeDown()
        }
        wait(entry, for: NSPredicate(format: "exists == true AND enabled == true"), file: file, line: line)
        tap(entry, file: file, line: line)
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
