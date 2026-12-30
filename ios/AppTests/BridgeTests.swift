#if TAILTERMTEST && targetEnvironment(simulator)
import Access
import Foundation
import Synchronization
import TransportBridge
import XCTest
@testable import Tailterm

/// The generated framework, through the bridge, against the SSH server that check.sh runs on this
/// Mac. No connection leaves the loopback.
final class BridgeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCTAssertNotNil(TestServer.dialer, "TAILTERM_TEST_PORTS is missing. Run ios/Scripts/check.sh")
    }

    /// Each call that waits gets a thread of its own, as Access does.
    private func alone<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue(label: "tailterm.test").async { continuation.resume(with: Result(catching: work)) }
        }
    }

    private static func open(_ machine: String) throws -> any SSHConnection {
        let dialer = try XCTUnwrap(TestServer.dialer)
        return try dialer.connection(to: XCTUnwrap(TestServer.address(machine)), forwardPort: 0)
    }

    /// Connects, logs in and answers the first question.
    private static func start(_ machine: String, trusted: Bool = true, user: String = "demo") throws -> any SSHConnection {
        let connection = try open(machine)
        try connection.connect()
        try connection.login(user: user)
        guard case .hostKey(let key, let question, let rekey) = connection.next() else {
            throw Unexpected.event
        }
        XCTAssertFalse(rekey)
        XCTAssertTrue(String(decoding: key, as: UTF8.self).contains("ssh-ed25519"))
        try connection.answer(question, trusted: trusted)
        return connection
    }

    private enum Unexpected: Error { case event }

    private static func assertEnds(_ connection: any SSHConnection, _ code: SSHCode, line: UInt = #line) {
        for _ in 1...3 { XCTAssertEqual(connection.next(), .ended(code), line: line) }
    }

    private static func assertThrows(_ code: SSHCode, line: UInt = #line, _ work: () throws -> Void) {
        XCTAssertThrowsError(try work(), line: line) { XCTAssertEqual($0 as? SSHCode, code, line: line) }
    }

    func testTerminalCarriesBytesBothWaysAndTheEndIsKept() async throws {
        try await alone {
            let connection = try Self.start("aurora")
            XCTAssertEqual(connection.next(), .loggedIn)
            try connection.probe()
            let terminal = try connection.openTerminal(command: [], columns: 80, rows: 24)
            func read(_ count: Int) -> [UInt8] {
                var all: [UInt8] = []
                while all.count < count, case .data(let bytes, false) = terminal.read() { all += bytes }
                return all
            }
            XCTAssertEqual(read(10), Array("tailterm\r\n".utf8))
            let sent: [UInt8] = [0, 255, 10, 0xC3, 0xA9] + [UInt8](repeating: 7, count: 100_000)
            // One writer and one reader at a time, on different threads.
            let writer = DispatchQueue(label: "tailterm.test.writer")
            writer.async {
                do { try terminal.write(sent) } catch { XCTFail("The write failed") }
            }
            XCTAssertEqual(read(sent.count), sent)
            try terminal.resize(columns: 120, rows: 40)
            Self.assertThrows(.invalidArgument) { try terminal.resize(columns: 0, rows: 40) }
            connection.close()
            connection.close()
            XCTAssertEqual(terminal.read(), .ended(.closed))
            XCTAssertEqual(terminal.read(), .ended(.closed))
            Self.assertEnds(connection, .closed)
        }
    }

    func testRefusedChannelsNameTheirCause() async throws {
        try await alone {
            let connection = try Self.start("aurora", user: "sem-sftp")
            XCTAssertEqual(connection.next(), .loggedIn)
            // This login has no SFTP. The server runs no command.
            XCTAssertEqual(try connection.run(Array("true".utf8)).read(), .ended(.commandRefused))
            Self.assertThrows(.filesUnavailable) { _ = try connection.openFiles() }
            Self.assertThrows(.wrongState) { _ = try connection.openLoopback() }
            connection.close()
        }
    }

    /// Access looks for the end of the connection from a task while the question is open.
    func testATaskMayProbeUntilTheKeyIsAccepted() async throws {
        let (connection, question) = try await alone {
            let connection = try Self.open("aurora")
            try connection.connect()
            try connection.login(user: "demo")
            guard case .hostKey(_, let question, _) = connection.next() else { throw Unexpected.event }
            return (connection, question)
        }
        Self.assertThrows(.wrongState) { try connection.probe() }
        try await alone {
            try connection.answer(question, trusted: true)
            XCTAssertEqual(connection.next(), .loggedIn)
            try connection.probe()
            connection.close()
        }
    }

    func testRefusedIdentityEndsBeforeLogin() async throws {
        try await alone {
            Self.assertEnds(try Self.start("aurora", trusted: false), .hostKeyRefused)
        }
    }

    func testLoginRefusalAndItsBannerArriveInOrder() async throws {
        try await alone {
            Self.assertEnds(try Self.start("cedro"), .loginRefused)
            let policy = try Self.start("duna")
            guard case .banner(let text) = policy.next() else { return XCTFail("No banner") }
            XCTAssertTrue(String(decoding: text, as: UTF8.self).hasPrefix("tailscale: tailnet policy"))
            Self.assertEnds(policy, .loginRefused)
        }
    }

    func testApprovalWaitsWithoutHoldingOtherCalls() async throws {
        try await alone {
            for (signal, granted) in [("grant", true), ("deny", false)] {
                let connection = try Self.start("eco")
                guard case .banner(let request) = connection.next() else { return XCTFail("No banner") }
                XCTAssertTrue(String(decoding: request, as: UTF8.self).contains("https://login.tailscale.com/a/exemplo"))
                // Another connection works while this login is held.
                let other = try Self.start("aurora")
                XCTAssertEqual(other.next(), .loggedIn)
                other.close()
                try TestSignal.send(signal)
                if granted {
                    guard case .banner = connection.next() else { return XCTFail("No second banner") }
                    XCTAssertEqual(connection.next(), .loggedIn)
                    connection.close()
                } else { Self.assertEnds(connection, .loginRefused) }
            }
        }
    }

    func testNothingAnswers() async throws {
        try await alone {
            let connection = try Self.open("fiorde")
            Self.assertThrows(.unreachable) { try connection.connect() }
            connection.close()
        }
    }

    /// The product's own entry keeps its rules in this build too. Nothing is dialled here.
    func testProductDialerTakesOnlyLiterals() async throws {
        try await alone {
            Self.assertThrows(.invalidArgument) { _ = try TransportDialer().connection(to: "aurora", forwardPort: 0) }
            Self.assertThrows(.invalidArgument) { _ = try TransportDialer().connection(to: "100.90.20.1:2222", forwardPort: 0) }
            try TransportDialer().connection(to: "100.90.20.1", forwardPort: 0).close()
        }
    }

    func testHundredCyclesOfOpenAndCancelLeaveNothingBehind() async throws {
        final class Kept: @unchecked Sendable { weak var connection: (any SSHConnection)? }

        /// Cancels in a different phase each time, always with a reader waiting in next().
        @Sendable func cycle(_ phase: Int) throws -> Kept {
            let kept = Kept()
            try autoreleasepool {
                let connection = try Self.open(phase == 3 ? "eco" : "aurora")
                kept.connection = connection
                try connection.connect()
                if phase == 0 { return connection.close() }
                try connection.login(user: "demo")
                guard case .hostKey(_, let question, _) = connection.next() else { throw Unexpected.event }
                if phase > 1 {
                    try connection.answer(question, trusted: true)
                    let event = connection.next()
                    if phase == 2 { XCTAssertEqual(event, .loggedIn) }
                }
                let terminal = phase == 2 ? try connection.openTerminal(command: [], columns: 80, rows: 24) : nil
                let reader = DispatchQueue(label: "tailterm.test.reader")
                let done = DispatchSemaphore(value: 0)
                let thread = Mutex<thread_act_t?>(nil)
                reader.async {
                    thread.withLock { $0 = pthread_mach_thread_np(pthread_self()) }
                    autoreleasepool { XCTAssertEqual(connection.next(), .ended(.closed)) }
                    done.signal()
                }
                // Otherwise close could come first, and nothing would have been waiting.
                XCTAssertTrue(Self.waits(thread), "The reader never waited in next()")
                connection.close()
                XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
                reader.sync {}
                if let terminal { XCTAssertNotEqual(terminal.read(), .eof) }
            }
            return kept
        }

        try await alone {
            for phase in 0...3 { _ = try cycle(phase) }
            let sockets = Self.descriptors()
            let memory = Self.footprint()

            // The measure sees a connection that nobody closed.
            let forgotten = try (0..<4).map { _ in
                let connection = try Self.open("aurora")
                try connection.connect()
                return connection
            }
            XCTAssertGreaterThanOrEqual(Self.descriptors(), sockets + 4)
            forgotten.forEach { $0.close() }

            let kept = try (0..<100).map { try cycle($0 % 4) }
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline, kept.contains(where: { $0.connection != nil }) || Self.descriptors() > sockets {
                Thread.sleep(forTimeInterval: 0.1)
            }
            XCTAssertEqual(kept.count { $0.connection != nil }, 0, "Connections still in memory")
            XCTAssertLessThanOrEqual(Self.descriptors(), sockets, "Sockets still open")
            XCTAssertLessThan(Self.footprint(), memory + 24_000_000, "Memory grew")
        }
    }

    /// Whether that thread stopped running, for longer than a moment inside the framework.
    private static func waits(_ thread: borrowing Mutex<thread_act_t?>) -> Bool {
        let deadline = Date().addingTimeInterval(10)
        var still = 0
        while still < 5, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.001)
            guard let port = thread.withLock({ $0 }) else { continue }
            var info = thread_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
                }
            }
            still = result == KERN_SUCCESS && info.run_state == TH_STATE_WAITING ? still + 1 : 0
        }
        return still == 5
    }

    /// Open sockets of this process.
    private static func descriptors() -> Int {
        (0..<getdtablesize()).count { descriptor in
            var info = stat()
            return fstat(descriptor, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK
        }
    }

    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        XCTAssertEqual(result, KERN_SUCCESS)
        return Int(info.phys_footprint)
    }
}
#endif
