import Synchronization

/// The open terminal of one login, as the transport offers it. One reader, and one write at a time.
public protocol PTY: Sendable {
    /// Output in order, then the end. nil only if the reading task was cancelled.
    func read() async -> PTYEvent?
    /// Returns when there is room for more, and throws if the bytes could not leave.
    func send(_ bytes: [UInt8]) async throws
    func resize(_ grid: Grid) async throws
    /// Releases the login too. Called once, after the Session ended.
    func close() async
}

public enum PTYEvent: Sendable { case stdout([UInt8]), stderr([UInt8]), ended(EndReason) }

/// Keeps one attempt running for the app, whatever its windows do. A new attempt of the same Session
/// is a new owner with the same `SessionID`. Only this type hands out the `Lease`.
public final class SessionOwner: Sendable {
    public let session: any Session
    private let terminal: TerminalSession
    private let pty: any PTY
    private let started = Mutex(false)
    /// The one write that the transport has. It cannot be taken back.
    private let flight = Mutex<Task<Bool, Never>?>(nil)

    public init(_ pty: any PTY, id: SessionID = SessionID(), copies: CopyWatch = CopyWatch()) {
        self.pty = pty
        terminal = TerminalSession(id: id, copies: copies, titleUsesSevenBitST: true)
        session = terminal
    }

    /// Starts reading and writing, until the Session ends. `bracketed` is read as each paste leaves.
    public func start(bracketed: @escaping @Sendable () -> Bool) {
        guard started.withLock({ started in
            defer { started = true }
            return !started
        }) else { return }
        Task { [self, terminal, pty] in
            let reading = Task { await Self.read(pty, into: terminal) }
            let writing = Task { await write(bracketed: bracketed) }
            for await _ in terminal.over {}
            reading.cancel()
            writing.cancel()
            await pty.close()
        }
    }

    /// Whoever had the Session loses it at once, with everything it had not sent yet. The scene gets it
    /// when the write that the transport already has is over: nothing of the old one leaves after that.
    public func move(to scene: SceneID) async -> Lease {
        await terminal.revoke()
        _ = await flight.withLock { $0 }?.value
        return await terminal.move(to: scene)
    }
    /// Only if this scene has it. The Session goes on.
    public func detach(_ scene: SceneID) async { await terminal.detach(scene) }

    private static func read(_ pty: any PTY, into session: TerminalSession) async {
        var room = session.readable.makeAsyncIterator()
        while let event = await pty.read() {
            let bytes: [UInt8], isError: Bool
            switch event {
            case .stdout(let data): (bytes, isError) = (data, false)
            case .stderr(let data): (bytes, isError) = (data, true)
            case .ended(let reason): return await session.end(reason)
            }
            for start in stride(from: 0, to: bytes.count, by: 4096) {
                let chunk = Array(bytes[start..<min(start + 4096, bytes.count)])
                while await !session.offer(isError ? .stderr(chunk) : .stdout(chunk)) {
                    guard await room.next() != nil else { return }
                }
            }
        }
        if !Task.isCancelled { await session.end(.dropped) }
    }

    private func write(bracketed: @escaping @Sendable () -> Bool) async {
        var broken = false
        for await _ in terminal.writable {
            if let last = flight.withLock({ $0 }), await !last.value { broken = true }
            // A write can fail only because the terminal is ending. The reader still has the
            // last output and the reason, so a key left behind never turns it into a drop.
            if broken { continue }
            await terminal.transmitNext(whenReady: { true }, bracketed: bracketed) { [self] write in
                let next = Task {
                    do {
                        switch write {
                        case .bytes(let bytes): try await pty.send(bytes)
                        case .resize(let grid): try await pty.resize(grid)
                        }
                        InputPeriod.current?.left()
                        return true
                    } catch { return false }
                }
                flight.withLock { $0 = next }
            }
        }
    }
}
