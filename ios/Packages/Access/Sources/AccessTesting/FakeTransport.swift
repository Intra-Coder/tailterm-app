import Access
import Foundation
import Machines
import Synchronization

/// A transport in memory that blocks its callers like the real one. By default every address
/// answers, presents `FakeKey.a` and accepts the login.
public final class FakeTransport: SSHDialer {
    public enum Dial: Sendable { case connects, fails, hangs }

    public struct Script: Sendable {
        public var closeReason = SSHCode.closed
        public var dial: @Sendable (_ literal: String) -> Dial = { _ in .connects }
        /// Runs when the login starts. By default, presents the key.
        public var login: @Sendable (FakeConnection) -> Void = { $0.present(FakeKey.a) }
        /// Runs when the key was accepted. By default, accepts the login.
        public var trusted: @Sendable (FakeConnection) -> Void = { $0.emit(.loggedIn) }
        public var terminal: @Sendable (FakeChannel) -> Void = { _ in }
        public var command: @Sendable (_ command: [UInt8], FakeChannel) -> Void = { _, channel in channel.finish(.exited(0)) }
        public var loopback: @Sendable (FakeChannel) throws(SSHCode) -> Void = { _ in }
        public var opening: @Sendable (FakeConnection) throws(SSHCode) -> Void = { _ in }
        /// Runs when Access answers about a key, before the answer counts.
        public var answering: @Sendable (FakeConnection) throws(SSHCode) -> Void = { _ in }
        /// Runs when `close` begins.
        public var closing: @Sendable (FakeConnection) -> Void = { _ in }
        public var files = FakeFiles()
        public init() {}
    }

    private let state: Mutex<(script: Script, connections: [FakeConnection])>
    public init(_ script: Script = Script()) { state = Mutex((script, [])) }

    public var script: Script {
        get { state.withLock { $0.script } }
        set { state.withLock { $0.script = newValue } }
    }
    /// In the order in which they were dialled.
    public var connections: [FakeConnection] { state.withLock { $0.connections } }

    public func connection(to literal: String, forwardPort: UInt16) throws(SSHCode) -> any SSHConnection {
        state.withLock { state in
            let connection = FakeConnection(literal, forwardPort: forwardPort, script: state.script)
            state.connections.append(connection)
            return connection
        }
    }
}

public final class FakeConnection: SSHConnection, @unchecked Sendable {
    public let address: String
    public let forwardPort: UInt16
    private let script: FakeTransport.Script
    private let lock = NSCondition()

    // Guarded by lock.
    private var events: [SSHEvent] = []
    private var code: SSHCode?
    private var question: Int64 = 0
    private var preferred: [[UInt8]] = []
    private var logins: [String] = []
    private var answers: [Bool] = []
    private var opened: [FakeChannel] = []
    private var closings = 0
    private var openings = 0
    private var blocked = 0
    private var connected = false
    private var forwarded = false
    private var holds: (probes: Bool, closing: Bool, end: Bool) = (false, false, false)

    init(_ address: String, forwardPort: UInt16, script: FakeTransport.Script) {
        self.address = address
        self.forwardPort = forwardPort
        self.script = script
    }

    private func locked<Value>(_ work: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    // MARK: What happened

    /// The users that started an SSH handshake here. At most one.
    public var loginUsers: [String] { locked { logins } }
    public var preferredKeys: [[UInt8]] { locked { preferred } }
    public var decisions: [Bool] { locked { answers } }
    /// Terminals, commands and the loopback, in order.
    public var channels: [FakeChannel] { locked { opened } }
    public var ended: SSHCode? { locked { code } }
    public var isConnected: Bool { locked { connected } }
    /// Requests for a channel or for SFTP, refused ones included.
    public var openCalls: Int { locked { openings } }
    public var closeCalls: Int { locked { closings } }
    /// Threads still waiting inside this connection or its channels.
    public var blockedCalls: Int { locked { blocked } + channels.reduce(0) { $0 + $1.blockedCalls } }

    /// While true, a probe waits for an answer until the connection ends.
    public var holdsProbes: Bool {
        get { locked { holds.probes } }
        set {
            locked {
                holds.probes = newValue
                lock.broadcast()
            }
        }
    }
    /// While true, the connection is over, but `next` has yet to say so.
    public var holdsEnd: Bool {
        get { locked { holds.end } }
        set {
            locked {
                holds.end = newValue
                lock.broadcast()
            }
        }
    }
    /// While true, `close` has work left to stop and does not return.
    public var holdsClosing: Bool {
        get { locked { holds.closing } }
        set {
            locked {
                holds.closing = newValue
                lock.broadcast()
            }
        }
    }

    // MARK: What the Machine does

    public func emit(_ event: SSHEvent) {
        locked {
            guard code == nil else { return }
            events.append(event)
            lock.broadcast()
        }
    }

    public func banner(_ text: String) { emit(.banner(Array(text.utf8))) }

    public func present(_ key: HostKeyBlob, rekey: Bool = false) { present(key.bytes, rekey: rekey) }
    public func present(_ key: [UInt8], rekey: Bool = false) {
        let question = locked {
            self.question += 1
            return self.question
        }
        emit(.hostKey(key, question: question, rekey: rekey))
    }

    /// The connection ends for this reason. Events already queued arrive first.
    public func end(_ reason: SSHCode) {
        let channels = locked { () -> [FakeChannel] in
            guard code == nil else { return [] }
            code = reason
            if reason == .closed { events = [] }
            lock.broadcast()
            return opened
        }
        for channel in channels { channel.connectionEnded(reason) }
    }

    // MARK: SSHConnection

    public func preferHostKey(_ blob: [UInt8]) throws(SSHCode) { locked { preferred.append(blob) } }

    public func connect() throws(SSHCode) {
        let dial = script.dial(address)
        let failure = locked { () -> SSHCode? in
            if dial == .hangs {
                blocked += 1
                while code == nil { lock.wait() }
                blocked -= 1
            }
            if dial == .fails { code = code ?? .unreachable }
            connected = code == nil
            return code
        }
        if let failure { throw failure }
    }

    public func login(user: String) throws(SSHCode) {
        if user.isEmpty { throw .invalidArgument }
        let failure = locked { () -> SSHCode? in
            guard code == nil else { return code }
            guard connected, logins.isEmpty else { return .wrongState }
            logins.append(user)
            return nil
        }
        if let failure { throw failure }
        script.login(self)
    }

    public func next() -> SSHEvent {
        locked {
            blocked += 1
            defer { blocked -= 1 }
            while events.isEmpty {
                if let code, !holds.end { return .ended(code) }
                lock.wait()
            }
            return events.removeFirst()
        }
    }

    public func answer(_ question: Int64, trusted: Bool) throws(SSHCode) {
        try script.answering(self)
        let failure = locked { () -> SSHCode? in
            if let code { return code }
            guard question == self.question else { return .wrongState }
            answers.append(trusted)
            return nil
        }
        if let failure { throw failure }
        if trusted { script.trusted(self) } else { end(.hostKeyRefused) }
    }

    public func probe() throws(SSHCode) {
        let failure = locked { () -> SSHCode? in
            blocked += 1
            defer { blocked -= 1 }
            while holds.probes, code == nil { lock.wait() }
            return code
        }
        if let failure { throw failure }
    }

    private func open(_ kind: FakeChannel.Kind, _ start: (FakeChannel) throws(SSHCode) -> Void) throws(SSHCode) -> FakeChannel {
        locked { openings += 1 }
        if let ended { throw ended }
        guard (kind == .loopback) == (forwardPort != 0) else { throw .wrongState }
        try script.opening(self)
        let channel = FakeChannel(kind)
        try start(channel)
        let late = locked { () -> SSHCode? in
            opened.append(channel)
            return code
        }
        if let late { channel.connectionEnded(late) }
        return channel
    }

    public func openTerminal(command: [UInt8], columns: Int32, rows: Int32) throws(SSHCode) -> any SSHChannel {
        try open(.terminal(command: command)) { channel throws(SSHCode) in
            channel.sizes = [[columns, rows]]
            script.terminal(channel)
        }
    }

    public func run(_ command: [UInt8]) throws(SSHCode) -> any SSHChannel {
        try open(.command(command)) { channel throws(SSHCode) in script.command(command, channel) }
    }

    public func openLoopback() throws(SSHCode) -> any SSHChannel {
        let again = locked {
            openings += forwarded ? 1 : 0
            defer { forwarded = true }
            return forwarded
        }
        if again { throw .wrongState }
        return try open(.loopback, script.loopback)
    }

    public func seedQuery() {}
    public func fileOpening() -> any SSHFileOpening { Opening(self) }
    private var holdFiles = false
    public var holdsFileOpenings: Bool {
        get { locked { holdFiles } }
        set { locked { holdFiles = newValue; lock.broadcast() } }
    }

    private final class Opening: SSHFileOpening, @unchecked Sendable {
        let connection: FakeConnection
        var cancelled = false // guarded by the connection lock
        init(_ connection: FakeConnection) { self.connection = connection }
        func start() throws(SSHCode) -> any SSHFiles { try connection.open(self) }
        func cancel() {
            connection.locked { cancelled = true; connection.lock.broadcast() }
        }
    }

    private func open(_ opening: Opening) throws(SSHCode) -> any SSHFiles {
        let cancelled = locked {
            openings += 1
            blocked += 1
            defer { blocked -= 1 }
            while holdFiles && !opening.cancelled && code == nil { lock.wait() }
            return opening.cancelled
        }
        if cancelled { throw .closed }
        if let ended { throw ended }
        guard forwardPort == 0 else { throw .wrongState }
        try script.opening(self)
        return script.files.visit(self)
    }

    public func close() {
        script.closing(self)
        locked { closings += 1 }
        end(script.closeReason)
        // The real one only wakes the calls on its channels. This one also waits until they have let
        // go, so that a test may count them as soon as the connection is closed.
        for channel in channels { channel.settle() }
        locked {
            // Only a real wait counts: two threads may close at once.
            guard holds.closing else { return }
            blocked += 1
            defer { blocked -= 1 }
            while holds.closing { lock.wait() }
        }
    }
}

public final class FakeChannel: SSHChannel, @unchecked Sendable {
    public enum Kind: Sendable, Equatable { case terminal(command: [UInt8]), command([UInt8]), loopback }
    public let kind: Kind
    private let lock = NSCondition()
    private var output: [SSHOutput] = []
    private var last: SSHOutput?
    private var received: [UInt8] = []
    private var grids: [[Int32]] = []
    private var attempts = 0
    public var sendCalls: Int { locked { attempts } }
    private var full = false
    private var closed = false
    private var closings = 0
    public var closeCalls: Int { locked { closings } }
    private var blocked = 0
    private var refusal: SSHCode?

    init(_ kind: Kind) { self.kind = kind }

    private func locked<Value>(_ work: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    /// What the app wrote.
    public var written: [UInt8] { locked { received } }
    /// Columns and rows, the first from the opening.
    public internal(set) var sizes: [[Int32]] {
        get { locked { grids } }
        set { locked { grids = newValue } }
    }
    public var isClosed: Bool { locked { closed } }
    var blockedCalls: Int { locked { blocked } }

    /// While true, a write waits as it does for a full window.
    public var holdsWrites: Bool {
        get { locked { full } }
        set {
            locked {
                full = newValue
                lock.broadcast()
            }
        }
    }

    /// While set, every write and resize fails with it.
    public var failure: SSHCode? {
        get { locked { refusal } }
        set { locked { refusal = newValue } }
    }

    public func send(_ bytes: [UInt8], isError: Bool = false) {
        locked {
            guard last == nil else { return }
            output.append(.data(bytes, isError: isError))
            lock.broadcast()
        }
    }
    public func send(_ text: String) { send(Array(text.utf8)) }

    fileprivate func connectionEnded(_ reason: SSHCode) {
        locked {
            if last == nil || last == .eof { last = .ended(reason) }
            lock.broadcast()
        }
    }

    /// The Machine ends the channel. Output already sent is read first.
    public func finish(_ end: SSHOutput) {
        locked {
            last = last ?? end
            lock.broadcast()
        }
    }

    /// Guarded by lock.
    private func letGo() {
        blocked -= 1
        lock.broadcast()
    }

    /// After the end, which wakes every call.
    fileprivate func settle() {
        locked { while blocked > 0 { lock.wait() } }
    }

    public func read() -> SSHOutput {
        locked {
            blocked += 1
            defer { letGo() }
            while true {
                if closed { return .ended(.closed) }
                if !output.isEmpty { return output.removeFirst() }
                if let last { return last }
                lock.wait()
            }
        }
    }

    public func write(_ bytes: [UInt8]) throws(SSHCode) {
        let failure = locked { () -> SSHCode? in
            blocked += 1
            defer { letGo() }
            attempts += 1
            while full, last == nil, !closed { lock.wait() }
            if let over { return over }
            received += bytes
            return nil
        }
        if let failure { throw failure }
    }

    public func resize(columns: Int32, rows: Int32) throws(SSHCode) {
        let failure = locked { () -> SSHCode? in
            attempts += 1
            if let over { return over }
            grids.append([columns, rows])
            return nil
        }
        if let failure { throw failure }
    }

    /// Why nothing more can be sent, as the real transport says it: `eof` after any end of the
    /// channel, and the cause if it was the connection. Guarded by lock.
    private var over: SSHCode? {
        if closed { return .closed }
        if let refusal { return refusal }
        guard let last else { return nil }
        if case .ended(let code) = last { return code }
        return .eof
    }

    public func close() {
        locked {
            closings += 1
            closed = true
            lock.broadcast()
        }
    }
}

public enum FakeKey {
    public static let a = ed25519(1)
    public static let b = ed25519(2)
    public static let c = ed25519(3)

    /// The wire form of a public key that nobody holds.
    public static func ed25519(_ seed: UInt8) -> HostKeyBlob {
        HostKeyBlob(field(Array("ssh-ed25519".utf8)) + field(Array(repeating: seed, count: 32)))!
    }

    static func field(_ bytes: [UInt8]) -> [UInt8] {
        withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Array($0) } + bytes
    }
}
