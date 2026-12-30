import UIKit
import XCTest

final class SessionTabsUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()
    @MainActor private var terminal: XCUIElement { app.descendants(matching: .any)["session-terminal"].firstMatch }

    @MainActor private func launch(theme: String = "light", large: Bool = false) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-sample-session-tabs"] + (large ? ["-large-sample"] : [])
        app.launchEnvironment = ["TAILTERM_THEME": theme]
        app.launch()
        XCTAssertTrue(button("tabs-machine-oficina").waitForExistence(timeout: 10))
    }

    @MainActor private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

    @MainActor private func tap(_ id: String) {
        let control = button(id)
        XCTAssertTrue(control.waitForExistence(timeout: 5), id)
        control.tap()
    }

    @MainActor private func action(_ name: String) {
        tap("tabs-actions")
        tap(name)
    }

    @MainActor private func simulate(_ name: String) {
        tap("tabs-simulation")
        tap(name)
    }

    @MainActor private func machines() {
        let row = button("tabs-machine-oficina")
        if !row.isHittable { tap("tabs-machines") }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }

    @MainActor private func open(_ machine: String, another: Bool = false) {
        machines()
        if another {
            tap("tabs-new-\(machine)")
            tap("Nova sessão")
        } else {
            tap("tabs-machine-\(machine)")
        }
    }

    @MainActor private func expect(_ prompt: String) {
        let present = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", prompt), object: terminal)
        XCTAssertEqual(XCTWaiter.wait(for: [present], timeout: 8), .completed, prompt)
    }

    @MainActor private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testCloseGivesWayToTheNextTab() {
        launch()
        open("oficina")
        expect("oficina")
        open("estudio")
        expect("estudio")
        open("barco")
        expect("barco")
        tap("session-tab-1")
        expect("oficina")
        action("Fechar aba")
        XCTAssertTrue(app.alerts["Fechar aba?"].waitForExistence(timeout: 5))
        tap("Cancelar")
        expect("oficina")
        action("Fechar aba")
        app.alerts.buttons["Fechar aba"].tap()
        expect("estudio")
        XCTAssertFalse(button("session-tab-1").exists)
        screenshot("aba seguinte")
    }

    @MainActor func testHiddenDropAndDisconnectAllPreserveTheFailure() {
        launch()
        open("estudio")
        expect("estudio")
        open("oficina")
        expect("oficina")
        simulate("Derrubar estúdio")
        let ended = button("session-tab-1")
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Encerrada"), object: ended)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        expect("oficina")
        action("Desconectar todas")
        expect("estudio")
        XCTAssertTrue(app.staticTexts["A conexão com estudio caiu"].waitForExistence(timeout: 5))
        action("Reconectar")
        expect("Conexão 2")
        expect("Conexão 1")
        screenshot("reconexão")
    }

    @MainActor func testSlowPasteStaysWithItsTerminal() {
        launch()
        open("estudio")
        expect("estudio")
        open("oficina")
        expect("oficina")
        simulate("Colagem lenta")
        let simulation = button("tabs-simulation")
        let pending = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "Colagem aguardando em oficina"),
                                                object: simulation)
        XCTAssertEqual(XCTWaiter.wait(for: [pending], timeout: 5), .completed)
        tap("session-tab-1")
        expect("estudio")
        simulate("Liberar colagem")
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "Entrada recebida em oficina"),
                                             object: simulation)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 5), .completed)
        XCTAssertFalse((terminal.value as? String ?? "").contains("texto em trânsito"))
        tap("session-tab-2")
        expect("texto em trânsito")
    }

    @MainActor func testApprovalCancellationAndSuccessfulExitReturnToMachines() {
        launch()
        open("oficina")
        expect("oficina")
        simulate("Pedir aprovação")
        open("barco")
        tap("Cancelar aprovação")
        XCTAssertTrue(button("tabs-machine-barco").waitForExistence(timeout: 5))
        XCTAssertFalse(terminal.exists)
        simulate("Adiar próxima conexão")
        open("barco")
        XCTAssertFalse(terminal.exists)
        machines()
        XCTAssertTrue(button("tabs-recent-barco").waitForExistence(timeout: 5))
        simulate("Liberar conexão")
        if !terminal.exists, button("tabs-recent-barco").isHittable { tap("tabs-recent-barco") }
        expect("barco")
        simulate("Sair com zero")
        XCTAssertTrue(button("tabs-machine-barco").waitForExistence(timeout: 5))
        XCTAssertFalse(terminal.exists)
    }

    @MainActor func testNewTabsAndAccessibleNamesInBothThemes() {
        for theme in ["light", "dark"] {
            for large in [false, true] {
                launch(theme: theme, large: large)
                open("oficina")
                expect("oficina")
                open("oficina", another: true)
                expect("oficina")
                let second = button("session-tab-2")
                XCTAssertTrue(second.waitForExistence(timeout: 5))
                XCTAssertTrue(second.label.contains("oficina 2"))
                XCTAssertTrue(second.label.contains("Conectada"))
                XCTAssertGreaterThanOrEqual(second.frame.height, 44)
                XCTAssertGreaterThanOrEqual(button("tabs-actions").frame.height, 44)
                screenshot("abas \(theme) \(large ? "acessibilidade" : "comum")")
                app.terminate()
            }
        }
        launch()
        XCTAssertFalse(terminal.exists)
        XCTAssertFalse(button("tabs-resume").isEnabled)
    }

    @MainActor func testTmuxTabClosesWithoutAWarning() {
        launch()
        open("oficina")
        expect("oficina")
        open("barco")
        expect("tmux mobile 1")
        simulate("Derrubar esta sessão")
        XCTAssertTrue(app.staticTexts["A conexão com barco caiu"].waitForExistence(timeout: 5))
        action("Reconectar")
        expect("tmux mobile 2")
        expect("tmux mobile 1")
        action("Fechar aba")
        expect("oficina")
        XCTAssertFalse(app.alerts["Fechar aba?"].exists)
    }

    @MainActor func testFilesKeepTheFolderWhenTheTerminalCloses() {
        launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        open("oficina")
        expect("oficina")
        action("Arquivos")
        tap("Documentos")
        if UIDevice.current.userInterfaceIdiom == .pad {
            expect("oficina")
            action("Fechar aba")
            app.alerts.buttons["Fechar aba"].tap()
            XCTAssertFalse(terminal.exists)
            XCTAssertTrue(button("Documentos").isSelected)
        } else {
            tap("Voltar")
            expect("oficina")
            XCTAssertFalse(button("Documentos").exists)
        }
        screenshot("arquivos e terminal")
    }

    @MainActor func testFailedLoginRetainsTabAndResumesFromRecent() {
        launch()
        simulate("Falhar próxima conexão")
        open("oficina")
        XCTAssertTrue(app.staticTexts["tabs-failure"].waitForExistence(timeout: 5))
        machines()
        tap("tabs-recent-oficina")
        XCTAssertTrue(app.staticTexts["tabs-failure"].waitForExistence(timeout: 5))
        action("Reconectar")
        expect("oficina")
    }
}
