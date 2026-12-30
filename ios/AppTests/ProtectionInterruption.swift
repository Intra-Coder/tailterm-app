import XCTest

/// A UI test owns the actual process. Every launch uses a disposable, synthetic
/// service and root. Termination tests reopening, not power-loss durability.
final class ProtectionInterruption: XCTestCase {
    @MainActor
    func testReopenAtEachCommitBoundary() throws {
        for step in ["installed", "writing", "createdKey", "published", "written"] {
            let app = XCUIApplication()
            let id = UUID().uuidString
            app.launchEnvironment = ["TAILTERM_PROTECTION_TEST": id, "TAILTERM_CHECKPOINT": step]
            app.launch()
            let stopped = app.descendants(matching: .any)["protection-waiting"]
            XCTAssertTrue(stopped.waitForExistence(timeout: 8), "missing checkpoint \(step)")
            app.terminate()
            app.launchEnvironment["TAILTERM_REOPEN"] = "1"
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)["protection-verified"].waitForExistence(timeout: 8),
                          "failed to reopen at \(step)")
            app.terminate()
        }
    }
}
