#if TAILTERMTEST && targetEnvironment(simulator)
import Access
@testable import Machines
import XCTest
@testable import Tailterm

/// The shell ends and the connection stays. A key and a turn of the device still arrive, late.
final class EndedShellTests: XCTestCase {
    private struct Yes: AccessUI {
        let scene = UUID()
        func confirm(_ key: HostKey, for machine: MachineID, attempt: AttemptID) async -> Bool { true }
        func confirmSeed(_ prompt: SeedPrompt, attempt: AttemptID) async -> Bool { false }
        func approval(_ url: ApprovalURL, attempt: AttemptID) {}
        func progress(_ stage: AccessStage, attempt: AttemptID) {}
    }

    private struct NoManual: MachineStore {
        func load() -> [String]? { nil }
        func save(_ value: [String]) {}
    }

    /// A call that never returns fails the test instead of holding the run.
    private func soon<Value: Sendable>(_ name: String, _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let done = expectation(description: name)
        let task = Task {
            defer { done.fulfill() }
            return try await work()
        }
        guard await XCTWaiter().fulfillment(of: [done], timeout: 5) == .completed else {
            task.cancel()
            throw Stuck(call: name)
        }
        return try await task.value
    }

    private struct Stuck: Error { let call: String }

    func testLateKeyAndTurnDoNotHoldTheConnection() async throws {
        continueAfterFailure = false
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let trust = TrustStore(adapter: TestTrustStorage(), directory: folder, manual: NoManual(), hasDrafts: { false })
        let access = try XCTUnwrap(TestComposition.access(trust: trust), "Run ios/Scripts/check.sh")
        let machine = try XCTUnwrap(MachineID("aurora"))
        let target = Target(machine: machine, loginUser: "demo", mark: try await trust.registrations.mark(of: machine))
        let link = try await soon("login") { try await access.connect(target, purpose: .session, ui: Yes()) }
        let terminal = try await soon("terminal") { try await link.openPTY() }

        try await soon("Ctrl-D") { try await terminal.write([4]) }
        let end = try await soon("the end of the shell") {
            while let output = await terminal.read() {
                if case .ended(let end) = output { return end }
            }
            return .closed
        }
        XCTAssertEqual(end, .exited(0))

        do {
            try await soon("a late key") { try await terminal.write([97]) }
            XCTFail("The channel had ended")
        } catch is AccessError {}
        do {
            try await soon("a late turn") { try await terminal.resize(columns: 120, rows: 40) }
            XCTFail("The channel had ended")
        } catch is AccessError {}
        // Only the channel is over.
        try await soon("probe") { try await link.probe() }
        let other = try await soon("another terminal") { try await link.openPTY() }
        let first = try await soon("its first output") { await other.read() }
        XCTAssertEqual(first, .stdout(Array("tailterm\r\n".utf8)))

        try await soon("close") { await link.close() }
        let last = try await soon("the end") { await link.end() }
        XCTAssertEqual(last, .closed)
    }
}
#endif
