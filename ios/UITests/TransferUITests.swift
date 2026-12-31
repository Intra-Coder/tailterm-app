import UIKit
import XCTest

final class TransferUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()

    @MainActor func testProgressAndCancel() {
        for theme in ["light", "dark"] {
            for large in [false, true] {
                launch(theme: theme, large: large)
                tap("transfer-sample-image")
                let cancel = button("transfer-cancel")
                let bar = element("transfer-progress")
                expectValue("128 B de 128 B", on: bar)
                XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
                XCTAssertTrue(cancel.isHittable)
                XCTAssertTrue(app.staticTexts["transfer-progress-title"].exists)
                XCTAssertFalse(button("transfer-viewer-back").exists)
                assertDeviceLayout()
                capture("progresso-\(theme)-\(large ? "acessibilidade" : "comum")")
                cancel.tap()
                XCTAssertTrue(button("transfer-sample-image").waitForExistence(timeout: 8))
            }
        }

        launch()
        tap("transfer-sample-overrun")
        expectValue("128 B", on: element("transfer-progress"))
        tap("transfer-cancel")
        XCTAssertTrue(button("transfer-sample-overrun").waitForExistence(timeout: 8))
    }

    @MainActor func testDropRetryApprovalAndVPN() {
        for wait in ["approval", "vpn"] {
            launch(theme: "dark", large: true, extra: ["TAILTERM_TRANSFER_WAIT": wait])
            tap("transfer-sample-image")
            expectValue("128 B de 128 B", on: element("transfer-progress"))
            tap("transfer-sample-drop")
            let failure = element("transfer-error")
            XCTAssertTrue(failure.waitForExistence(timeout: 8))
            XCTAssertTrue(failure.label.contains("A conexão caiu durante o download."))
            capture("queda-\(wait)")
            tap("transfer-retry")
            let intervention = wait == "vpn" ? "transfer-vpn" : "transfer-approval"
            XCTAssertTrue(button(intervention).waitForExistence(timeout: 8))
            capture("espera-\(wait)")
            if wait == "approval" {
                tap("transfer-cancel")
                XCTAssertTrue(button("transfer-sample-image").waitForExistence(timeout: 8))
            } else {
                tap(intervention)
                expectValue("128 B de 128 B", on: element("transfer-progress"))
                tap("transfer-sample-resume")
                XCTAssertTrue(button("transfer-viewer-back").waitForExistence(timeout: 8))
                tap("transfer-viewer-back")
            }
        }
    }

    @MainActor func testImageZoomAndRotationKeepTheViewer() throws {
        launch(theme: "dark")
        tap("transfer-sample-gif")
        expectValue("128 B", on: element("transfer-progress"))
        tap("transfer-sample-resume")
        let image = element("transfer-image")
        XCTAssertTrue(image.waitForExistence(timeout: 8))
        expectValue("100%", on: image)
        XCTAssertTrue(image.isHittable)
        if UIDevice.current.userInterfaceIdiom == .pad {
            let terminal = element("transfer-sample-terminal")
            XCTAssertTrue(terminal.exists)
            XCTAssertFalse(image.frame.intersects(terminal.frame))
        }

        // Exercise the native pinch before a double-tap animation starts.
        image.pinch(withScale: 2, velocity: 1)
        let zoomed = XCTNSPredicateExpectation(predicate: NSPredicate { object, _ in
            guard let view = object as? XCUIElement, let value = view.value as? String,
                  value.hasSuffix("%"), let percentage = Int(value.dropLast()) else { return false }
            return percentage > 100
        }, object: image)
        XCTAssertEqual(XCTWaiter.wait(for: [zoomed], timeout: 8), .completed, "A pinça não ampliou o visor")
        try app.performAccessibilityAudit(for: [.contrast])
        capture("imagem-ampliada")
        image.doubleTap()
        expectValue("100%", on: image)
        image.doubleTap()
        expectValue("250%", on: image)
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        let wide = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in window.frame.width > window.frame.height }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [wide], timeout: 8), .completed)
        XCTAssertTrue(image.exists)
        tap("transfer-sample-drop")
        XCTAssertTrue(image.exists)
        XCTAssertFalse(button("transfer-retry").exists)
        capture("imagem-girada")
        tap("transfer-viewer-back")
        XCTAssertTrue(button("transfer-sample-gif").waitForExistence(timeout: 8))
    }

    @MainActor func testPDFViewerSharingAndProtection() {
        launch(large: true, extra: ["TAILTERM_TRANSFER_PRIVACY": "1", "TAILTERM_WIDTH": "460"])
        tap("transfer-sample-pdf")
        expectValue("128 B", on: element("transfer-progress"))
        tap("transfer-sample-resume")
        let share = button("transfer-share")
        XCTAssertTrue(share.waitForExistence(timeout: 8))
        #if targetEnvironment(simulator)
        expectValue("Proteção solicitada", on: button("transfer-sample-resume"))
        #else
        expectValue("Protegido", on: button("transfer-sample-resume"))
        #endif
        XCTAssertTrue(share.isEnabled)
        assertDeviceLayout()
        capture("pdf")
        share.tap()
        let activity = element("transfer-share-activity")
        XCTAssertTrue(activity.waitForExistence(timeout: 8))
        capture("pdf-compartilhar")
        if UIDevice.current.userInterfaceIdiom == .pad {
            let window = app.windows.firstMatch
            let outside = CGVector(dx: 0.015, dy: 0.5)
            let point = CGPoint(x: window.frame.minX + window.frame.width * outside.dx, y: window.frame.midY)
            XCTAssertFalse(activity.frame.contains(point), "O toque precisa ficar fora do popover")
            window.coordinate(withNormalizedOffset: outside).tap()
        } else {
            let grabber = activity.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.015))
            let down = activity.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            grabber.press(forDuration: 0.05, thenDragTo: down, withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertTrue(activity.waitForNonExistence(timeout: 8))
        expectValue("Entrega apagada", on: button("transfer-sample-drop"))
        XCTAssertTrue(button("transfer-viewer-back").isHittable)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: share)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed)
        tap("transfer-viewer-back")
        expectValue("Cópia apagada", on: button("transfer-sample-resume"))
    }

    @MainActor func testUnsupportedAndViewerFailure() {
        launch(theme: "dark", large: true)
        tap("transfer-sample-other")
        XCTAssertTrue(app.staticTexts["Tipo não suportado"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Tamanho: 2,0 KiB"].exists)
        XCTAssertFalse(element("transfer-progress").exists)
        capture("tipo-nao-suportado")
        tap("transfer-unsupported-close")

        tap("transfer-sample-broken")
        expectValue("3 B", on: element("transfer-progress"))
        tap("transfer-sample-resume")
        let error = element("transfer-error")
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        XCTAssertEqual(error.label, "danificado.pdf: Não foi possível abrir este arquivo.")
        capture("pdf-indisponivel")
        tap("transfer-retry")
        expectValue("3 B", on: element("transfer-progress"))
        tap("transfer-cancel")

        tap("transfer-sample-refused")
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        XCTAssertTrue(error.label.contains("O usuário de login não tem permissão para ler este arquivo."))
        tap("transfer-close")
        XCTAssertTrue(button("transfer-sample-refused").waitForExistence(timeout: 8))

        tap("transfer-sample-oversized")
        expectValue("33 B", on: element("transfer-progress"))
        tap("transfer-sample-resume")
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        XCTAssertEqual(error.label, "dimensoes.png: Imagem indisponível")
        XCTAssertTrue(button("transfer-retry").isHittable)
        tap("transfer-close")
    }

    @MainActor private func launch(theme: String = "light", large: Bool = false, extra: [String: String] = [:]) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-sample-transfers"] + (large ? ["-large-sample"] : [])
        app.launchEnvironment = extra.merging(["TAILTERM_THEME": theme]) { old, _ in old }
        app.launch()
    }

    @MainActor private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

    @MainActor private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func tap(_ id: String, line: UInt = #line) {
        let control = button(id)
        if id.hasPrefix("transfer-sample-"), !control.exists || !control.isHittable, app.scrollViews.firstMatch.exists {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(control.waitForExistence(timeout: 8), "Controle ausente", line: line)
        XCTAssertTrue(control.isHittable, "Controle fora da área de toque", line: line)
        control.tap()
    }

    @MainActor private func expectValue(_ value: String, on element: XCUIElement, line: UInt = #line) {
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 8), .completed, line: line)
    }

    @MainActor private func assertDeviceLayout() {
        let terminal = app.staticTexts["Sessão"]
        XCTAssertEqual(terminal.exists, UIDevice.current.userInterfaceIdiom == .pad)
    }

    @MainActor private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "Transferir-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
