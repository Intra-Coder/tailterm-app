#if TAILTERMTEST
import Access
@testable import Machines
import XCTest
@testable import Tailterm

/// Several windows at the same Machine, over the production Access. Only a tap on Recusar refuses.
@MainActor
final class ConnectionWindowTests: XCTestCase {
    private struct NoManual: MachineStore {
        func load() -> [String]? { nil }
        func save(_ value: [String]) {}
    }

    private struct TimedOut: Error {}

    private var access: (any Access)!
    private var registrations: MachineRegistrations!
    private var aurora: Machine { row("aurora") }

    /// As the list shows it now: a row without its mark opens nothing.
    private func row(_ name: String) -> Machine {
        var row = Machine(manual: name)
        row.mark = try? registrations.mark(of: row.id!)
        return row
    }

    override func setUp() async throws {
        continueAfterFailure = false
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        // Every test starts with no known identity.
        let trust = TrustStore(adapter: TestTrustStorage(), directory: folder, manual: NoManual(), hasDrafts: { false })
        registrations = await trust.registrations
        access = try XCTUnwrap(TestComposition.access(trust: trust), "Run ios/Scripts/check.sh")
    }

    /// A Session outlives its windows. The next test must log in again.
    override func tearDown() async throws {
        for name in ["aurora", "eco"] { while let live = Sessions.shared[Machine(manual: name)] { Sessions.shared.remove(live); live.disconnect() } }
    }

    private func until(_ what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Never: \(what)", line: line)
                throw TimedOut()
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private func start(_ window: ConnectionWindow) { window.connect(aurora, user: "demo", access: access) }

    /// A window that asks, and others that wait for its answer.
    private func windows(_ count: Int, line: UInt = #line) async throws -> [ConnectionWindow] {
        let windows = (0..<count).map { _ in ConnectionWindow() }
        for (index, window) in windows.enumerated() {
            start(window)
            if index == 0 { try await until("the question", line: line) { window.question != nil } }
            // One after the other, so that they wait in this order.
            else { try await until("the news of the other window", line: line) { window.elsewhere == windows[0].scene } }
        }
        return windows
    }

    /// It once refused for everybody in most of the runs, but not in all.
    func testLeavingNeverRefusesForTheOthers() async throws {
        for run in 0..<50 {
            let all = try await windows(2)
            // Back, or the same Machine again: then it waits behind the other one.
            if run.isMultiple(of: 2) { all[0].leave() } else { start(all[0]) }
            try await until("the question passes on") { all[1].question != nil || all[1].isOver }
            _ = try XCTUnwrap(all[1].question, "Run \(run): refused, and nobody refused")
            XCTAssertNil(all[1].elsewhere)
            if !run.isMultiple(of: 2) { try await until("the first one waits") { all[0].elsewhere == all[1].scene } }
            all.forEach { $0.leave() }
        }
    }

    func testAClosedWindowEndsItsLoginAndHandsTheQuestionOn() async throws {
        var all = try await windows(2)
        let other = all.removeLast()
        weak var closed = all[0]
        all = []
        try await until("the closed window is gone") { closed == nil }
        try await until("the question passes on") { other.question != nil || other.isOver }
        other.trust(try XCTUnwrap(other.question))
        try await until("the other one logs in") { other.session != nil }
        other.leave()
    }

    /// Mostrar leads to `elsewhere`.
    func testWaitingWindowsFollowTheQuestion() async throws {
        let all = try await windows(3)
        let first = try XCTUnwrap(all[0].question)
        all[0].leave()
        try await until("the second one asks") { all[1].question != nil }
        // A new question is a new sheet, which counts its own half second.
        XCTAssertNotEqual(all[1].question?.id, first.id)
        XCTAssertEqual(all[1].question?.key, first.key)
        try await until("the third one follows") { all[2].elsewhere == all[1].scene }
        XCTAssertNil(all[2].question)
        all[1].trust(try XCTUnwrap(all[1].question))
        try await until("the answer serves both") { all[1].session != nil && all[2].session != nil }
        XCTAssertNil(all[2].elsewhere)
        all.forEach { $0.leave() }
    }

    func testCancellingAWaitingWindowLeavesTheQuestionOpen() async throws {
        let all = try await windows(2)
        let question = try XCTUnwrap(all[0].question)
        all[1].leave()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(all[0].question, question)
        all[0].trust(question)
        try await until("the first one logs in") { all[0].session != nil }
        XCTAssertNil(all[1].machine)
        all[0].leave()
    }

    func testARefusalCountsForEveryWaitingWindow() async throws {
        let all = try await windows(2)
        all[0].refuse(try XCTUnwrap(all[0].question))
        try await until("both end") { all[0].isOver && all[1].isOver }
        for window in all { XCTAssertEqual(window.phase, .ended(.failed(.declined, machine: "aurora"))) }
    }

    func testOnlyTheWindowThatDidNotComeForwardSaysSo() async throws {
        let all = try await windows(2)
        var said: [String] = []
        all[1].announce = { said.append($0) }
        all[1].failedToShow(UUID())
        XCTAssertFalse(all[1].showFailed)
        XCTAssertEqual(said, [])
        all[1].failedToShow(all[0].scene)
        XCTAssertTrue(all[1].showFailed)
        all[1].showingAsker()
        XCTAssertFalse(all[1].showFailed)
        all[1].failedToShow(all[0].scene)
        XCTAssertTrue(all[1].showFailed)
        XCTAssertEqual(said, Array(repeating: ConnectionView.showFailed, count: 2))
        all[0].leave()
        try await until("the question passes on") { all[1].question != nil }
        XCTAssertFalse(all[1].showFailed)
        all[1].leave()
    }

    /// The news that a page closed may come when the next one is already open.
    func testLateNewsOfAPageDoesNotCloseTheNext() async throws {
        let window = ConnectionWindow()
        window.connect(row("eco"), user: "demo", access: access)
        try await until("the question") { window.question != nil }
        window.trust(try XCTUnwrap(window.question))
        try await until("the page") { window.page != nil }
        let first = try XCTUnwrap(window.page)
        window.openPage()
        let second = try XCTUnwrap(window.page)
        XCTAssertNotEqual(first, second)
        window.close(first, failed: true)
        XCTAssertEqual(window.page, second)
        XCTAssertFalse(window.pageFailed)
        window.close(second, failed: true)
        XCTAssertNil(window.page)
        XCTAssertTrue(window.pageFailed)
        window.leave()
    }

    func testRetryConnectsOnlyToAMachineOfTheList() async throws {
        let window = ConnectionWindow()
        start(window)
        try await until("the question") { window.question != nil }
        window.refuse(try XCTUnwrap(window.question))
        try await until("the end") { window.isOver }
        window.retry(user: { _ in "demo" }, access: access, reopening: { _ in .choose })
        try await until("only the owner can say") { window.phase == .ended(.choose(aurora)) }
        window.retry(user: { _ in "demo" }, access: access, reopening: { _ in .removed })
        let removed = ConnectionEnding.missing(aurora)
        XCTAssertNil(removed.retry)
        try await until("the answer") { window.phase == .ended(removed) }
        window.retry(user: { _ in "demo" }, access: access, reopening: { .open($0) })
        try await until("the question again") { window.question != nil }
        window.leave()
    }
}

private extension ConnectionWindow {
    var question: Question? { if case .question(let value) = sheet { value } else { nil } }
    var page: Page? { if case .approval(let value) = sheet { value } else { nil } }
    var isOver: Bool { if case .ended = phase { true } else { false } }
}
#endif
