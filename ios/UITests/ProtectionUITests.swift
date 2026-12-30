import UIKit
import XCTest

/// The screens of the storage that cannot be read, and the only way to forget the identities.
final class ProtectionUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()
    @MainActor private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    @MainActor
    private func launch(_ flags: String..., theme: String = "light", width: Int? = nil) {
        continueAfterFailure = false
        app.launchArguments = ["-sample-machines", "-reset-sample"] + flags
        app.launchEnvironment = ["TAILTERM_THEME": theme]
        app.launchEnvironment["TAILTERM_WIDTH"] = width.map(String.init)
        app.launch()
    }

    @MainActor
    private func check(_ text: String, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 8), "Missing: \(text)", line: line)
    }

    @MainActor
    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8), "Missing \(id)", line: line)
        button.tap()
    }

    @MainActor
    private func shot(_ name: String) {
        let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        item.name = "TTExample-protection-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    private func mark(_ phase: String) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tailterm-" + phase)
        if phase.hasSuffix("stop") { Thread.sleep(forTimeInterval: 2) }
        try Data().write(to: file)
        if phase.hasSuffix("start") { Thread.sleep(forTimeInterval: 3) }
    }

    /// The words themselves, in either theme. Neither the green nor the color of the text passes.
    @MainActor
    private func isRed(_ button: XCUIElement) -> Bool {
        guard let image = button.screenshot().image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let red = pixels.withUnsafeMutableBytes { raw -> Int in
            guard let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return stride(from: 0, to: raw.count, by: 4).count { Int(raw[$0]) > Int(max(raw[$0 + 1], raw[$0 + 2])) + 50 }
        }
        return red * 100 > image.width * image.height
    }

    /// Every line can be read and both answers can be reached, by scrolling when they do not fit.
    @MainActor
    private func checkLargeQuestion() {
        let alert = app.alerts["Redefinir a confiança?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let title = alert.staticTexts["Redefinir a confiança?"].firstMatch
        let text = alert.staticTexts.containing(NSPredicate(format: "label CONTAINS 'já está ilegível'")).firstMatch
        let answers = ["Redefinir confiança", "Cancelar"].map { alert.buttons[$0].firstMatch }
        XCTAssertTrue(text.exists)
        // One line of the title is about 22 points at the usual size.
        XCTAssertGreaterThan(title.frame.height, 30, "The alert kept the usual size")
        XCTAssertGreaterThanOrEqual(title.frame.minY, alert.frame.minY)
        shot("large-question")
        // Short steps, so that no line is jumped over.
        func drag(_ from: CGFloat, _ to: CGFloat) {
            let start = alert.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
            start.press(forDuration: 0.05, thenDragTo: alert.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        /// The buttons may stay still below the text or scroll with it.
        var end: CGFloat { min(alert.frame.maxY, app.frame.maxY, answers.map(\.frame.minY).min() ?? 0) + 1 }
        for _ in 0..<20 where text.frame.maxY > end { drag(0.35, 0.15) }
        XCTAssertLessThanOrEqual(text.frame.maxY, end, "The end of the text cannot be read")
        shot("large-question-end")
        for answer in answers {
            for _ in 0..<6 where !answer.isHittable || !alert.frame.insetBy(dx: -1, dy: -1).contains(answer.frame) {
                if answer.frame.midY > alert.frame.midY { drag(0.8, 0.6) } else { drag(0.6, 0.8) }
            }
            XCTAssertTrue(answer.isHittable && alert.frame.insetBy(dx: -1, dy: -1).contains(answer.frame), "Out of reach")
        }
        answers[1].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
    }

    private let damage = "Não foi possível verificar as identidades salvas"

    @MainActor
    func testResetKeepsTheAddedMachines() throws {
        XCUIDevice.shared.orientation = .portrait
        launch("-sample-broken-trust")
        check(damage)
        // What the owner added stays. The list that nobody verified does not, and nothing can be added.
        XCTAssertTrue(app.buttons["row-alfa"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["row-barco"].exists)
        XCTAssertFalse(app.buttons["add-machine"].firstMatch.isEnabled)
        let retry = app.buttons["retry-storage"].firstMatch, reset = app.buttons["reset-trust"].firstMatch
        XCTAssertEqual(reset.label, "Redefinir confiança…")
        XCTAssertLessThan(retry.frame.maxY, reset.frame.midY)
        XCTAssertTrue(isRed(reset))
        XCTAssertFalse(isRed(retry))
        shot("damage")
        if !pad { try mark("reset-start") }
        tap("retry-storage")
        check(damage)
        tap("reset-trust")
        let alert = app.alerts["Redefinir a confiança?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Se houver textos não salvos, eles continuam neste aparelho.'")).firstMatch.exists)
        shot("question")
        alert.buttons["Cancelar"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        check(damage)
        tap("reset-trust")
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Redefinir confiança"].tap()
        XCTAssertTrue(app.buttons["row-barco"].waitForExistence(timeout: 10), "The list did not come back")
        XCTAssertTrue(app.buttons["row-alfa"].exists)
        XCTAssertFalse(app.staticTexts[damage].exists)
        XCTAssertTrue(app.buttons["add-machine"].firstMatch.isEnabled)
        shot("after")
        if !pad { try mark("reset-stop") }
        // The list comes from the disk again: the reset was saved.
        app.launchArguments = ["-sample-machines"]
        app.launch()
        XCTAssertTrue(app.buttons["row-alfa"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts[damage].exists)
    }

    @MainActor
    func testOtherStatesAndSizes() {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        launch("-sample-no-space")
        check("O Tailterm não conseguiu preparar o armazenamento")
        XCTAssertFalse(app.buttons["reset-trust"].exists)
        tap("retry-storage")
        check("Falta espaço neste aparelho. Libere espaço e tente de novo.")
        shot("storage")

        launch("-sample-broken-registry", theme: "dark")
        check("Por segurança, novas conexões estão bloqueadas. Suas máquinas e seus textos não salvos continuam neste aparelho.")
        XCTAssertTrue(isRed(app.buttons["reset-trust"].firstMatch))
        shot("registry-dark")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["reset-trust"].waitForExistence(timeout: 5))
        shot("registry-landscape")
        // On an iPad turning exchanges the list for another one. The way out still asks.
        for side in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = side
            Thread.sleep(forTimeInterval: 1)
            tap("reset-trust")
            let question = app.alerts["Redefinir a confiança?"]
            XCTAssertTrue(question.waitForExistence(timeout: 5), "Refused without a word after turning")
            question.buttons["Cancelar"].tap()
            XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        }
        // With the question open, once and then twice in a row, it is still there to be answered.
        for sides in [[UIDeviceOrientation.landscapeLeft], [.portrait, .landscapeLeft]] {
            tap("reset-trust")
            let question = app.alerts["Redefinir a confiança?"]
            XCTAssertTrue(question.waitForExistence(timeout: 5))
            for side in sides { XCUIDevice.shared.orientation = side }
            Thread.sleep(forTimeInterval: 2)
            XCTAssertTrue(question.waitForExistence(timeout: 5), "Turning lost the question")
            question.buttons["Cancelar"].tap()
            XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        }
        XCUIDevice.shared.orientation = .portrait

        // The size of the system, which the alert follows too. "-large-sample" changes only the app.
        launch("-sample-broken-trust", "-sample-broken-names",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL")
        check(damage)
        shot("large")
        let reset = app.buttons["reset-trust"].firstMatch
        for _ in 0..<6 where !reset.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertEqual(reset.label, "Redefinir confiança")
        reset.tap()
        checkLargeQuestion()

        if pad {
            launch("-sample-broken-trust", width: 320)
            check(damage)
            shot("narrow")
        }
    }
}
