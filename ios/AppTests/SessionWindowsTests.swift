#if TAILTERMTEST
import Access
@testable import Machines
import Shell
import XCTest
@testable import Tailterm

/// Several windows at the same Machine, until its Session and after it, over the production Access.
@MainActor
final class SessionWindowsTests: XCTestCase {
    private struct NoManual: MachineStore {
        func load() -> [String]? { nil }
        func save(_ value: [String]) {}
    }

    private struct TimedOut: Error {}

    private var access: (any Access)!
    private var registrations: MachineRegistrations!
    /// As the list shows it now: a row without its mark opens nothing.
    private var gaivota: Machine {
        var row = Machine(manual: "gaivota")
        row.mark = try? registrations.mark(of: row.id!)
        return row
    }

    override func setUp() async throws {
        continueAfterFailure = false
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let trust = TrustStore(adapter: TestTrustStorage(), directory: folder, manual: NoManual(), hasDrafts: { false })
        registrations = await trust.registrations
        access = try XCTUnwrap(TestComposition.access(trust: trust), "Run ios/Scripts/check.sh")
    }

    override func tearDown() async throws {
        while let live = Sessions.shared[gaivota] { Sessions.shared.remove(live); live.disconnect() }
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

    private func start(_ window: ConnectionWindow) { window.connect(gaivota, user: "demo", access: access) }

    private func question(_ window: ConnectionWindow) -> ConnectionWindow.Question? {
        if case .question(let value) = window.sheet { value } else { nil }
    }

    /// One window asks, the other waits, and one answer opens the Session of both.
    private func pair() async throws -> (ConnectionWindow, ConnectionWindow, LiveSession) {
        let first = ConnectionWindow(), second = ConnectionWindow()
        start(first)
        try await until("the question") { question(first) != nil }
        start(second)
        try await until("the other one waits") { second.elsewhere == first.scene }
        first.trust(try XCTUnwrap(question(first)))
        try await until("both have the Session") { first.session != nil && second.session != nil }
        return (first, second, try XCTUnwrap(first.session))
    }

    private func text(_ live: LiveSession) -> String {
        (0..<live.input.rows).compactMap { live.input.visibleLine($0)?.text }.joined(separator: "\n")
    }

    func testOneAnswerOpensOneSessionThatOneWindowHas() async throws {
        let (first, second, live) = try await pair()
        XCTAssertTrue(second.session === live, "Each window opened its own Session")
        XCTAssertNil(second.elsewhere)
        let holder = try XCTUnwrap(live.holder)
        XCTAssertTrue([first.id, second.id].contains(holder))
        try await until("the prompt") { live.status.canWrite && text(live).contains("demo:~$") }

        // The window that has it closes. The Session stays, free for the other one, with its output.
        let (closing, staying) = holder == first.id ? (first, second) : (second, first)
        closing.leave()
        XCTAssertNil(live.holder)
        live.take(staying.id)
        try await until("the other one writes") { live.status.canWrite }
        live.send(.text("ola"))
        live.send(.key(.enter))
        try await until("the answer") { text(live).contains("Olá do servidor de teste.") }
        XCTAssertTrue(staying.session === live)
        XCTAssertFalse(live.hasEnded)
    }

    /// SwiftUI drops the window with no other notice.
    func testAWindowThatIsGoneFreesItsSession() async throws {
        var window: ConnectionWindow? = ConnectionWindow()
        weak var gone = window
        start(try XCTUnwrap(window))
        try await until("the question") { question(gone!) != nil }
        gone!.trust(try XCTUnwrap(question(gone!)))
        try await until("the Session") { gone!.session != nil }
        let live = try XCTUnwrap(gone!.session)
        XCTAssertEqual(live.holder, gone!.id)
        window = nil
        try await until("the window is gone") { gone == nil }
        try await until("the Session is free") { live.holder == nil }
        XCTAssertFalse(live.hasEnded)
        let next = ConnectionWindow()
        start(next)
        XCTAssertTrue(next.session === live, "It logged in again")
        XCTAssertEqual(live.holder, next.id)
        next.leave()
    }

    /// Leaving while the other window asks answers nothing, and that one opens its Session.
    func testLeavingAWaitingWindowLeavesTheSessionToTheOther() async throws {
        let first = ConnectionWindow(), second = ConnectionWindow()
        start(first)
        try await until("the question") { question(first) != nil }
        start(second)
        try await until("the other one waits") { second.elsewhere == first.scene }
        second.leave()
        first.trust(try XCTUnwrap(question(first)))
        try await until("the Session") { first.session != nil }
        XCTAssertEqual(first.session?.holder, first.id)
        XCTAssertNil(second.session)
        first.leave()
    }

    /// Reconectar on a Machine that left the list opens nothing, and the last output stays in sight.
    func testReconnectingToARemovedMachineOpensNothing() async throws {
        let window = ConnectionWindow()
        start(window)
        try await until("the question") { question(window) != nil }
        window.trust(try XCTUnwrap(question(window)))
        try await until("the Session") { window.session != nil }
        let live = try XCTUnwrap(window.session)
        try await until("the prompt") { live.status.canWrite && text(live).contains("demo:~$") }
        live.send(.text("sair 7"))
        live.send(.key(.enter))
        try await until("the end") { live.hasEnded }
        for (answer, title) in [(Reopening.removed, "gaivota não está mais na lista"), (.choose, "Escolha a máquina na lista")] {
            window.retry(user: { _ in "demo" }, access: access, reopening: { _ in answer })
            try await until("the answer") { window.refusal?.title == title }
            XCTAssertNil(window.refusal?.retry)
            XCTAssertTrue(window.session === live && live.holder == window.id, "The output is gone")
            XCTAssertTrue(text(live).contains("última saída"))
            XCTAssertTrue(Sessions.shared[gaivota] === live)
        }
        // Leaving forgets the answer, and the Session is still there to go back to.
        window.leave()
        XCTAssertNil(window.refusal)
        XCTAssertTrue(window.goBack(to: live))
        XCTAssertNil(window.refusal)
        // Back in the list, it opens a new one.
        window.retry(user: { _ in "demo" }, access: access, reopening: { .open($0) })
        try await until("another Session") { window.session != nil && window.session !== live }
        XCTAssertFalse(Sessions.shared.has(live))
        window.leave()
    }
}
#endif
