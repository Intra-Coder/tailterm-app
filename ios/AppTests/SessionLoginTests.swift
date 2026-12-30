#if TAILTERMTEST && targetEnvironment(simulator)
import Access
@testable import Machines
import Shell
import XCTest
@testable import Tailterm

/// The terminal of a real login, over the production Access and the invented shell of the test server.
@MainActor
final class SessionLoginTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        XCTAssertNotNil(TestServer.dialer, "TAILTERM_TEST_PORTS is missing. Run ios/Scripts/check.sh")
    }

    /// The command ended and the connection is alive. A key and a turn that were on their way return.
    func testAKeyAndATurnAfterTheShellEndedDoNotHang() async throws {
        let terminal = try await login()
        try await terminal.send(Array("sair 7\r".utf8))
        // Nobody reads yet, so nothing but the transport knows that the shell ended.
        try await Task.sleep(for: .seconds(1))
        await returns("the key") { try? await terminal.send([97]) }
        await returns("the turn") { try? await terminal.resize(Shell.Grid(columns: 120, rows: 30)) }
        var output: [UInt8] = []
        var end: EndReason?
        while end == nil, let event = await terminal.read() {
            switch event {
            case .stdout(let bytes), .stderr(let bytes): output += bytes
            case .ended(let reason): end = reason
            }
        }
        XCTAssertEqual(end, .remoteExit(7), "The late key changed the reason")
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("última saída"))
        await returns("closing") { await terminal.close() }
    }

    /// The same through the Session, with keys and turns before, during and after the end.
    func testTypingAndTurningThroughTheEndKeepsTheExitCode() async throws {
        let live = LiveSession(Machine(manual: "gaivota"), try await login())
        live.take(SceneID())
        try await until("the Lease") { live.status.canWrite }
        live.send(.text("sair 7"))
        live.send(.key(.enter))
        for step in 0..<500 where !live.hasEnded {
            live.send(.text("a"))
            live.resize(Shell.Grid(columns: 80 + step % 40))
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .ended(let ending) = live.state else { return XCTFail("The end never came") }
        XCTAssertTrue(ending.text.contains("código 7"), ending.text)
        live.send(.text("depois"))
        live.resize(Shell.Grid(columns: 100))
        await returns("the input") { await live.input.drain() }
        live.disconnect()
    }

    /// Reconnecting at the very end, while the old connection is still closing, and then twice in a row.
    func testReconnectingWhileTheOldOneClosesAndTwiceInARow() async throws {
        let (access, mark) = try await access()
        var machine = Machine(manual: "gaivota")
        machine.mark = mark
        let tabs = SessionTabs(source: .init(recordRecent: { _ in }, currentMachine: { .open($0.machine) },
                                             open: { request, _ in
            try await request.presentation.openTab(request, user: "demo", access: access)
        }))
        let window = tabs.window("terminal")
        tabs.open(machine, in: window)
        let tab = try XCTUnwrap(tabs.visible(in: window))
        defer { tabs.close(tab) }
        let page = tab.presentation
        try await until("the question") { if case .question = page.sheet { true } else { false } }
        guard case .question(let question) = page.sheet else { return }
        page.trust(question)
        try await until("the terminal") { tab.live != nil }
        let live = try XCTUnwrap(tab.live)
        for times in [1, 2, 1] {
            try await until("the prompt") { live.status.canWrite && self.text(live).contains("demo:~$") }
            live.send(.text("sair 7"))
            live.send(.key(.enter))
            try await until("the end") { tab.status == .ended }
            for _ in 0..<times { tabs.reconnect(tab) }
            XCTAssertEqual(tab.status, .connecting)
            try await until("the new connection") { tab.status == .connected && live.status.canWrite }
            XCTAssertTrue(tab.live === live)
            XCTAssertTrue(tabs.visible(in: window) === tab)
            XCTAssertEqual(tabs.tabs.count, 1)
            XCTAssertEqual(live.holder, window.inputScene)
            XCTAssertTrue(text(live).contains("último erro"))
        }
        live.send(.text("ola"))
        live.send(.key(.enter))
        try await until("the new connection answers") { self.text(live).contains("Olá do servidor de teste.") }
    }

    func testATabReportsInputLostWhenTheConnectionDrops() async throws {
        for inFlight in [false, true] {
            let terminal = ScriptedTerminal()
            terminal.state.withLock {
                $0.isFull = inFlight
                $0.holdsSize = !inFlight
            }
            let tabs = SessionTabs(source: .init(recordRecent: { _ in }, currentMachine: { .open($0.machine) },
                                                 open: { _, _ in terminal }))
            let window = tabs.window("terminal")
            tabs.open(Machine(manual: "gaivota"), in: window)
            let tab = try XCTUnwrap(tabs.visible(in: window))
            try await until("the lease") { tab.live?.status.canWrite == true }
            let live = try XCTUnwrap(tab.live)
            if !inFlight {
                try await until("resize in transit") { terminal.state.withLock { !$0.waiting.isEmpty } }
            }
            live.send(.text("a"), in: window.inputScene)
            await live.input.drain()
            if inFlight {
                try await until("the input in transit") { terminal.state.withLock { !$0.waiting.isEmpty } }
            }
            terminal.end(.dropped)
            try await until("the ended tab") { tab.status == .ended }
            guard case .ended(let ending) = live.state else { return XCTFail("Missing ending") }
            XCTAssertTrue(ending.text.contains(SessionEnding.unsent))
            XCTAssertTrue(terminal.sent.isEmpty)
            tabs.close(tab)
        }
    }

    func testBrowserApprovalFinishesInBackgroundAndTypingWaitsForTheProbe() async throws {
        let terminal = ScriptedTerminal()
        terminal.state.withLock { $0.holdsProbe = true }
        let browser = AsyncStream<Void>.makeStream()
        let url = try XCTUnwrap(URL(string: "https://example.com"))
        let tabs = SessionTabs(source: .init(recordRecent: { _ in }, currentMachine: { .open($0.machine) },
                                             open: { _, approval in
            approval(url)
            for await _ in browser.stream { break }
            return terminal
        }))
        let window = tabs.window("terminal")
        tabs.open(Machine(manual: "gaivota"), in: window)
        let tab = try XCTUnwrap(tabs.visible(in: window))
        defer { tabs.close(tab) }
        try await until("approval in the browser") { tab.approval == url }
        tabs.didEnterBackground()
        browser.continuation.yield(())
        browser.continuation.finish()
        try await until("the approved terminal") { tab.status == .connected }
        let live = try XCTUnwrap(tab.live)
        XCTAssertFalse(live.status.canWrite)

        tabs.willEnterForeground()
        try await until("probe without a grant") { terminal.state.withLock { $0.probed == 1 } }
        XCTAssertEqual(live.state, .checking)
        live.send(.text("a"), in: window.inputScene)
        await live.input.drain()
        XCTAssertTrue(terminal.sent.isEmpty)

        terminal.answer(0)
        try await until("the probe granted input") { live.status.canWrite }
        live.send(.text("b"), in: window.inputScene)
        try await until("the new key reached the server") { terminal.sent == "b" }
    }

    func testCancellingApprovalOnRetryKeepsAnInitiallyFailedTab() async throws {
        let browser = AsyncStream<Void>.makeStream()
        let url = try XCTUnwrap(URL(string: "https://example.com"))
        var attempts = 0
        let tabs = SessionTabs(source: .init(recordRecent: { _ in }, currentMachine: { .open($0.machine) },
                                             open: { _, approval in
            attempts += 1
            if attempts == 1 { throw AccessError.dropped }
            approval(url)
            for await _ in browser.stream { break }
            throw AccessError.cancelled
        }))
        let window = tabs.window("terminal")
        let machine = Machine(manual: "gaivota")
        tabs.open(machine, in: window)
        let tab = try XCTUnwrap(tabs.visible(in: window))
        defer { tabs.close(tab) }
        try await until("the failed first login") { tab.status == .ended }
        XCTAssertNil(tab.live)
        tabs.reconnect(tab)
        try await until("approval on the retry") { tab.approval == url }
        tabs.cancelApproval(tab)
        XCTAssertNil(tabs.visible(in: window))
        XCTAssertTrue(tabs.tabs.first === tab)
        XCTAssertEqual(tab.status, .ended)
        tabs.open(machine, in: window)
        XCTAssertTrue(tabs.visible(in: window) === tab)
        XCTAssertEqual(attempts, 2)
    }

    func testAConnectingTabDoesNotAskForGroupConfirmation() async throws {
        var tmux = Machine(manual: "gaivota")
        tmux.options = MachineOptions(autoTmux: true)
        let other = Machine(manual: "aurora")
        let browser = AsyncStream<Void>.makeStream()
        let url = try XCTUnwrap(URL(string: "https://example.com"))
        let tabs = SessionTabs(source: .init(recordRecent: { _ in }, currentMachine: { .open($0.machine) },
                                             open: { request, approval in
            if !request.machine.autoTmux {
                approval(url)
                for await _ in browser.stream { break }
                try Task.checkCancellation()
            }
            return ScriptedTerminal()
        }))
        let window = tabs.window("terminal")
        tabs.open(tmux, in: window)
        let first = try XCTUnwrap(tabs.visible(in: window))
        defer { for tab in tabs.tabs { tabs.close(tab) } }
        try await until("the tmux terminal") { first.status == .connected }
        tabs.open(other, in: window)
        let second = try XCTUnwrap(tabs.visible(in: window))
        try await until("a connecting tab without tmux") { second.approval == url }
        let request = try XCTUnwrap(tabs.disconnection())
        XCTAssertEqual(request.count, 2)
        XCTAssertFalse(request.needsConfirmation)
        tabs.disconnect(request)
        XCTAssertTrue(tabs.tabs.isEmpty)
    }

    private func text(_ live: LiveSession) -> String {
        (0..<live.input.rows).compactMap { live.input.visibleLine($0)?.text }.joined(separator: "\n")
    }

    private func login() async throws -> AccessPTY {
        let (access, mark) = try await access()
        let target = Target(machine: try XCTUnwrap(MachineID("gaivota")), loginUser: "demo", mark: mark)
        let link = try await access.connect(target, purpose: .session, ui: Trusting())
        return AccessPTY(try await link.openPTY(), link: link)
    }

    /// With the mark that the list gives to the row. Without one, nothing opens.
    private func access() async throws -> (any Access, IdentityMark) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let trust = TrustStore(adapter: TestTrustStorage(), directory: folder, manual: NoManual(), hasDrafts: { false })
        let mark = try await trust.registrations.mark(of: XCTUnwrap(MachineID("gaivota")))
        return (try XCTUnwrap(TestComposition.access(trust: trust)), mark)
    }

    /// A call that hangs fails the test, and is not waited for.
    private func returns(_ what: String, line: UInt = #line, _ work: @escaping @Sendable () async -> Void) async {
        let done = expectation(description: what)
        Task.detached {
            await work()
            done.fulfill()
        }
        let result = await XCTWaiter().fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(result, .completed, "\(what) never returned", line: line)
    }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "Never happened: \(what)")
    }

    private struct NoManual: MachineStore {
        func load() -> [String]? { nil }
        func save(_ value: [String]) throws { throw StorageFailure.save }
    }

    private struct Trusting: AccessUI {
        let scene = UUID()
        func confirm(_ key: HostKey, for machine: MachineID, attempt: AttemptID) async -> Bool { true }
        func confirmSeed(_ prompt: SeedPrompt, attempt: AttemptID) async -> Bool { false }
        func approval(_ url: ApprovalURL, attempt: AttemptID) {}
        func progress(_ stage: AccessStage, attempt: AttemptID) {}
    }
}
#endif
