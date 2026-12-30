@testable import Access
import AccessTesting
import Foundation
import Machines
import Testing

/// What an operation says when its channel is over, or fails, and the connection is not.
@Suite(.timeLimit(.minutes(1))) struct ChannelEndTests {
    private static let screen = LoginPurpose.remoteScreen(port: LoopbackPort(5900)!)

    private func cause(_ work: () async throws(AccessError) -> Void) async -> AccessError? {
        do throws(AccessError) { try await work() } catch { return error }
        return nil
    }

    @Test func anEndedShellFailsItsOwnWritesAndNotTheLink() async throws {
        let access = TestAccess()
        let link = try await access.connect(desk, purpose: .session, ui: TestUI())
        let pty = try await link.openPTY()
        let connection = access.transport.connections[0], shell = connection.channels[0]
        // One write is waiting for the window when the shell ends.
        shell.holdsWrites = true
        let waiting = Task { await cause { () async throws(AccessError) in try await pty.write([1]) } }
        await until { connection.blockedCalls == 2 }
        shell.finish(.exited(0))
        #expect(await waiting.value == .channelEnded)
        #expect(await cause { () async throws(AccessError) in try await pty.write([2]) } == .channelEnded)
        #expect(await cause { () async throws(AccessError) in try await pty.resize(columns: 100, rows: 40) } == .channelEnded)
        #expect(shell.written == [] && shell.sizes == [[80, 24]])
        #expect(await pty.read() == .ended(.exited(0)))
        // The link goes on.
        try await link.probe()
        let next = try await link.openPTY()
        try await next.write([3])
        #expect(connection.channels[1].written == [3])
        #expect(link.core.cause == nil && connection.closeCalls == 0)
        await link.close()
    }

    @Test func anEndedScreenFailsItsOwnWritesAndNotTheLink() async throws {
        let access = TestAccess()
        let link = try await access.connect(desk, purpose: Self.screen, ui: TestUI())
        let channel = try await link.openLoopback()
        let connection = access.transport.connections[0]
        connection.channels[0].finish(.eof)
        #expect(await cause { () async throws(AccessError) in try await channel.write([1]) } == .channelEnded)
        #expect(await channel.read() == .ended(.eof))
        try await link.probe()
        #expect(link.core.cause == nil && connection.closeCalls == 0)
        await link.close()
    }

    /// Every code in every operation, with the connection up. `internal` is also any unknown text.
    @Test(arguments: SSHCode.allCases) func noCodeHoldsACall(_ code: SSHCode) async throws {
        let access = TestAccess()
        let session = try await access.connect(desk, purpose: .session, ui: TestUI())
        let visit = try await access.connect(desk, purpose: .files, ui: TestUI())
        let screen = try await access.connect(desk, purpose: Self.screen, ui: TestUI())
        let pty = try await session.openPTY(), files = try await visit.openFiles()
        let shell = access.transport.connections[0].channels[0]
        shell.failure = code
        let written = await cause { () async throws(AccessError) in try await pty.write([1]) }
        let expected: AccessError = switch code {
        case .closed: .cancelled
        case .channelRefused, .commandRefused: .channelRefused
        case .filesUnavailable: .sftpUnavailable
        case .invalidArgument, .wrongState: .wrongPurpose
        default: .channelEnded
        }
        #expect(written == expected)
        #expect(await cause { () async throws(AccessError) in try await pty.resize(columns: 1, rows: 1) } == written)
        shell.finish(.ended(code))
        guard case .ended(let end) = await pty.read() else { Issue.record("no end"); return }
        switch expected {
        case .cancelled: #expect(end == .closed)
        case .channelRefused: #expect(end == .refused)
        case .channelEnded: #expect(end == .eof)
        default: #expect(end == .lost(expected))
        }
        access.transport.script.files.fail("/x", code)
        let fileError: FileChannelError = switch code {
        case .missing: .missing
        case .permission: .permission
        case .notFile: .notFile
        case .tooManyLinks: .tooManyLinks
        case .closed: .access(.cancelled)
        case .filesUnavailable: .access(.sftpUnavailable)
        default: .failed
        }
        await #expect(throws: fileError) { _ = try await files.list(Array("/x".utf8)) }
        for link in [session, visit, screen] { #expect(link.core.cause == nil) }
        for link in [session, visit, screen] { await link.close() }

        access.transport.script.opening = { _ throws(SSHCode) in throw code }
        let again = try await access.connect(desk, purpose: .session, ui: TestUI())
        #expect(await cause { () async throws(AccessError) in _ = try await again.openPTY() } == expected)
        let other = try await access.connect(desk, purpose: Self.screen, ui: TestUI())
        let forward: ForwardError = switch code {
        case .forwardingDenied: .forwardingDenied
        case .forwardingUnsupported: .unsupported
        case .portRefused: .portRefused
        case .targetConnectFailed: .targetConnectFailed
        default: .access(expected)
        }
        await #expect(throws: forward) { _ = try await other.openLoopback() }
        let third = try await access.connect(desk, purpose: .files, ui: TestUI())
        await #expect(throws: expected) { _ = try await third.openFiles() }
        for link in [again, other, third] {
            #expect(link.core.cause == nil)
            await link.close()
        }
    }

    enum Waiting: CaseIterable { case window, probe, end }

    @Test(arguments: Waiting.allCases) func cancellingAlwaysLetsGo(_ phase: Waiting) async throws {
        for resizing in [false, true] where phase != .window || !resizing {
            let access = TestAccess()
            let link = try await access.connect(desk, purpose: .session, ui: TestUI())
            let pty = try await link.openPTY()
            let connection = access.transport.connections[0], shell = connection.channels[0]
            switch phase {
            case .window: shell.holdsWrites = true
            case .probe:
                shell.failure = .internal
                connection.holdsProbes = true
            case .end:
                // The channel knows of the end, and the connection is still stopping its work.
                shell.failure = .dropped
                connection.holdsProbes = true
                connection.holdsClosing = true
            }
            let call = Task { await cause { () async throws(AccessError) in
                if resizing { try await pty.resize(columns: 1, rows: 1) } else { try await pty.write([1]) }
            } }
            await until { connection.blockedCalls == 2 }
            if phase == .end {
                connection.end(.dropped)
                await until { link.core.cause == .dropped && connection.closeCalls > 0 }
                #expect(link.core.end.current == nil)
            }
            call.cancel()
            #expect(await call.value == .cancelled)
            connection.holdsClosing = false
            await link.close()
            await until { connection.released }
        }
    }

    @Test func anAnswerThatFailsEndsTheLogin() async {
        for code in [SSHCode.wrongState, .internal, .eof] {
            let world = World()
            world.transport.script.answering = { _ throws(SSHCode) in throw code }
            #expect(await world.cause() == .dropped)
            #expect(world.last.closeCalls > 0)
        }
        // How the connection ended is a better cause.
        let world = World()
        world.transport.script.answering = { connection throws(SSHCode) in
            connection.end(.hostKeyUnanswered)
            throw .hostKeyUnanswered
        }
        #expect(await world.cause() == .unanswered)
    }

    @Test func aLoginNeedsAUserAsInTheRealTransport() async {
        let access = TestAccess()
        await #expect(throws: AccessError.wrongPurpose) {
            _ = try await access.connect(Target(machine: desk.machine, loginUser: "", mark: nil), purpose: .session, ui: TestUI())
        }
        #expect(access.transport.connections[0].loginUsers == [] && access.transport.connections[0].closeCalls > 0)
    }

    #if os(Linux)
    /// A code that the transport returns and Swift does not know would arrive as `internal`.
    @Test func everyCodeOfTheTransportIsKnown() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../..")
        let go = try String(contentsOf: root.appendingPathComponent("ios/Transport/codes.go"), encoding: .utf8)
        let codes = Set(go.matches(of: /(?:Code\w+|EndEOF)\s*=\s*"(\w+)"/).map { String($0.1) })
        #expect(codes == Set(SSHCode.allCases.map(\.rawValue)))
        let contract = try String(contentsOf: root.appendingPathComponent("contracts/Transport/README.md"), encoding: .utf8)
        let rows = contract.split(separator: "\n").filter { $0.hasPrefix("| `") }.compactMap { $0.split(separator: "|").first }
        for code in codes { #expect(rows.contains { $0.contains("`\(code)`") }, "\(code)") }
    }
    #endif
}
