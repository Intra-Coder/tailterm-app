import UIKit
import XCTest

final class EditorUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()

    @MainActor
    func testOpeningFinishesAndShowsTheFile() {
        launch("slow")
        expect(app.staticTexts["editor.opening"])
        tap("editor.sample.release")
        expect(text)
        expect(app.staticTexts["Salvo"])
        capture("aberto")
    }

    @MainActor
    func testClosingAnOpeningDoesNotWaitForTheMachine() {
        launch("slow")
        expect(app.staticTexts["editor.opening"])
        tap("editor.close")
        expect(app.staticTexts["editor.sample.closed"])
        tap("Abrir novamente")
        expect(app.staticTexts["editor.opening"])
        tap("editor.sample.release")
        expect(text)
    }

    @MainActor
    func testClosingARetryDoesNotWaitForTheMachine() {
        launch("retry")
        tap("editor.retryRead")
        expect(app.staticTexts["editor.opening"])
        tap("editor.close")
        expect(app.staticTexts["editor.sample.closed"])
        tap("Abrir novamente")
        tap("editor.sample.release")
        expect(text)
    }

    @MainActor
    func testSizeAndEncodingHaveDistinctRefusals() {
        launch("large")
        expect(label(containing: "acima do limite de 1 MiB"))
        XCTAssertFalse(text.exists)
        XCTAssertFalse(app.buttons["editor.retryRead"].exists)
        launch("utf8")
        expect(app.staticTexts["Este arquivo não é texto UTF-8 e não pode ser editado aqui."])
        XCTAssertFalse(text.exists)
        XCTAssertFalse(app.buttons["editor.retryRead"].exists)
    }

    @MainActor
    func testPermissionAndMissingFileSayWhy() {
        launch("permission")
        expect(app.staticTexts["O usuário não tem permissão para ler o arquivo."])
        XCTAssertFalse(text.exists)
        launch("missing")
        expect(app.staticTexts["nota.txt não foi encontrado em acorn.example.ts.net."])
        expect(app.buttons["editor.retryRead"])
        XCTAssertFalse(text.exists)
    }

    @MainActor
    func testEditingDuringSaveRemainsUnsavedUntilAnotherSend() {
        launch("saving")
        type("rascunho")
        tap("editor.save")
        expect(app.staticTexts["Salvando…"])
        text.typeText(" depois")
        tap("editor.sample.release")
        expect(app.staticTexts["Não salvo"])
        XCTAssertTrue((text.value as? String)?.contains("rascunho depois") == true)
        tap("editor.save")
        expect(app.staticTexts["Salvo"])
        XCTAssertTrue((text.value as? String)?.contains("rascunho depois") == true)
    }

    @MainActor
    func testClosingWhileSavingAsksAndCanContinue() {
        launch("saving")
        type("rascunho")
        tap("editor.save")
        expect(app.staticTexts["Salvando…"])
        tap("editor.close")
        expect(app.staticTexts["Ainda salvando nota.txt"])
        tap("Continuar aqui")
        tap("editor.sample.release")
        expect(app.staticTexts["Salvo"])
        XCTAssertFalse(app.staticTexts["editor.sample.closed"].exists)
    }

    @MainActor
    func testReservationWaitsWithoutCancelAndShowsTheLock() {
        launch("reservation")
        type("rascunho")
        tap("editor.save")
        expect(app.staticTexts["Esperando a vez de salvar…"])
        XCTAssertFalse(app.buttons["Cancelar"].exists)
        tap("editor.sample.release")
        expect(app.staticTexts["nota.txt não foi salvo"])
        tap("O que fazer")
        expect(app.staticTexts["A pasta continua reservada?"])
        expect(app.staticTexts["/exemplo/.tailterm-lock"])
        tap("Voltar ao editor")
        tap("Tentar de novo")
        expect(app.staticTexts["Salvo"])
    }

    @MainActor
    func testCancelConflictKeepsTheText() {
        launch("conflict")
        type("rascunho")
        tap("editor.save")
        expect(app.staticTexts["O arquivo mudou na máquina"])
        expect(app.buttons["Sobrescrever"])
        tap("Cancelar")
        XCTAssertTrue((text.value as? String)?.contains("rascunho") == true)
        tap("editor.save")
        expect(app.staticTexts["O arquivo mudou na máquina"])
        tap("Sobrescrever")
        expect(app.staticTexts["Salvo"])
    }

    @MainActor
    func testCloseInterruptsReloadAndStillAsksAboutTheText() {
        launch("reload")
        type("rascunho")
        tap("editor.save")
        tap("Recarregar")
        expect(app.staticTexts["Recarregando nota.txt…"].firstMatch)
        tap("editor.close")
        tap("Continuar editando")
        XCTAssertTrue((text.value as? String)?.contains("rascunho") == true)
        tap("editor.sample.release")
        XCTAssertTrue((text.value as? String)?.contains("rascunho") == true)
    }

    @MainActor
    func testUnconfirmedSaveStaysVisibleWhileEditing() {
        launch("checking")
        type("rascunho")
        tap("editor.save")
        expect(app.staticTexts["Não sabemos se nota.txt foi salvo"])
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        tap("Continuar editando")
        expect(app.staticTexts["Último salvamento não confirmado"])
        tap("editor.verify")
        expect(app.staticTexts["Ainda não foi possível confirmar"])
        XCTAssertTrue((text.value as? String)?.contains("rascunho") == true)
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
    }

    @MainActor
    func testBeforeSendDropOffersSaveWithoutVerification() {
        launch("drop")
        type("rascunho")
        tap("editor.save")
        expect(app.staticTexts["nota.txt não foi salvo"])
        XCTAssertFalse(app.buttons["editor.verify"].exists)
        tap("editor.save")
        expect(app.staticTexts["Salvo"])
    }

    @MainActor
    func testIdentityChangeBlocksSavingAndLeavesCopyAvailable() {
        launch("identity")
        type("rascunho")
        tap("editor.save")
        expect(app.staticTexts["A identidade de acorn.example.ts.net mudou"])
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        tap("editor.menu")
        expect(app.buttons["Copiar todo o texto"])
    }

    @MainActor
    func testCopiesAreKeptWhenLeavingWithoutTyping() {
        for (mode, title) in [("copies", "Há duas cópias não salvas de nota.txt"),
                              ("three", "Há 3 cópias não salvas de nota.txt")] {
            launch(mode)
            expect(app.staticTexts[title])
            tap("editor.close")
            expect(app.staticTexts["editor.sample.closed"])
            tap("Abrir novamente")
            expect(app.staticTexts[title])
        }
    }

    @MainActor
    func testConfirmationCountsLostCopiesAtLargestText() {
        for (mode, answer) in [("copies", "Usar esta e apagar a outra"),
                               ("three", "Usar esta e apagar as outras 2"),
                               ("four", "Usar esta e apagar as outras 3")] {
            launch(mode, largest: true, dark: true)
            tap("editor.use.1")
            expect(app.staticTexts["Continuar com esta cópia?"])
            reveal(app.buttons[answer])
            XCTAssertTrue(app.buttons[answer].isHittable)
            capture(mode + "-confirmacao")
            tap("Cancelar")
            tap("editor.use.1")
            tap(answer)
            expect(app.staticTexts["Não salvo"])
            XCTAssertTrue((text.value as? String)?.contains("Trecho") == true)
        }
    }

    @MainActor
    func testTypingInvalidatesAChoiceAndKeepsBothCopies() {
        launch("copies")
        tap("editor.use.1")
        expect(app.staticTexts["Continuar com esta cópia?"])
        type("novo")
        tap("Usar esta e apagar a outra")
        expect(app.staticTexts["O texto mudou enquanto você escolhia"])
        XCTAssertTrue((text.value as? String)?.contains("novo") == true)
        tap("Ver de novo")
        tap("editor.use.1")
        expect(label(containing: "O texto em edição também será descartado."))
    }

    @MainActor
    func testLeavingTextInMemoryKeepsTheStoredCopies() {
        launch("copies")
        type("apenas aqui")
        tap("editor.close")
        expect(app.staticTexts["O texto em edição se perde. As cópias já guardadas continuam neste aparelho."])
        tap("Sair sem guardar")
        expect(app.staticTexts["editor.sample.closed"])
        tap("Abrir novamente")
        expect(app.staticTexts["Há duas cópias não salvas de nota.txt"])
        XCTAssertFalse((text.value as? String)?.contains("apenas aqui") == true)
    }

    @MainActor
    func testTypingClosesTheLeaveQuestionWithoutLosingText() {
        launch()
        type("inicio")
        tap("editor.close")
        expect(app.staticTexts["Salvar as alterações?"])
        text.typeText(" nova")
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                             object: app.staticTexts["Salvar as alterações?"])
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 8), .completed)
        XCTAssertTrue((text.value as? String)?.contains("inicio nova") == true)
    }

    @MainActor
    func testUnreadableAndUncheckedDraftsOfferCopyWhenLeaving() {
        for mode in ["unreadable", "unchecked"] {
            launch(mode)
            type("copie este texto")
            tap("editor.close")
            let copy = app.buttons["Copiar todo o texto"]
            reveal(copy)
            XCTAssertTrue(copy.isHittable)
            tap("Continuar editando")
            XCTAssertTrue((text.value as? String)?.contains("copie este texto") == true)
        }
    }

    @MainActor
    func testSaveAndCloseSendsTheText() {
        launch()
        type("guardar")
        tap("editor.close")
        tap("Salvar e fechar")
        expect(app.staticTexts["editor.sample.closed"])
        tap("Abrir novamente")
        expect(text)
        XCTAssertTrue((text.value as? String)?.contains("guardar") == true)
        expect(app.staticTexts["Salvo"])
    }

    @MainActor
    func testBackgroundFlushSurvivesProcessTermination() {
        let run = UUID().uuidString
        launch("restart", run: run)
        type("texto que fica")
        XCTAssertFalse(app.staticTexts["editor.sample.durable"].exists)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.state == .runningBackgroundSuspended || app.wait(for: .runningBackground, timeout: 8))
        app.activate()
        expect(app.staticTexts["editor.sample.durable"])
        app.terminate()
        launch("restart", run: run)
        expect(app.staticTexts["Rascunho recuperado"])
        expect(text)
        XCTAssertTrue((text.value as? String)?.contains("texto que fica") == true)
        capture("rascunho-recuperado")
    }

    @MainActor
    func testCommandSaveAndUndoUseTheSameBuffer() {
        launch()
        type("reversivel")
        app.typeKey("s", modifierFlags: .command)
        expect(app.staticTexts["Salvo"])
        app.typeKey("z", modifierFlags: .command)
        expect(app.staticTexts["Não salvo"])
        XCTAssertFalse((text.value as? String)?.contains("reversivel") == true)
    }

    @MainActor
    func testMovingToAPanelKeepsTheInsertionPointAndUndo() {
        launch("layout")
        type("inicio")
        tap("Mostrar painel")
        expect(text)
        text.typeText(" continua")
        XCTAssertTrue((text.value as? String)?.contains("inicio continua") == true)
        tap("Mostrar pilha")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertFalse((text.value as? String)?.contains("inicio continua") == true)
        capture("pilha")
    }

    @MainActor
    func testRotationKeepsTextAndInsertionPoint() {
        launch(dark: true)
        type("sequencia")
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(text)
        text.typeText(" continua")
        XCTAssertTrue((text.value as? String)?.contains("sequencia continua") == true)
        capture("paisagem-escuro")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue((text.value as? String)?.contains("sequencia continua") == true)
    }

    @MainActor
    func testCompactStatusOpensVerificationWithoutCoveringTheEditor() {
        launch("checking", width: 667, height: 125, orientation: .landscapeLeft)
        type("rascunho")
        expect(app.keyboards.firstMatch)
        tap("editor.save")

        let status = app.buttons["editor.notice.open"]
        expect(status)
        XCTAssertEqual(status.label, "Não confirmado")
        XCTAssertFalse(app.buttons["editor.verify"].exists)
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        XCTAssertTrue(text.isHittable)

        status.tap()
        let verify = app.buttons["editor.verify"]
        expect(verify)
        XCTAssertEqual(verify.label, "Verificar salvamento")
        tap("editor.verify")
        expect(app.staticTexts["Ainda não foi possível confirmar"])
        tap("Voltar ao editor")
        XCTAssertTrue((text.value as? String)?.contains("rascunho") == true)
    }

    @MainActor
    func testToolbarAndTwoTextLinesWithLandscapeKeyboard() {
        for largest in [false, true] {
            launch(largest: largest, dark: largest, width: 667, height: 375, orientation: .landscapeLeft)
            type("linha do cursor")
            let keyboard = app.keyboards.firstMatch
            expect(keyboard)
            let save = app.buttons["editor.save"]
            let menu = app.buttons["editor.menu"]
            let state = app.staticTexts["editor.status"]
            let name = app.staticTexts["editor.name"]
            for element in [save, menu, state, name, text] { expect(element) }
            XCTAssertTrue(save.isHittable)
            XCTAssertTrue(menu.isHittable)
            XCTAssertEqual(state.label, "Não salvo")
            XCTAssertEqual(name.frame.midY, state.frame.midY, accuracy: 3)
            XCTAssertLessThanOrEqual(state.frame.maxX, save.frame.minX)
            XCTAssertLessThanOrEqual(save.frame.maxX, menu.frame.minX)
            XCTAssertLessThanOrEqual(text.frame.maxY, keyboard.frame.minY + 1)

            let traits = UITraitCollection(preferredContentSizeCategory: largest ? .accessibilityExtraExtraExtraLarge : .large)
            let body = UIFontMetrics(forTextStyle: .body).scaledFont(
                for: .monospacedSystemFont(ofSize: 17, weight: .regular), compatibleWith: traits
            )
            let measurements = XCTAttachment(string: "Janela \(app.frame.size), teclado \(keyboard.frame), editor \(text.frame), linha \(body.lineHeight) pt")
            measurements.name = "Medidas do editor em paisagem"
            measurements.lifetime = .keepAlways
            add(measurements)
            capture(largest ? "barra-paisagem-maior" : "barra-paisagem-comum")
            XCTAssertGreaterThanOrEqual(text.frame.height, 2 * ceil(body.lineHeight) + 6)
        }
    }

    @MainActor
    func testNarrowPortraitKeepsSaveAndLargestStatusWithLongFileName() {
        launch(largest: true, width: 320, longName: true)
        let name = app.staticTexts["editor.name"]
        let state = app.staticTexts["editor.status"]
        let save = app.buttons["editor.save"]
        let menu = app.buttons["editor.menu"]
        for element in [name, state, save, menu] { expect(element) }

        XCTAssertEqual(name.label.count, 60)
        XCTAssertEqual(state.label, "Salvo")
        XCTAssertGreaterThanOrEqual(state.frame.minY, save.frame.maxY - 1)
        XCTAssertLessThanOrEqual(name.frame.maxX, save.frame.minX)
        XCTAssertTrue(app.frame.contains(save.frame))
        XCTAssertFalse(save.isEnabled)
        XCTAssertTrue(menu.isHittable)
        XCTAssertEqual(text.frame.width, 320, accuracy: 1)
        capture("barra-retrato-320-maior")
    }

    @MainActor
    func testDraggingTextDownDismissesKeyboardAndKeepsTheWords() {
        launch()
        type("rascunho")
        let keyboard = app.keyboards.firstMatch
        expect(keyboard)
        let from = text.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.2))
        let below = keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.55))
        from.press(forDuration: 0.05, thenDragTo: below)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8) || keyboard.frame.height == 0)
        XCTAssertTrue((text.value as? String)?.contains("rascunho") == true)
    }

    @MainActor
    func testLeavingWhileSaveAndCloseWaitsForTheMachine() {
        launch("saving")
        type("rascunho")
        tap("editor.close")
        tap("Salvar e fechar")
        expect(app.staticTexts["Salvando…"])

        tap("editor.close")
        expect(app.staticTexts["Ainda salvando nota.txt"])
        tap("Sair")
        expect(app.staticTexts["editor.sample.closed"])
    }

    @MainActor
    func testLeavingWhileOverwriteWaitsForTheMachine() {
        launch("overwrite")
        type("rascunho")
        tap("editor.save")
        expect(app.staticTexts["O arquivo mudou na máquina"])
        tap("Sobrescrever")
        expect(app.staticTexts["Salvando…"])

        tap("editor.close")
        expect(app.staticTexts["Ainda salvando nota.txt"])
        tap("Sair")
        expect(app.staticTexts["editor.sample.closed"])
    }

    @MainActor
    func testLeavingAnUnconfirmedSaveAndCloseOnlyReportsTheCopy() {
        launch("closing-notice")
        type("rascunho")
        tap("editor.save")
        expect(app.staticTexts["Salvando…"])
        tap("editor.close")
        tap("Salvar e fechar")
        expect(app.staticTexts["editor.sample.closing"])

        tap("editor.close")
        tap("Sair")
        expect(app.staticTexts["editor.sample.closed"])
        expect(app.staticTexts["Uma cópia de nota.txt ficou neste aparelho."])
        XCTAssertFalse(label(containing: "nota.txt foi salvo").exists)
    }

    @MainActor
    func testSuccessfulSaveClearsThePreviousVerificationResult() {
        launch("unknown")
        type("rascunho")
        tap("editor.save")
        expect(app.staticTexts["Não sabemos se nota.txt foi salvo"])
        tap("editor.verify")
        let outcome = app.staticTexts["nota.txt ainda está como antes"]
        expect(outcome)

        tap("editor.save")
        expect(app.staticTexts["Salvo"])
        XCTAssertTrue(outcome.waitForNonExistence(timeout: 8))
        XCTAssertTrue((text.value as? String)?.contains("rascunho") == true)
    }

    @MainActor
    func testPastingCRLFWithoutAProposalCanBeUndone() {
        launch("paste")
        expect(text)
        expectText("ab\nFIM")
        text.tap()
        tap("Inserir CRLF")
        expect(app.staticTexts["Não salvo"])
        expectText("ax\ny\nb\nFIM")
        app.typeKey("z", modifierFlags: .command)
        expect(app.staticTexts["Salvo"])
        expectText("ab\nFIM")
        app.typeKey("z", modifierFlags: [.command, .shift])
        expect(app.staticTexts["Não salvo"])
        expectText("ax\ny\nb\nFIM")
    }

    @MainActor
    func testDoubleCRBeforeLFIsIdenticalWithOrWithoutEarlyNormalization() {
        launch("paste")
        expect(text)
        text.tap()
        tap("Inserir CR CR LF")
        expectText("ax\r\nb\nFIM")
        app.typeKey("z", modifierFlags: .command)
        expectText("ab\nFIM")
        tap("Colar CR CR LF")
        expectText("ax\r\nb\nFIM")
        app.typeKey("z", modifierFlags: .command)
        expectText("ab\nFIM")
    }

    @MainActor
    func testReloadReplacesMarkedTextBeforeAnotherKey() {
        launch("marked-reload")
        compose()
        tap("editor.save")
        expect(app.staticTexts["O arquivo mudou na máquina"])
        expectComposition(open: true)
        tap("Recarregar")
        expectText("Outra versão")
        expectComposition(open: false)
        inspectDraft("Nenhuma cópia guardada")

        text.tap()
        text.typeText(" nova")
        let updated = text.value as? String ?? ""
        XCTAssertTrue(updated.contains("Outra versão"))
        XCTAssertFalse(updated.contains("かな"))
        inspectDraft(updated)
        tap("editor.save")
        expect(app.staticTexts["O arquivo mudou na máquina"])
        expectText(updated)
    }

    @MainActor
    func testChoosingACopyReplacesMarkedTextAndKeepsTheChosenDraft() {
        launch("marked-copy")
        compose()
        tap("editor.use.1")
        expect(app.staticTexts["Continuar com esta cópia?"])
        expectComposition(open: true)
        tap("Usar esta e apagar a outra")
        expect(app.staticTexts["O arquivo mudou na máquina"])
        let chosen = text.value as? String ?? ""
        XCTAssertTrue(["Trecho 1\nSegunda linha", "Trecho 2\nSegunda linha"].contains(chosen))
        expectComposition(open: false)
        tap("Cancelar")
        inspectDraft(chosen)

        text.tap()
        text.typeText(" nova")
        let updated = text.value as? String ?? ""
        XCTAssertTrue(updated.hasPrefix(String(chosen.prefix(8))))
        XCTAssertFalse(updated.contains("かな"))
        inspectDraft(updated)
        tap("editor.save")
        expect(app.staticTexts["O arquivo mudou na máquina"])
        expectText(updated)
    }

    @MainActor
    func testDiscardingARecoveredDraftReplacesMarkedText() {
        launch("marked-discard")
        compose()
        tap("Descartar rascunho…")
        expect(app.staticTexts["Descartar o rascunho?"])
        expectComposition(open: true)
        tap("Descartar")
        expectText("Primeira linha\nSegunda linha")
        expectComposition(open: false)
        inspectDraft("Nenhuma cópia guardada")
    }

    @MainActor
    func testDeferringAndResumingTheChoiceSwitchesTheMarkedBuffer() {
        launch("marked-copy")
        compose()
        let editing = text.value as? String ?? ""
        XCTAssertTrue(editing.contains("かな"))
        tap("Decidir depois")
        expectText("Outra versão")
        expectComposition(open: false)
        tap("Escolher…")
        expectText(editing)

        tap("Usar este texto")
        tap("Usar este texto e apagar as 2")
        expectText(editing)
        inspectDraft(editing)
    }

    @MainActor
    func testAnExplicitRereadInstallsItsTextAndEndsTheMark() {
        launch("marked-refresh")
        compose()
        expectText("Primeira linha\nSegunda linha")
        // A journal refresh with no replacement must leave the same composition open.
        inspectDraft("Nenhuma cópia guardada")
        expectComposition(open: true)
        tap("Reler cópia")
        expectText("Outra versão")
        expectComposition(open: false)
    }

    @MainActor
    func testOverwriteKeepsMarkedTextWhenItOnlyChangesTheBase() {
        launch("marked-overwrite")
        compose()
        let editing = text.value as? String ?? ""
        tap("editor.save")
        expect(app.staticTexts["O arquivo mudou na máquina"])
        tap("Sobrescrever")
        expect(app.staticTexts["Salvo"])
        expectText(editing)
        expectComposition(open: true)
    }

    @MainActor
    func testDeferredChoiceNamesTheCopyOfMyText() {
        launch("copy-menu")
        type("apenas aqui")
        let editing = text.value as? String ?? ""
        tap("Decidir depois")
        expectText("Primeira linha\nSegunda linha")
        tap("editor.menu")
        expect(app.buttons["Copiar o meu texto"])
        XCTAssertFalse(app.buttons["Copiar todo o texto"].exists)
        tap("Copiar o meu texto")
        inspectClipboard(editing)

        tap("editor.close")
        expect(app.staticTexts["Sair sem guardar este texto?"])
        tap("Copiar o meu texto")
        inspectClipboard(editing)
    }

    @MainActor
    func testDeferredChoiceWithoutTypingCopiesTheDisplayedFile() {
        launch("copy-menu")
        tap("Decidir depois")
        let displayed = "Primeira linha\nSegunda linha"
        expectText(displayed)
        tap("editor.menu")
        XCTAssertFalse(app.buttons["Copiar o meu texto"].exists)
        tap("Copiar todo o texto")
        inspectClipboard(displayed)
    }

    @MainActor
    private func compose() {
        expect(text)
        tap("Compor")
        expect(app.staticTexts["Composição aberta"])
    }

    @MainActor
    private func expectComposition(open: Bool) {
        tap("Conferir composição")
        expect(app.staticTexts[open ? "Composição aberta" : "Composição encerrada"])
    }

    @MainActor
    private func expectText(_ expected: String, line: UInt = #line) {
        let matches = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: text)
        XCTAssertEqual(XCTWaiter.wait(for: [matches], timeout: 8), .completed, line: line)
        XCTAssertEqual(Array((text.value as? String ?? "").utf8), Array(expected.utf8), line: line)
    }

    @MainActor
    private func inspectDraft(_ expected: String, line: UInt = #line) {
        tap("Conferir disco")
        let draft = app.staticTexts["editor.sample.drafts"]
        expect(draft, line: line)
        let matches = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", expected), object: draft)
        XCTAssertEqual(XCTWaiter.wait(for: [matches], timeout: 8), .completed, line: line)
    }

    @MainActor
    private func inspectClipboard(_ expected: String) {
        tap("Conferir área de transferência")
        let copied = app.staticTexts["editor.sample.clipboard"]
        expect(copied)
        XCTAssertEqual(copied.label, expected)
    }

    @MainActor
    private var text: XCUIElement { app.textViews["editor.text"] }

    @MainActor
    private func launch(_ mode: String = "normal", largest: Bool = false, dark: Bool = false,
                        run: String = UUID().uuidString, width: Int? = nil, height: Int? = nil,
                        longName: Bool = false, orientation: UIDeviceOrientation = .portrait) {
        continueAfterFailure = false
        if app.state != .notRunning { app.terminate() }
        XCUIDevice.shared.orientation = orientation
        app.launchArguments = ["-sample-editor"] + (largest ? ["-large-sample"] : [])
        app.launchEnvironment = ["TAILTERM_EDITOR": mode, "TAILTERM_EDITOR_RUN": run,
                                 "TAILTERM_THEME": dark ? "dark" : "light"]
        app.launchEnvironment["TAILTERM_EDITOR_WIDTH"] = width.map(String.init)
        app.launchEnvironment["TAILTERM_EDITOR_HEIGHT"] = height.map(String.init)
        app.launchEnvironment["TAILTERM_EDITOR_LONG_NAME"] = longName ? "1" : nil
        app.launch()
        expect(app.buttons["editor.close"])
    }

    @MainActor
    private func type(_ value: String) {
        expect(text)
        text.tap()
        text.typeText(value)
    }

    @MainActor
    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        reveal(button)
        XCTAssertTrue(button.isHittable, "Controle indisponível: \(id)", line: line)
        button.tap()
    }

    @MainActor
    private func reveal(_ element: XCUIElement) {
        let notices = app.scrollViews["editor.notices"].firstMatch
        for _ in 0..<18 {
            if element.exists && element.isHittable { return }
            if notices.exists { notices.swipeUp(velocity: .slow) }
            else { _ = element.waitForExistence(timeout: 2) }
        }
        for _ in 0..<18 where notices.exists {
            if element.exists && element.isHittable { return }
            notices.swipeDown(velocity: .slow)
        }
    }

    @MainActor
    private func label(containing string: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", string)).firstMatch
    }

    @MainActor
    private func expect(_ element: XCUIElement, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "Elemento ausente: \(element)", line: line)
    }

    @MainActor
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = "TTExample-editor-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
