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

    private func registry(resolve: @escaping @MainActor (ConnectionIdentity) async -> Reopening = { .open($0.machine) }) -> SessionTabs {
        let access = access
        return SessionTabs(source: .init(recordRecent: { _ in }, currentMachine: resolve, open: { request, _ in
            try await request.presentation.openTab(request, user: "demo", access: access)
        }))
    }

    private func question(_ tab: SessionTab) -> ConnectionWindow.Question? {
        if case .question(let value) = tab.presentation.sheet { value } else { nil }
    }

    private func trust(_ tab: SessionTab) async throws -> LiveSession {
        try await until("the question") { question(tab) != nil }
        tab.presentation.trust(try XCTUnwrap(question(tab)))
        try await until("the terminal") { tab.live != nil }
        return try XCTUnwrap(tab.live)
    }

    private func text(_ live: LiveSession) -> String {
        (0..<live.input.rows).compactMap { live.input.visibleLine($0)?.text }.joined(separator: "\n")
    }

    func testOneAnswerOpensOneSessionThatOneWindowHas() async throws {
        let tabs = registry()
        let first = tabs.window("first"), second = tabs.window("second")
        tabs.open(gaivota, in: first)
        let tab = try XCTUnwrap(tabs.visible(in: first))
        defer { tabs.close(tab) }
        try await until("the question") { question(tab) != nil }
        tabs.open(gaivota, in: second)
        XCTAssertEqual(tabs.tabs.count, 1)
        XCTAssertNil(tabs.visible(in: second))
        let live = try await trust(tab)
        XCTAssertEqual(live.holder, first.inputScene)
        try await until("the prompt") { live.status.canWrite && text(live).contains("demo:~$") }

        tabs.closeWindow("first")
        XCTAssertNil(live.holder)
        tabs.open(gaivota, in: second)
        try await until("the other one writes") { live.status.canWrite }
        live.send(.text("ola"), in: second.inputScene)
        live.send(.key(.enter), in: second.inputScene)
        try await until("the answer") { text(live).contains("Olá do servidor de teste.") }
        XCTAssertTrue(tabs.visible(in: second)?.live === live)
        XCTAssertFalse(live.hasEnded)
    }

    func testAWindowThatIsGoneFreesItsSession() async throws {
        let tabs = registry()
        var window: SessionTabWindow? = tabs.window("first")
        weak var gone = window
        tabs.open(gaivota, in: try XCTUnwrap(window))
        let tab = try XCTUnwrap(tabs.visible(in: try XCTUnwrap(window)))
        defer { tabs.close(tab) }
        let live = try await trust(tab)
        XCTAssertEqual(live.holder, window?.inputScene)
        tabs.closeWindow("first")
        window = nil
        try await until("the window is gone") { gone == nil }
        try await until("the Session is free") { live.holder == nil }
        XCTAssertFalse(live.hasEnded)
        let next = tabs.window("next")
        tabs.open(gaivota, in: next)
        XCTAssertTrue(tabs.visible(in: next)?.live === live, "It logged in again")
        XCTAssertEqual(live.holder, next.inputScene)
    }

    /// An explicitly new tab waits for the same key. Cancelling it answers nothing.
    func testLeavingAWaitingWindowLeavesTheSessionToTheOther() async throws {
        let tabs = registry()
        let first = tabs.window("first"), second = tabs.window("second")
        tabs.open(gaivota, in: first)
        let one = try XCTUnwrap(tabs.visible(in: first))
        defer { tabs.close(one) }
        try await until("the question") { question(one) != nil }
        tabs.open(gaivota, in: second, new: true)
        let two = try XCTUnwrap(tabs.visible(in: second))
        defer { tabs.close(two) }
        try await until("the other one waits") { two.presentation.elsewhere == one.presentation.scene }
        tabs.cancelLogin(two)
        let live = try await trust(one)
        XCTAssertEqual(live.holder, first.inputScene)
        XCTAssertNil(two.live)
        XCTAssertNil(tabs.visible(in: second))
    }

    func testClosingATabLeavesTheOtherWindowsTerminalInPlace() async throws {
        let tabs = registry()
        let first = tabs.window("first"), second = tabs.window("second")
        tabs.open(gaivota, in: first)
        let a = try XCTUnwrap(tabs.visible(in: first))
        defer { tabs.close(a) }
        _ = try await trust(a)
        tabs.open(gaivota, in: second, new: true)
        let b = try XCTUnwrap(tabs.visible(in: second))
        defer { tabs.close(b) }
        try await until("the second terminal") { b.live?.status.canWrite == true }
        let other = try XCTUnwrap(b.live)

        tabs.close(a)
        XCTAssertNil(tabs.visible(in: first))
        XCTAssertEqual(first.focusMachine, gaivota.rowID)
        XCTAssertTrue(tabs.visible(in: second)?.live === other)
        XCTAssertEqual(other.holder, second.inputScene)
        other.send(.text("ola"), in: second.inputScene)
        other.send(.key(.enter), in: second.inputScene)
        try await until("the other window sends") { text(other).contains("Olá do servidor de teste.") }
    }

    func testReconnectingToARemovedMachineOpensNothing() async throws {
        var answer = Reopening.removed
        let tabs = registry { _ in answer }
        let window = tabs.window("first")
        tabs.open(gaivota, in: window)
        let tab = try XCTUnwrap(tabs.visible(in: window))
        defer { tabs.close(tab) }
        let live = try await trust(tab)
        try await until("the prompt") { live.status.canWrite && text(live).contains("demo:~$") }
        live.send(.text("sair 7"))
        live.send(.key(.enter))
        try await until("the end") { tab.status == .ended }
        for (next, title) in [(Reopening.removed, "gaivota não está mais na lista"), (.choose, "Escolha a máquina na lista")] {
            answer = next
            tabs.reconnect(tab)
            try await until("the answer") { tab.presentation.refusal?.title == title }
            XCTAssertNil(tab.presentation.refusal?.retry)
            XCTAssertTrue(tab.live === live && live.holder == window.inputScene)
            XCTAssertTrue(text(live).contains("última saída"))
            XCTAssertTrue(tabs.tabs.first === tab)
        }
        tabs.show(.machines, in: window)
        tabs.open(gaivota, in: window)
        XCTAssertTrue(tabs.visible(in: window)?.live === live)
        answer = .open(gaivota)
        tabs.reconnect(tab)
        try await until("the new connection in the same terminal") { tab.status == .connected && live.status.canWrite }
        XCTAssertTrue(tab.live === live)
        XCTAssertTrue(text(live).contains("última saída"))
        XCTAssertNil(tab.presentation.refusal)
    }
}
#endif
