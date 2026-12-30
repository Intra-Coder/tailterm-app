import XCTest

@MainActor
final class RemoteScreenUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testCancellationAndPortStayInTheScene() {
        let pending = launch("waiting")
        open(pending)
        show("Conectando a cedro…", in: pending)
        tap("remote-cancel", in: pending)
        show("Conexão cancelada", in: pending)
        capture("cancelada antes do SSH", in: pending)
        tap("remote-reconnect", in: pending)
        show("Conectando a cedro…", in: pending)
        tap("remote-back", in: pending)
        show("Tela remota fechada", in: pending)
        pending.terminate()

        let refused = launch("port")
        open(refused)
        show("cedro recusou a porta 5900", in: refused)
        XCTAssertTrue(refused.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "127.0.0.1")).firstMatch.exists)
        tap("Alterar porta", in: refused)
        let port = refused.textFields["remote-port"]
        XCTAssertTrue(port.waitForExistence(timeout: 5))
        port.tap()
        port.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "5901")
        open(refused)
        password(refused)
        tap("remote-cancel", in: refused)
        tap("remote-reconnect", in: refused)
        password(refused)
        XCTAssertEqual(refused.secureTextFields["remote-password"].value as? String ?? "", "")
    }

    func testApprovalOutcomes() {
        for (command, title) in [
            ("Negar", "O acesso a cedro não foi aprovado"),
            ("Expirar", "O tempo para aprovar terminou"),
            ("Interromper", "A conexão caiu durante a aprovação"),
            ("Falha na página", "Não foi possível abrir a página de aprovação."),
        ] {
            let app = launch("approval")
            open(app)
            show("Página de exemplo", in: app)
            tap("Fechar", in: app)
            show("cedro pede sua aprovação", in: app)
            capture("aprovação pendente", in: app)
            tap("Abrir página", in: app)
            tap(command, in: app)
            show(title, in: app)
            XCTAssertFalse(app.secureTextFields["remote-password"].exists)
            capture(command, in: app)
            app.terminate()
        }
        let app = launch("approval")
        open(app)
        show("Página de exemplo", in: app)
        tap("Aprovar", in: app)
        password(app)
        capture("aprovada", in: app)
    }

    func testApprovalAcrossBackground() {
        let pending = launch("approval")
        open(pending)
        show("Página de exemplo", in: pending)
        XCUIDevice.shared.press(.home)
        pending.activate()
        show("Página de exemplo", in: pending)
        pending.terminate()

        let accepted = launch("approval-away")
        open(accepted)
        show("Página de exemplo", in: accepted)
        XCUIDevice.shared.press(.home)
        accepted.activate()
        show("Verificando a conexão…", in: accepted)
        XCTAssertFalse(accepted.secureTextFields["remote-password"].exists)
        capture("verificando", in: accepted)
        tap("Responder", in: accepted)
        password(accepted)
        accepted.terminate()

        let lost = launch("approval-away")
        open(lost)
        show("Página de exemplo", in: lost)
        XCUIDevice.shared.press(.home)
        lost.activate()
        show("Verificando a conexão…", in: lost)
        tap("Interromper conexão", in: lost)
        show("Tela remota encerrada", in: lost)
        tap("remote-reconnect", in: lost)
        show("Página de exemplo", in: lost)
    }

    func testPasswordRefusalAndIdentityChanges() {
        let rejected = launch("rejected")
        open(rejected)
        password(rejected)
        tap("Continuar exemplo", in: rejected)
        show("Senha VNC recusada", in: rejected)
        XCTAssertFalse(rejected.secureTextFields["remote-password"].exists)
        tap("remote-reconnect", in: rejected)
        password(rejected)
        XCTAssertEqual(rejected.secureTextFields["remote-password"].value as? String ?? "", "")
        rejected.terminate()

        for before in ["mismatch", "password", "image"] {
            let app = launch(before == "mismatch" ? before : "")
            open(app)
            if before != "mismatch" {
                password(app)
                if before == "image" {
                    tap("Continuar exemplo", in: app)
                    image(app)
                    tap("Aguardar escrita", in: app)
                    show("Enviando…", in: app)
                }
                tap("Trocar chave", in: app)
            }
            show("A identidade de cedro mudou", in: app)
            XCTAssertFalse(app.secureTextFields["remote-password"].exists)
            XCTAssertFalse(app.descendants(matching: .any)["remote-frame"].exists)
            XCTAssertFalse(app.buttons["remote-reconnect"].exists)
            XCTAssertFalse(app.buttons["Alterar porta"].exists)
            XCTAssertFalse(app.buttons["Copiar texto pendente"].exists)
            capture("identidade mudou " + before, in: app)
            tap("remote-back", in: app)
            show("Tela remota fechada", in: app)
            app.terminate()
        }
    }

    func testLiveExitDropsWriterAndCopiesText() {
        let app = launch("")
        open(app)
        password(app)
        tap("Continuar exemplo", in: app)
        image(app)
        tap("Aumentar zoom", in: app)
        tap("Rolar para cima", in: app)
        tap("Apagar", in: app)
        tap("Enter", in: app)
        capture("imagem e faixa de teclas", in: app)
        tap("Aguardar escrita", in: app)
        show("Enviando…", in: app)
        tap("remote-disconnect", in: app)
        show("Desconectado", in: app)
        XCTAssertFalse(app.descendants(matching: .any)["remote-frame"].exists)
        tap("Copiar texto pendente", in: app)
        XCTAssertTrue(app.buttons["Copiado"].exists)
        capture("texto não enviado", in: app)
        tap("remote-reconnect", in: app)
        password(app)
        tap("Continuar exemplo", in: app)
        image(app)
        tap("Aguardar setas", in: app)
        tap("remote-disconnect", in: app)
        show("Parte da última entrada pode não ter chegado a cedro. Confira antes de repetir.", in: app)
        XCTAssertFalse(app.buttons["Copiar texto pendente"].exists)
    }

    func testCompositionNoticeCoversImageWithoutExposingText() {
        let app = launch("")
        open(app)
        password(app)
        tap("Continuar exemplo", in: app)
        image(app)
        let frame = app.descendants(matching: .any)["remote-frame"].firstMatch.frame
        tap("Compor exemplo", in: app)
        show("Texto ainda não enviado", in: app)
        XCTAssertFalse(app.staticTexts["abc"].exists)
        XCTAssertEqual(app.descendants(matching: .any)["remote-frame"].firstMatch.frame, frame)
        tap("Descartar composição", in: app)
        show("O texto que você digitava não foi enviado.", in: app)
        tap("Copiar", in: app)
        XCTAssertFalse(app.staticTexts["abc"].exists)
        capture("aviso de composição descartada", in: app)
        tap("remote-disconnect", in: app)
        show("Desconectado", in: app)
        XCTAssertTrue(app.buttons["Copiar texto pendente"].exists)
    }

    func testLiveSurvivesRotationAndEndsInBackground() {
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        let app = launch("")
        open(app)
        password(app)
        device.orientation = .landscapeLeft
        password(app)
        tap("Continuar exemplo", in: app)
        image(app)
        device.orientation = .portrait
        image(app)
        device.press(.home)
        app.activate()
        show("Tela remota encerrada", in: app)
        XCTAssertFalse(app.descendants(matching: .any)["remote-frame"].exists)
        capture("segundo plano", in: app)
    }

    func testFailuresAndIdentityAtLargestText() {
        for theme in ["light", "dark"] {
            for (scenario, title) in [
                ("forwarding", "O SSH de cedro não permite a Tela remota"),
                ("unsupported", "O SSH de cedro não permite a Tela remota"),
                ("unknown", "Não foi possível abrir a Tela remota"),
                ("early-eof", "Não foi possível abrir a Tela remota"),
                ("port", "cedro recusou a porta 5900"),
                ("timeout", "cedro demorou a responder"),
                ("removed", "cedro foi removida"),
                ("replaced", "A identidade de cedro foi trocada"),
                ("interrupted", "Conexão interrompida"),
                ("version", "Versão VNC não suportada"),
                ("no-password", "Conexão sem senha recusada"),
                ("security", "Autenticação VNC não suportada"),
                ("protocol", "Falha de protocolo VNC"),
                ("identity-missing", "Falta conferir a identidade de cedro"),
                ("automatic", "Confirme a identidade de cedro"),
                ("identity-changed", "Confirme a identidade de cedro"),
                ("identity-failed", "Confirme a identidade de cedro"),
            ] {
                let app = launch(scenario, theme: theme, large: true)
                open(app)
                show(title, in: app)
                XCTAssertFalse(app.secureTextFields["remote-password"].exists)
                capture(scenario + " " + theme, in: app)
                if ["automatic", "identity-changed", "identity-failed"].contains(scenario) {
                    tap("Conferir identidade…", in: app)
                    show("Confirmar a identidade de cedro?", in: app)
                    capture("conferência " + theme, in: app)
                    tap("remote-identity-confirm", in: app)
                    let result = switch scenario {
                    case "automatic": "Identidade de cedro confirmada"
                    case "identity-changed": "A informação mudou enquanto você conferia"
                    default: "Não foi possível confirmar a identidade"
                    }
                    show(result, in: app)
                    XCTAssertFalse(app.secureTextFields["remote-password"].exists)
                    capture("confirmação " + scenario + " " + theme, in: app)
                }
                app.terminate()
            }
        }
    }

    func testFrameAndRouteFailuresAtLargestText() {
        for theme in ["light", "dark"] {
            for (scenario, title) in [
                ("first-frame", "Aguardando a primeira imagem…"),
                ("encoding", "Formato de imagem não suportado"),
                ("rejected", "Senha VNC recusada"),
                ("route", "Tailscale indisponível"),
                ("drop", "Conexão caiu"),
            ] {
                let app = launch(scenario, theme: theme, large: true)
                open(app)
                password(app)
                capture("pedido de senha " + theme, in: app)
                tap("Continuar exemplo", in: app)
                if scenario == "route" || scenario == "drop" {
                    image(app)
                    capture("imagem " + theme, in: app)
                    tap("Aguardar escrita", in: app)
                    tap("remote-disconnect", in: app)
                    let copy = visibleButton("Copiar texto pendente", in: app)
                    XCTAssertTrue(copy.isHittable)
                    capture("texto pendente " + theme, in: app)
                    tap("remote-reconnect", in: app)
                    password(app)
                    tap("Continuar exemplo", in: app)
                    image(app)
                    tap("Interromper conexão", in: app)
                }
                show(title, in: app)
                capture(scenario + " " + theme, in: app)
                app.terminate()
            }
        }
    }

    private func launch(_ scenario: String, theme: String = "light", large: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-sample-remote-screen", "-remote-screen-controls"]
        if large {
            app.launchArguments.append("-large-sample")
            app.launchEnvironment["TAILTERM_WIDTH"] = "320"
        }
        app.launchEnvironment["TAILTERM_REMOTE_CASE"] = scenario
        app.launchEnvironment["TAILTERM_THEME"] = theme
        app.launch()
        return app
    }

    private func visibleButton(_ id: String, in app: XCUIApplication) -> XCUIElement {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8), id)
        if !button.isHittable, ["Aguardar setas", "Interromper conexão", "Trocar chave", "Compor exemplo", "Descartar composição"].contains(id) {
            let controls = app.scrollViews["remote-example-controls"].firstMatch
            for _ in 0..<6 where !button.isHittable { controls.swipeLeft() }
        }
        for _ in 0..<8 where !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.isHittable, id)
        return button
    }

    private func tap(_ id: String, in app: XCUIApplication) {
        let button = visibleButton(id, in: app)
        if id == "remote-identity-confirm" {
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        }
        button.tap()
    }

    private func open(_ app: XCUIApplication) { tap("remote-open", in: app) }

    private func password(_ app: XCUIApplication) {
        XCTAssertTrue(app.secureTextFields["remote-password"].waitForExistence(timeout: 8))
    }

    private func image(_ app: XCUIApplication) {
        XCTAssertTrue(app.descendants(matching: .any)["remote-frame"].firstMatch.waitForExistence(timeout: 8))
    }

    private func show(_ title: String, in app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 8), title)
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Tela remota " + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
