#if TAILTERMTEST && targetEnvironment(simulator)
@testable import Machines
import XCTest
@testable import Tailterm

@MainActor
final class ConnectionScenesTests: XCTestCase {
    private func scene() throws -> UIWindowScene {
        try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    }

    /// The window that asked was closed. Mostrar opens nothing in its place, and the page stays.
    func testMostrarNeverCreatesAWindow() async throws {
        let scenes = ConnectionScenes()
        let waiting = ConnectionWindow(example: Machine(manual: "aurora"), phase: .connecting, elsewhere: true)
        scenes.keep(try scene(), for: waiting)
        let before = UIApplication.shared.openSessions
        scenes.showAsker(of: waiting)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(UIApplication.shared.openSessions, before)
        XCTAssertNotNil(waiting.elsewhere)
        XCTAssertFalse(waiting.showFailed)
    }

    /// The same for the window that has a Session.
    func testShowingAClosedWindowDoesNothing() async throws {
        let before = UIApplication.shared.openSessions
        ConnectionScenes.show(nil) { XCTFail("There was nothing to show") }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(UIApplication.shared.openSessions, before)
    }

    func testFailedSearchActivationReportsOnlyTheCurrentQuestion() throws {
        let scenes = ConnectionScenes()
        let waiting = ConnectionWindow(example: Machine(manual: "aurora"), phase: .connecting, elsewhere: true)
        let asker = try XCTUnwrap(waiting.elsewhere)
        let old = UUID()
        scenes.showSearch(old) { waiting.failedToShow(old) }
        XCTAssertFalse(waiting.showFailed)
        let entry = ConnectionScenes.SearchEntry(scene: ObjectIdentifier(try scene()), activate: { failed in
            failed()
        }, close: {})
        scenes.keep(entry, for: asker)
        scenes.showAsker(of: waiting)
        XCTAssertTrue(waiting.showFailed)
        XCTAssertEqual(ConnectionView.showFailed, "Não foi possível mostrar a outra janela.")
    }

    /// On each touch that fails, the notice leaves, comes back and is announced.
    func testEachFailedMostrarIsSaidAgain() throws {
        let scenes = ConnectionScenes()
        let waiting = ConnectionWindow(example: Machine(manual: "aurora"), phase: .connecting, elsewhere: true)
        var said: [String] = [], shownWhileTrying: [Bool] = []
        waiting.announce = { said.append($0) }
        let entry = ConnectionScenes.SearchEntry(scene: ObjectIdentifier(try scene()), activate: { failed in
            shownWhileTrying.append(waiting.showFailed)
            failed()
        }, close: {})
        scenes.keep(entry, for: try XCTUnwrap(waiting.elsewhere))
        scenes.showAsker(of: waiting)
        scenes.showAsker(of: waiting)
        XCTAssertEqual(shownWhileTrying, [false, false])
        XCTAssertTrue(waiting.showFailed)
        XCTAssertEqual(said, Array(repeating: "Não foi possível mostrar a outra janela.", count: 2))
    }

    func testAClosedWindowLeavesItsPage() throws {
        let scenes = ConnectionScenes()
        let window = ConnectionWindow(example: Machine(manual: "aurora"), phase: .connecting)
        let scene = try scene()
        scenes.keep(scene, for: window)
        scenes.closed(ObjectIdentifier(self))
        XCTAssertNotNil(window.machine)
        scenes.closed(ObjectIdentifier(scene))
        XCTAssertNil(window.machine)
    }
}
#endif
