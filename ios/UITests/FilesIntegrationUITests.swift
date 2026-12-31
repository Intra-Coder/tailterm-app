import UIKit
import XCTest

final class FilesIntegrationUITests: XCTestCase {
    private struct PreparationFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    func testOpeningFromRowsLinksAndPath() throws {
        let app = try open()
        defer { app.terminate() }
        openRow("Guia.md", in: app)
        expect(app.staticTexts["Guia da Máquina"])
        let image = app.descendants(matching: .any).matching(identifier: "preview-image")
            .matching(NSPredicate(format: "label == %@", "Paisagem")).firstMatch
        expect(image)
        tap(app.buttons["preview-edit"])
        let text = app.textViews["editor.text"]
        expectText("Guia da Máquina", in: text)
        tap(app.buttons["editor.menu"])
        tap(app.buttons["editor.preview"])
        expect(app.staticTexts["Guia da Máquina"])
        shot(app, "markdown")
        tap(app.buttons["editor.close"])

        openRow("Atalho", in: app)
        expect(app.staticTexts["editor.name"])
        XCTAssertEqual(app.staticTexts["editor.name"].label, "Atalho")
        expectText("Texto de exemplo.", in: text)
        tap(app.buttons["editor.close"])
        tap(app.buttons["edit-path"])
        let path = app.textFields["files-path"]
        expect(path)
        let pdfPath = "/demo/Exemplos/Guia.pdf"
        path.typeText(pdfPath)
        XCTAssertEqual(path.value as? String, pdfPath)
        path.typeText("\n")
        expect(app.descendants(matching: .any)["transfer-pdf"])
        XCTAssertEqual(app.staticTexts["transfer-name"].label, "Guia.pdf")
        tap(app.buttons["transfer-viewer-back"])
        openRow("Paisagem.png", in: app)
        expect(app.descendants(matching: .any)["transfer-image"])
        XCTAssertEqual(app.staticTexts["transfer-name"].label, "Paisagem.png")
        tap(app.buttons["transfer-viewer-back"])
        openRow("Dados.bin", in: app)
        expect(app.staticTexts["Tipo não suportado"])
        tap(app.buttons["transfer-unsupported-close"])
        expect(row("Guia.md", in: app))
    }

    @MainActor
    func testEditorKeepsTextAcrossPlacementAndAsksBeforeBack() throws {
        let app = try open()
        defer { app.terminate() }
        openRow("Notas.txt", in: app)
        let text = edit(in: app, adding: " Rascunho")
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        let wide = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in window.frame.width > window.frame.height }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [wide], timeout: 8), .completed, "A janela não girou para paisagem.")
        expectText("Rascunho", in: text)
        if UIDevice.current.userInterfaceIdiom == .pad {
            let expand = app.buttons["file-expand"]
            tap(expand)
            wait(expand, for: NSPredicate(format: "label == %@", "Voltar ao painel"))
            expectText("Rascunho", in: text)
        }
        tap(app.buttons["editor.close"])
        expect(app.staticTexts["Salvar as alterações?"])
        shot(app, "unsaved")
        tapNotice("Continuar editando", in: app)
        expectText("Rascunho", in: text)
    }

    @MainActor
    func testDownloadAfterDropUsesTheNewConnection() throws {
        let app = try open()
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
        let app = try open("brisa")
        defer { app.terminate() }
        openRow("Notas.txt", in: app)
        let text = edit(in: app, adding: " Rascunho")
        try TestSignal.send("cut-files")
        tap(app.buttons["file-reconnect"])
        let title = app.staticTexts["sheet-title"].firstMatch
        wait(title, for: NSPredicate(format: "exists == true AND label == %@", "A identidade de brisa mudou"))
        expect(app.descendants(matching: .any)["fingerprint"].firstMatch)
        shot(app, "identity-change")
        let close = app.buttons["mismatch-close"]
        tap(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 12), "O aviso de identidade continuou aberto.")
        XCTAssertTrue(text.waitForNonExistence(timeout: 10), "O Editor continuou aberto após a troca de identidade.")
        tap(app.buttons["transfer-close"])
        let kept = app.staticTexts["files-return-notice"]
        expect(kept)
        XCTAssertEqual(kept.label, "Uma cópia de Notas.txt ficou neste aparelho.")
    }

    @MainActor
    func testSavePersistsOnTheMachine() throws {
        let app = try open()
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
    func testSaveConflictWaitsForExplicitOverwrite() throws {
        let app = try open()
        defer { app.terminate() }
        openRow("Conflito.txt", in: app)
        let text = edit(in: app, adding: " Versão escolhida")
        save(in: app)
        expect(app.staticTexts["O arquivo mudou na máquina"])
        expectStatus("Não salvo", in: app)
        shot(app, "file-conflict")

        tapNotice("Sobrescrever", in: app)
        expect(app.staticTexts["Substituir a versão da Máquina?"])
        tap(app.buttons["file-overwrite-confirm"])
        expectStatus("Salvo", in: app)
        tap(app.buttons["editor.close"])
        openRow("Conflito.txt", in: app)
        expectText("Versão escolhida", in: text)
    }

    @MainActor
    func testSaveRefusesTheRemoteLock() throws {
        let app = try open()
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
        expect(app.staticTexts["Salvar as alterações?"])
        tapNotice("Descartar", in: app)
        openRow("Notas.txt", in: app)
        expectText("Texto com trava.", in: text)
        XCTAssertFalse((text.value as? String)?.contains("Texto sob trava") == true)
    }

    @MainActor
    func testDropDuringStagingLeavesTheOriginal() throws {
        let app = try open()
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
        expect(app.staticTexts["Salvar as alterações?"])
        tapNotice("Descartar", in: app)
        openRow("Notas.txt", in: app)
        expectText("linha de exemplo", in: text)
        XCTAssertFalse((text.value as? String)?.contains("Texto durante o envio") == true)
    }

    @MainActor
    func testUnknownPublicationIsVerifiedAfterRelaunch() throws {
        let app = try open()
        openRow("Interromper.txt", in: app)
        let text = edit(in: app, adding: " Texto sem resposta")
        save(in: app)
        expectNotice("Não sabemos se Interromper.txt foi salvo", status: "Não confirmado", in: app)
        shot(app, "file-unconfirmed")
        dismissNotice(in: app)
        expectText("Texto sem resposta", in: text)
        app.terminate()

        let reopened = try open()
        defer { reopened.terminate() }
        openRow("Interromper.txt", in: reopened)
        let recovered = reopened.textViews["editor.text"]
        expectText("Texto sem resposta", in: recovered)
        expectNotice("Não sabemos se Interromper.txt foi salvo", status: "Não confirmado", in: reopened)
        tapNotice("editor.verify", in: reopened)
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
    private func tapNotice(_ id: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        let notices = app.scrollViews["editor.notices"].firstMatch
        for _ in 0..<2 where notices.exists {
            if button.exists && button.isHittable { break }
            notices.swipeUp()
        }
        for _ in 0..<2 where notices.exists {
            if button.exists && button.isHittable { break }
            notices.swipeDown()
        }
        tap(button, file: file, line: line)
    }

    @MainActor
    private func dismissNotice(in app: XCUIApplication) {
        let close = app.buttons["Voltar ao editor"]
        if close.exists {
            tap(close)
            XCTAssertTrue(close.waitForNonExistence(timeout: 12), "A folha de aviso do Editor continuou aberta.")
        }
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
    private func open(_ machine: String = "aurora") throws -> XCUIApplication {
        continueAfterFailure = false
        guard let ports = try? JSONDecoder().decode([String: UInt16].self, from: Data(TestSignal.ports.utf8)) else {
            throw PreparationFailure(message: "Faltam as portas do servidor SSH de teste.")
        }
        let server = machine == "brisa" ? "files-changing" : "open"
        guard let port = ports[server], port > 0 else {
            throw PreparationFailure(message: "Falta a porta do servidor SSH de teste para \(machine).")
        }

        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-test-files-server"]
        app.launchEnvironment = ["TAILTERM_TEST_PORTS": TestSignal.ports, "TAILTERM_STILLNESS": "manual"]
        // Release only the stillness check. The real button still accepts the host key.
        let channel = TestSignal.channel(for: app)
        app.launch()
        var prepared = false
        defer { if !prepared { app.terminate() } }

        let actions = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "machine-actions", "Ações de " + machine
        )).firstMatch
        try prepare(actions, "O servidor de teste não mostrou Ações de \(machine) na lista.", timeout: 8)

        let browse = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "browse-files", "Arquivos")).firstMatch
        try prepare(browse, "O menu Ações de \(machine) não ofereceu Arquivos.", timeout: 12)

        let trust = app.buttons["identity-trust"].firstMatch
        let examples = row("Exemplos", in: app)
        let folderOrError = "(identifier == %@ AND label BEGINSWITH %@) OR identifier IN %@"
        let outcomes = ["files-error", "mismatch-close", "approval-open"]
        let connection = app.descendants(matching: .any)
        let questionOrFolder = connection.matching(NSPredicate(
            format: folderOrError, argumentArray: ["file-row", "Exemplos, pasta,", outcomes + ["identity-trust"]]
        )).firstMatch
        // Share the original six seconds for the question and twelve for the listing.
        let deadline = Date().addingTimeInterval(6 + 12)
        guard questionOrFolder.waitForExistence(timeout: 12) else {
            throw PreparationFailure(message: "Arquivos de \(machine) não mostrou Exemplos, uma pergunta de identidade ou um erro.")
        }
        if trust.exists {
            TestSignal.post("identity-still", on: channel)
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "sample-ready"), object: trust)
            let result = XCTWaiter.wait(for: [ready], timeout: max(0, min(5, deadline.timeIntervalSinceNow)))
            guard result == .completed else {
                throw PreparationFailure(message: "A pergunta de identidade de \(machine) não ficou pronta para confiar.")
            }
            try prepare(trust, "Confiar e conectar ficou indisponível para \(machine).", timeout: 0)
        }

        let folder = connection.matching(NSPredicate(
            format: folderOrError, argumentArray: ["file-row", "Exemplos, pasta,", outcomes]
        )).firstMatch
        guard folder.waitForExistence(timeout: max(0, min(12, deadline.timeIntervalSinceNow))), examples.exists else {
            let problem = switch folder.exists ? folder.identifier : "" {
            case "mismatch-close": "Arquivos recusou a identidade de \(machine) na preparação."
            case "approval-open": "Arquivos de \(machine) pediu aprovação na preparação."
            case "files-error": "Arquivos de \(machine) mostrou um erro antes de listar Exemplos."
            default: "Arquivos de \(machine) não listou a pasta Exemplos."
            }
            throw PreparationFailure(message: problem)
        }
        try prepare(examples, "A pasta Exemplos apareceu mas não pôde ser aberta.", timeout: 0)

        let current = app.buttons.matching(identifier: "current-folder")
            .matching(NSPredicate(format: "label == %@", "Exemplos, pasta atual")).firstMatch
        guard current.waitForExistence(timeout: 12) else {
            throw PreparationFailure(message: "Exemplos não virou a pasta atual após o toque.")
        }
        prepared = true
        return app
    }

    @MainActor
    private func prepare(_ button: XCUIElement, _ missing: String, timeout: TimeInterval) throws {
        if timeout > 0 {
            let ready = XCTNSPredicateExpectation(predicate: readyToTap, object: button)
            guard XCTWaiter.wait(for: [ready], timeout: timeout) == .completed else {
                throw PreparationFailure(message: missing)
            }
        } else if !button.exists || !button.isEnabled || !button.isHittable {
            throw PreparationFailure(message: missing)
        }
        button.tap()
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
        tap(entry, file: file, line: line)
    }

    @MainActor
    private func row(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@", "file-row", name + ",")).firstMatch
    }

    @MainActor
    private func expect(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 12), file: file, line: line)
    }

    @MainActor
    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        wait(element, for: readyToTap, file: file, line: line)
        element.tap()
    }

    private var readyToTap: NSPredicate {
        NSPredicate(format: "exists == true AND enabled == true AND hittable == true")
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "TTExample-files-integration-" + name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
