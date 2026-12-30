import Darwin
import Dispatch
import Foundation
import notify
import XCTest

/// Advances a held login through the test server or an example through its launch-specific channel.
/// The hosted tests and the interface tests receive the same server ports from check.sh.
enum TestSignal {
    static var ports: String { ProcessInfo.processInfo.environment["TAILTERM_TEST_PORTS"] ?? "" }

    @MainActor
    static func channel(for app: XCUIApplication) -> String {
        let channel = UUID().uuidString
        app.launchEnvironment["TAILTERM_SAMPLE_EVENTS"] = channel
        return channel
    }

    static func post(_ event: String, on channel: String, line: UInt = #line) {
        XCTAssertEqual(notify_post(address(event, on: channel)), 0,
                       "Could not post example event \(event)", line: line)
    }

    static func queueQuestion(on channel: String) {
        let queued = XCTestExpectation(description: "Seed question waiting behind the sheet")
        var registration: Int32 = 0
        let status = notify_register_dispatch(address("seed-question-queued", on: channel), &registration, .global()) { _ in
            queued.fulfill()
        }
        guard status == 0 else { return XCTFail("Could not observe the queued question") }
        defer { _ = notify_cancel(registration) }
        post("query-again", on: channel)
        XCTAssertEqual(XCTWaiter.wait(for: [queued], timeout: 12), .completed)
    }

    static func closeWindow(_ event: String, on channel: String, line: UInt = #line) {
        let closed = XCTestExpectation(description: "Example window closed")
        var registration: Int32 = 0
        let status = notify_register_dispatch(address("window-closed", on: channel), &registration, .global()) { _ in closed.fulfill() }
        guard status == 0 else { return XCTFail("Could not observe the example window closing", line: line) }
        defer { _ = notify_cancel(registration) }
        post(event, on: channel, line: line)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 8), .completed, "The example window stayed open", line: line)
    }

    private static func address(_ event: String, on channel: String) -> String {
        "tech.intrador.tailterm.tests.\(channel).\(event)"
    }

    /// Wait for the server to apply the decision before inspecting the next page.
    static func answer(_ name: String, matched: Bool, line: UInt = #line) async throws {
        let reply: UInt8 = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result {
                    try signal(name) { socket in
                        var descriptor = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
                        var byte: UInt8 = 0
                        guard poll(&descriptor, 1, 5000) == 1, recv(socket, &byte, 1, 0) == 1 else {
                            throw TestSignalError.noReply
                        }
                        return byte
                    }
                })
            }
        }
        XCTAssertEqual(reply, matched ? 1 : 0, name, line: line)
    }

    private enum TestSignalError: Error { case noReply }

    static func send(_ name: String) throws {
        try signal(name) { _ in }
    }

    private static func signal<T>(_ name: String, connected: (Int32) throws -> T) throws -> T {
        let all = try JSONDecoder().decode([String: UInt16].self, from: Data(ports.utf8))
        let port = try XCTUnwrap(all[name])
        let socket = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(result, 0)
        return try connected(socket)
    }
}
