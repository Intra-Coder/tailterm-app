#if TAILTERMTEST && targetEnvironment(simulator)
import Access
import FileBrowser
import FileListing
import Foundation
@testable import Machines
import Synchronization
import XCTest
@testable import Tailterm

private final class Store<Value: Sendable>: MachineStore {
    private let value = Mutex<Value?>(nil)
    func load() -> Value? { value.withLock { $0 } }
    func save(_ newValue: Value) { value.withLock { $0 = newValue } }
}

final class FilesBridgeTests: XCTestCase {
    /// Every byte crosses the generated bridge and SSH on loopback. The server
    /// withholds the first READLINK and ends SFTP only on receipt of the second.
    func testRealLinkReadsWakeAndLeaveLoading() async throws {
        let trust = TrustStore(testing: TestTrustStorage(), registrations: MachineRegistrations(store: Store<Data>()),
                               manual: Store<[String]>())
        let access = try XCTUnwrap(TestComposition.access(trust: trust))
        let machine = try XCTUnwrap(MachineID("aurora"))
        let target = Target(machine: machine, loginUser: "demo", mark: try await trust.registrations.mark(of: machine))
        let link = try await access.connect(target, purpose: .files, ui: TestUI())
        let channels = try await link.openFiles()
        let stream = try await channels.openDownload(Array("/demo/Documentos/Projetos/Notas.txt".utf8))
        let piece = try await stream.next()
        XCTAssertTrue(piece.last)
        XCTAssertEqual(piece.bytes, Array("Notas de exemplo.\n".utf8))
        stream.close()

        let remote = SFTPVisit(channels) { _ in }
        let browser = FileBrowser(machine: target) { _, _ in .success(remote) }
        await browser.send(.start)
        let before = await browser.state
        XCTAssertEqual(before.phase, .ready)
        await browser.send(.editPath)
        let jump = Task { await browser.send(.jump("/interromper")) }
        let deadline = ContinuousClock.now + .seconds(8)
        while await browser.state.phase != .ended(.sftpLost), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let state = await browser.state
        XCTAssertEqual(state.phase, .ended(.sftpLost))
        XCTAssertEqual(state.entries, before.entries)
        XCTAssertTrue(state.canReconnect)
        await browser.send(.close)
        _ = await jump.value
        let cause = await remote.end()
        XCTAssertEqual(cause, .sftpLost)
    }
}
#endif
