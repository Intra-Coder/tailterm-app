import Access
import Shell
import Synchronization

/// What a Session needs from the login it runs on, besides reading and writing.
protocol LoginTerminal: PTY {
    /// Why the connection ended, as Access says it. Known before the end is read.
    var cause: AccessError? { get }
    /// After a return from the background. False when the connection is gone.
    func probe() async -> Bool
}

/// The terminal of one login. The channel and the connection end together.
final class AccessPTY: LoginTerminal {
    private let link: AuthenticatedLink
    private let channel: PTYChannel
    private let failure = Mutex<AccessError?>(nil)

    init(_ channel: PTYChannel, link: AuthenticatedLink) {
        self.channel = channel
        self.link = link
    }

    var cause: AccessError? { failure.withLock { $0 } }

    func read() async -> PTYEvent? {
        switch await channel.read() {
        case nil: return nil
        case .stdout(let bytes): return .stdout(bytes)
        case .stderr(let bytes): return .stderr(bytes)
        case .ended(let end):
            let (reason, cause) = Self.reason(end)
            failure.withLock { $0 = cause }
            return .ended(reason)
        }
    }

    static func reason(_ end: ChannelEnd) -> (EndReason, AccessError?) {
        switch end {
        case .exited(let status): (.remoteExit(Int(clamping: status)), nil)
        // Access does not say which signal.
        case .signal: (.remoteSignal(""), nil)
        case .closed: (.closedByOwner, nil)
        case .lost(.hostKeyMismatch(let key)): (.hostKeyMismatch, .hostKeyMismatch(key))
        case .lost(let error): (.dropped, error)
        case .refused: (.dropped, .channelRefused)
        // The Machine closed the terminal without a status. The connection was still up.
        case .eof: (.dropped, .channelEnded)
        }
    }

    func send(_ bytes: [UInt8]) async throws { try await channel.write(bytes) }

    /// Access carries no size in pixels.
    func resize(_ grid: Shell.Grid) async throws { try await channel.resize(columns: grid.columns, rows: grid.rows) }

    func close() async {
        channel.close()
        await link.close()
    }

    func probe() async -> Bool {
        do throws(AccessError) {
            try await link.probe()
            return true
        } catch { return false }
    }
}
