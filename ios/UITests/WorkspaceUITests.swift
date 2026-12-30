import UIKit
import XCTest

final class WorkspaceUITests: XCTestCase {
    @MainActor
    func testNavigationAndAppearance() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        defer { device.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["-sample-workspace"]
        for theme in ["light", "dark"] {
            app.launchEnvironment = ["TAILTERM_THEME": theme]
            for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
                device.orientation = orientation
                app.launch()
                let portrait = orientation == .portrait
                let name = "\(theme)-\(portrait ? "portrait" : "landscape")"
                let window = app.windows.firstMatch
                XCTAssertTrue(window.existsOrWait(timeout: 10))
                let deadline = Date().addingTimeInterval(10)
                while (window.frame.height > window.frame.width) != portrait && Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                }
                XCTAssertEqual(window.frame.height > window.frame.width, portrait)
                let machine = app.buttons["machine-1"]
                XCTAssertTrue(machine.existsOrWait(timeout: 10))
                capture(app, "\(name)-machines")
                machine.tap()
                let files = app.buttons["open-files"]
                XCTAssertTrue(files.existsOrWait(timeout: 5))
                let session = capture(app, "\(name)-session")
                if !pad && portrait {
                    try checkStatusBar(session, width: window.frame.width, lightIcons: true)
                }
                if pad && machine.exists {
                    XCTAssertTrue(machine.isSelected)
                    XCTAssertFalse(app.buttons["show-machines"].exists)
                    try checkStatusBar(session, width: window.frame.width, lightIcons: theme == "dark")
                }
                files.tap()
                XCTAssertTrue(app.descendants(matching: .any)["file-entry"].existsOrWait(timeout: 5))
                let panel = capture(app, "\(name)-files")
                if pad {
                    try checkStatusBar(panel, width: window.frame.width, lightIcons: theme == "dark")
                    if portrait {
                        let recording = theme == "light"
                        if recording {
                            try mark("start")
                            Thread.sleep(forTimeInterval: 2)
                        }
                        checkSidebar(app, name: name, recording: recording)
                        if recording {
                            Thread.sleep(forTimeInterval: 1)
                            try mark("stop")
                            Thread.sleep(forTimeInterval: 1)
                        }
                    }
                    app.buttons["close-files"].tap()
                } else {
                    XCTAssertFalse(app.buttons["close-files"].exists)
                    app.navigationBars.buttons.firstMatch.tap()
                }
                XCTAssertTrue(files.existsOrWait(timeout: 5))
                if !pad {
                    app.navigationBars.buttons.firstMatch.tap()
                    XCTAssertTrue(machine.existsOrWait(timeout: 5))
                }
                app.terminate()
            }
        }
    }

    private func mark(_ phase: String) throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("tailterm-navigation-" + phase)
        try Data().write(to: marker)
    }

    @MainActor
    func testDesignWidths() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        let app = XCUIApplication()
        app.launchArguments = ["-sample-workspace"]
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        for theme in ["light", "dark"] {
            for width in [320, 375, 500, 744, 834, 1133, 1194, 1366] {
                app.launchEnvironment = ["TAILTERM_THEME": theme, "TAILTERM_WIDTH": String(width)]
                app.launch()
                XCTAssertTrue(app.descendants(matching: .any)["file-entry"].existsOrWait(timeout: 10))
                XCTAssertEqual(app.staticTexts["prompt"].exists, width >= 834)
                XCTAssertEqual(app.buttons["machine-1"].exists, width == 1366)
                XCTAssertEqual(app.buttons["show-machines"].exists, width > 500 && width < 1366)
                let name = "\(theme)-\(width)pt"
                capture(app, name)
                if width == 834 || width == 1194 {
                    checkSidebar(app, name: name, recording: false)
                }
                app.terminate()
            }
        }
    }

    @MainActor
    private func checkSidebar(_ app: XCUIApplication, name: String, recording: Bool) {
        let machine = app.buttons["machine-1"]
        let toggle = app.buttons["show-machines"]
        XCTAssertFalse(machine.exists)
        toggle.tap()
        XCTAssertTrue(machine.existsOrWait(timeout: 5))
        XCTAssertTrue(machine.isSelected)
        capture(app, "\(name)-sidebar")
        if recording { Thread.sleep(forTimeInterval: 1.5) }
        app.buttons[name.contains("834pt") ? "dismiss-sidebar" : "close-sidebar"].tap()
        XCTAssertTrue(toggle.existsOrWait(timeout: 5))
        XCTAssertFalse(machine.exists)
        XCTAssertTrue(app.staticTexts["prompt"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["file-entry"].exists)
        XCTAssertTrue(app.navigationBars["oficina"].exists)
    }

    @MainActor
    @discardableResult
    private func capture(_ app: XCUIApplication, _ name: String) -> XCUIScreenshot {
        let screenshot = app.windows.firstMatch.screenshot()
        let image = XCTAttachment(screenshot: screenshot)
        image.name = "TTExample-" + name
        image.lifetime = .keepAlways
        add(image)
        return screenshot
    }

    // Sample the actual system pixels, including the clock and the battery.
    // The strip must have one background across all three columns.
    @MainActor
    private func checkStatusBar(_ screenshot: XCUIScreenshot, width points: CGFloat, lightIcons: Bool) throws {
        let image = screenshot.image
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        // Newer phones position the clock below the top 20 pt around the camera.
        let band: CGFloat = !pad && image.size.height > 2 * image.size.width ? 54 : 20
        let size = CGSize(width: image.size.width, height: band * image.size.width / points)
        // UIImage.draw applies the landscape orientation before we read the top row.
        // Cropping its raw CGImage can sample the leading edge of the window instead.
        let renderer = UIGraphicsImageRenderer(size: size)
        let strip = try XCTUnwrap(renderer.image { _ in
            image.draw(at: .zero)
        }.cgImage)
        let width = strip.width
        let height = strip.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        for third in 0..<3 {
            var background = 0
            var foreground = 0
            for y in 0..<height {
                for x in (third * width / 3)..<((third + 1) * width / 3) {
                    let value = pixels[y * width + x]
                    if lightIcons ? value < 60 : value > 220 { background += 1 }
                    if lightIcons ? value > 200 : value < 60 { foreground += 1 }
                }
            }
            print("Status bar: orientation=\(image.imageOrientation.rawValue) size=\(image.size) third=\(third) background=\(background) foreground=\(foreground)")
            XCTAssertGreaterThan(background, width * height / 4, "Status bar background, third \(third)")
            // The SE has only a green charging battery on the right, no white glyph.
            if third == 0 || (third == 2 && pad) {
                XCTAssertGreaterThan(foreground, 10, "Missing status icons, third \(third)")
            }
        }
    }
}

private extension XCUIElement {
    // XCTest waits for its first poll even when a synchronous lookup already
    // sees the destination. Keep the full timeout for pending transitions.
    @MainActor
    func existsOrWait(timeout: TimeInterval) -> Bool {
        exists || waitForExistence(timeout: timeout)
    }
}
