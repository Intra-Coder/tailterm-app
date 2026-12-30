import UIKit
import XCTest

final class PreviewUITests: XCTestCase {
    @MainActor
    func testDocumentAndReadingPosition() {
        let app = launch("-preview-anchor")
        defer { app.terminate() }
        let document = app.scrollViews["preview-document"].firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 10))
        document.swipeUp()
        document.swipeUp()
        tap(app.buttons["preview-edit"])
        let position = app.staticTexts["preview-example-position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        let original = Int(position.label)
        XCTAssertGreaterThan(original ?? 0, 0)
        tap(app.buttons["Inserir um título"])
        let adjusted = Int(position.label)
        XCTAssertGreaterThan(adjusted ?? 0, original ?? 0)
        tap(app.buttons["Prévia"])
        XCTAssertTrue(document.waitForExistence(timeout: 10))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(document.waitForExistence(timeout: 5))
        shot(app, "position")
        tap(app.buttons["preview-edit"])
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertEqual(Int(position.label), adjusted)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCUIDevice.shared.orientation = .portrait

        app.terminate()
        app.launchArguments = ["-sample-preview", "-preview-empty"]
        app.launch()
        check(app.staticTexts["Nada para visualizar."])
        app.terminate()
        app.launchArguments = ["-sample-preview", "-preview-limit"]
        app.launch()
        check(app.staticTexts["Prévia indisponível"])
        check(app.staticTexts["Este texto é grande ou complexo demais para a prévia. Você ainda pode editar."])
    }

    @MainActor
    func testFormattingAndCopy() {
        let app = launch("-preview-format")
        defer { app.terminate() }
        check(app.staticTexts["Guia"])
        check(labeled("Marcado, Conferir a lista", in: app))
        XCTAssertFalse(app.buttons["Marcado, Conferir a lista"].exists)
        check(labeled("Não marcado, Abrir o arquivo", in: app))
        shot(app, "tasks")
        let warning = labeled("Alerta: Aviso", in: app)
        reveal(warning, in: app)
        check(warning)
        shot(app, "alerts")

        app.terminate()
        app.launchArguments = ["-sample-preview", "-preview-code"]
        app.launch()
        let copy = app.buttons["preview-copy"].firstMatch
        let scroll = app.scrollViews["preview-document"].firstMatch
        check(copy)
        XCTAssertGreaterThanOrEqual(copy.frame.height, 44)
        tap(copy)
        check(scroll)
        scroll.swipeUp()
        scroll.swipeUp()
        tap(copy)
        shot(app, "long-code")
    }

    @MainActor
    func testReviewShowsActualDestination() {
        let app = launch("-preview-links", "-sample-preview-open-fails")
        defer { app.terminate() }
        let title = app.staticTexts["preview-review-title"]
        let site = app.descendants(matching: .any).matching(identifier: "preview-review-site").firstMatch
        tap(labeled("Revisar site", in: app))
        check(title)
        XCTAssertEqual(site.label, "outro.com")
        shot(app, "link-site")
        tap(app.buttons["Abrir"])
        check(app.staticTexts["Não foi possível abrir o link em outro app."])
        check(title)
        tap(app.buttons["Cancelar"])
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))

        tap(labeled("Revisar esquema", in: app))
        check(site)
        XCTAssertEqual(site.label, "Não é um site")
        shot(app, "link-scheme")
        tap(app.buttons["Cancelar"])
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        tap(labeled("Revisar nome da Máquina", in: app))
        check(site)
        XCTAssertEqual(site.label, "meu_servico")
        tap(app.buttons["Cancelar"])
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        check(app.staticTexts["Pasta relativa"])
        XCTAssertFalse(app.links["Pasta relativa"].exists)
        XCTAssertFalse(app.buttons["Pasta relativa"].exists)
    }

    @MainActor
    func testLongSiteScrollsWithActionsVisibleAt320Points() {
        let app = launch("-preview-long-link", "-large-sample")
        defer { app.terminate() }
        tap(labeled("Revisar site", in: app))
        let scroll = app.scrollViews["preview-review-scroll"].firstMatch
        check(scroll)
        XCTAssertEqual(scroll.frame.width, 320, accuracy: 1)
        let site = app.descendants(matching: .any).matching(identifier: "preview-review-site").firstMatch
        let fullSite = String(repeating: "a", count: 48) + String(repeating: "." + String(repeating: "b", count: 47), count: 3)
            + ".example"
        check(site)
        XCTAssertEqual(site.label, fullSite)
        XCTAssertEqual(site.label.count, 200)
        XCTAssertGreaterThan(site.frame.height, 88)
        XCTAssertLessThanOrEqual(site.frame.width, 320)
        let cancel = app.buttons["Cancelar"]
        let open = app.buttons["Abrir"]
        XCTAssertTrue(cancel.isHittable)
        XCTAssertTrue(open.isHittable)
        shot(app, "link-320-top")

        let address = app.textViews["preview-review-address"].firstMatch
        for _ in 0..<8 where !address.isHittable { scroll.swipeUp(velocity: .slow) }
        XCTAssertTrue(address.isHittable)
        XCTAssertTrue(cancel.isHittable)
        XCTAssertTrue(open.isHittable)
        shot(app, "link-320-bottom")
        tap(cancel)
        XCTAssertTrue(scroll.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testLongParagraphRestoresTheSamePartAfterEditing() {
        let app = launch("-preview-long-paragraph")
        defer { app.terminate() }
        let middle = labeled("Trecho central", in: app)
        check(middle)
        XCTAssertTrue(middle.isHittable)
        tap(app.buttons["preview-edit"])
        let position = app.staticTexts["preview-example-position"]
        check(position)
        XCTAssertGreaterThan(Int(position.label) ?? 0, 2048)
        tap(app.buttons["Inserir um título"])
        tap(app.buttons["Prévia"])
        check(middle)
        XCTAssertTrue(middle.isHittable)
        shot(app, "long-paragraph-position")
    }

    @MainActor
    func testImageProgressAndFailure() {
        let app = launch("-preview-images")
        defer { app.terminate() }
        let images = app.descendants(matching: .any).matching(identifier: "preview-image")
        let first = images.firstMatch
        check(first)
        XCTAssertEqual(first.label, "Carregando imagem…")
        tap(app.buttons["preview-image-review"].firstMatch)
        check(app.staticTexts["preview-review-site"])
        tap(app.buttons["Cancelar"])
        XCTAssertTrue(app.staticTexts["preview-review-title"].waitForNonExistence(timeout: 5))

        tap(app.buttons["Avançar leitura"])
        let progress = images.matching(NSPredicate(format: "label == %@", "Carregando imagem… 1,0 KiB")).firstMatch
        check(progress)
        shot(app, "image-progress")
        tap(app.buttons["Concluir leitura"])
        check(images.matching(NSPredicate(format: "label == %@", "Uma paisagem")).firstMatch)
        check(images.matching(NSPredicate(format: "label == %@", "Imagem indisponível: Imagem de teste")).firstMatch)
        let missing = images.matching(NSPredicate(format: "label == %@", "Imagem indisponível: Outra paisagem")).firstMatch
        reveal(missing, in: app, swipes: 16)
        check(missing)
        let scroll = app.scrollViews["preview-document"].firstMatch
        scroll.swipeDown()
        scroll.swipeDown()
        let retried = images.matching(NSPredicate(format: "label == %@", "Outra paisagem")).firstMatch
        reveal(retried, in: app, swipes: 16)
        check(retried)
        shot(app, "image-return")
    }

    @MainActor
    func testSpaceWarningIsShownOnce() {
        let app = launch("-preview-space")
        defer { app.terminate() }
        let notice = app.alerts.firstMatch
        check(notice)
        XCTAssertTrue(notice.staticTexts["Falta espaço neste aparelho. Libere espaço e tente de novo."].exists)
        shot(app, "image-space")
        tap(notice.buttons["OK"])
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
        let unavailable = app.descendants(matching: .any).matching(identifier: "preview-image")
            .matching(NSPredicate(format: "label == %@", "Imagem indisponível: Segunda imagem")).firstMatch
        reveal(unavailable, in: app)
        check(unavailable)
        XCTAssertFalse(notice.exists)
    }

    @MainActor
    func testTableAndLargestLetters() {
        for theme in ["light", "dark"] {
            let app = launch("-preview-table", theme: theme)
            check(labeled("Nome, Guia", in: app))
            shot(app, "table-\(theme)")
            app.terminate()
            app.launchArguments += ["-large-sample"]
            app.launch()
            let headings = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Nome:"))
            check(headings.firstMatch)
            shot(app, "table-large-\(theme)")
            app.terminate()
        }
    }

    @MainActor
    private func launch(_ flags: String..., theme: String = "light") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-sample-preview"] + flags
        app.launchEnvironment = ["TAILTERM_THEME": theme]
        app.launch()
        return app
    }

    @MainActor private func labeled(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    @MainActor private func check(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "O estado esperado não apareceu.", file: file, line: line)
    }

    @MainActor private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        check(element, file: file, line: line)
        XCTAssertTrue(element.isHittable, file: file, line: line)
        element.tap()
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, swipes: Int = 6) {
        let scroll = app.scrollViews["preview-document"].firstMatch
        for _ in 0..<swipes where !element.isHittable { scroll.swipeUp(velocity: .slow) }
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let capture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        capture.name = "TTExample-preview-" + name
        capture.lifetime = .keepAlways
        add(capture)
    }
}
