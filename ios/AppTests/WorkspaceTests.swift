import UIKit
import WorkspaceLayout
import XCTest
@testable import Tailterm

final class WorkspaceTests: XCTestCase {
    #if DEBUG
    func testDebugHasItsOwnAppContainer() {
        XCTAssertEqual(Bundle.main.bundleIdentifier, "tech.intrador.tailterm.teste")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "Tailterm teste")
    }
    #endif

    @MainActor
    func testFontAndColumnsAtDesignWidths() throws {
        let font = try XCTUnwrap(UIFont(name: "JetBrainsMono-Regular", size: 12))
        XCTAssertEqual(TerminalStyle.font.fontName, font.fontName)
        let page = Page.files(1, fromSession: true)
        let widths: [(CGFloat, Int?)] = [(744, nil), (834, 63), (1133, 105), (1194, 113), (1366, 98)]
        for (width, expected) in widths {
            let layout = page.layout(size: CGSize(width: width, height: 800), compact: false)
            XCTAssertEqual(layout.terminalColumns, expected, "width \(width)")
            XCTAssertEqual(layout.sidebar == .fixed, width == 1366)
        }
    }

    @MainActor
    func testCompactBackKeepsOrigin() {
        let page = Page.files(1, fromSession: true)
        XCTAssertEqual(page.path, [.session(1), page])
        XCTAssertEqual(page.back, .session(1))
        XCTAssertEqual(Page.files(1, fromSession: false).back, .machines)
        let layout = page.layout(size: CGSize(width: 932, height: 430), compact: true)
        XCTAssertEqual(layout.sidebar, .stack)
        XCTAssertEqual(layout.files, .replacingTerminal)
    }
}
