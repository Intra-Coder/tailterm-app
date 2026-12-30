import Foundation
import XCTest

/// Ends a held login: the test server decides when anything connects to one of these ports.
/// Shared by the hosted tests and the interface tests, which check.sh gives the same ports.
enum TestSignal {
    static var ports: String { ProcessInfo.processInfo.environment["TAILTERM_TEST_PORTS"] ?? "" }

    static func send(_ name: String) throws {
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
    }
}
