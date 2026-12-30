import Dispatch
import Machines
import Synchronization

/// A connection whose Machine proved its identity and accepted the login. Never redialled. Dropping
/// the last reference, channels included, closes it.
public final class AuthenticatedLink: Sendable {
    public let machine: MachineID
    public let epoch: MachineEpoch
    /// The key of this connection until its end.
    public let key: HostKeyBlob
    let core: LinkCore

    init(_ core: LinkCore, machine: MachineID, epoch: MachineEpoch, key: HostKeyBlob) {
        self.core = core
        self.machine = machine
        self.epoch = epoch
        self.key = key
    }

    deinit { core.abandon() }

    /// xterm-256color, truecolor. Without a command, the login shell. After `channelRefused` the
    /// command did not run. After any other failure it may have.
    public func openPTY(command: [UInt8] = [], columns: Int = 80, rows: Int = 24)
        async throws(AccessError) -> PTYChannel {
        guard core.purpose == .session, let columns = Int32(exactly: columns), let rows = Int32(exactly: rows) else {
            throw .wrongPurpose
        }
        return PTYChannel(try await openChannel { connection throws(SSHCode) in
            try connection.openTerminal(command: command, columns: columns, rows: rows)
        })
    }

    public func openFiles() async throws(AccessError) -> FileChannels {
        guard core.purpose == .files else { throw .wrongPurpose }
        let opening = core.connection.fileOpening()
        let result = await withTaskCancellationHandler {
            await core.call(discard: { (files: any SSHFiles) in files.close() }) {
                _ throws(SSHCode) in try opening.start()
            }
        } onCancel: {
            DispatchQueue.global().async { opening.cancel() }
        }
        if Task.isCancelled {
            if case .success(let files) = result { DispatchQueue.global().async { files.close() } }
            throw .cancelled
        }
        switch result {
        case .success(let files): return FileChannels(files, link: self)
        case .failure(let failure): throw failure.accessError
        }
    }

    /// The port fixed by the login, on the Machine's own 127.0.0.1. Works once.
    public func openLoopback() async throws(ForwardError) -> LoopbackChannel {
        guard case .remoteScreen = core.purpose.kind, core.takeLoopback() else { throw .access(.wrongPurpose) }
        let result = await core.call(discard: { (channel: any SSHChannel) in channel.close() }) {
            connection throws(SSHCode) in try connection.openLoopback()
        }
        switch result {
        case .success(let channel): return LoopbackChannel(ByteChannel(channel, link: self))
        case .failure(.link(let error)): throw .access(error)
        case .failure(.code(let code)):
            switch code {
            case .forwardingDenied: throw .forwardingDenied
            case .forwardingUnsupported: throw .unsupported
            case .portRefused: throw .portRefused
            case .targetConnectFailed: throw .targetConnectFailed
            default: throw .access(code.accessError)
            }
        }
    }

    /// Asks for a sign of life, after a return from the background. A failure ends the link.
    public func probe() async throws(AccessError) {
        if case .failure(let failure) = await core.call({ connection throws(SSHCode) in try connection.probe() }) {
            throw failure.accessError
        }
    }

    /// The one retained end, also for a late observer. nil if the observing task was cancelled.
    public func end() async -> LinkEnd? { await core.end.value() }

    /// Returns when everything is released. Again is harmless.
    public func close() async { await core.close() }

    func run(_ command: [UInt8]) async throws(AccessError) -> CommandChannel {
        CommandChannel(try await openChannel { connection throws(SSHCode) in try connection.run(command) })
    }

    private func openChannel(
        _ open: @escaping @Sendable (any SSHConnection) throws(SSHCode) -> any SSHChannel
    ) async throws(AccessError) -> ByteChannel {
        switch await core.call(discard: { (channel: any SSHChannel) in channel.close() }, open) {
        case .success(let channel): return ByteChannel(channel, link: self)
        case .failure(let failure): throw failure.accessError
        }
    }
}

public enum ChannelOutput: Sendable, Equatable {
    case stdout([UInt8]), stderr([UInt8]), ended(ChannelEnd)
}

public enum ChannelEnd: Sendable, Equatable {
    case exited(Int64)
    /// The Machine answered that it did not run the command. Only this and `exited` are conclusive.
    case refused
    case signal
    /// The Machine closed the channel without a status. A command may have run.
    case eof
    /// The connection ended first, for this reason. A command may have run.
    case lost(AccessError)
    /// Closed on this side.
    case closed
}

/// The terminal of a Session. The link stays up while the channel is referenced.
public final class PTYChannel: Sendable {
    private let channel: ByteChannel
    init(_ channel: ByteChannel) { self.channel = channel }

    /// All output in order, then the end, again on every later call. nil if this reading task was
    /// cancelled: nothing is lost, the next reading gets it. One reader at a time.
    public func read() async -> ChannelOutput? { await channel.read() }

    /// Returns when the bytes fit in the Machine's window. Calls go out in order. `channelEnded`
    /// if the Machine has ended the channel, also for `resize`.
    public func write(_ bytes: [UInt8]) async throws(AccessError) { try await channel.write(bytes) }

    public func resize(columns: Int, rows: Int) async throws(AccessError) {
        guard let columns = Int32(exactly: columns), let rows = Int32(exactly: rows) else { throw .wrongPurpose }
        try await channel.resize(columns: columns, rows: rows)
    }

    /// Does not wait for the network and does not close the link.
    public func close() { channel.close() }
}

/// A command without a terminal, on the connection of the File browser.
public final class CommandChannel: Sendable {
    private let channel: ByteChannel
    init(_ channel: ByteChannel) { self.channel = channel }

    /// As in `PTYChannel.read`.
    public func read() async -> ChannelOutput? { await channel.read() }
    /// The command may keep running on the Machine.
    public func close() { channel.close() }
}

/// Raw bytes to the port of the visit. It names no address.
public final class LoopbackChannel: Sendable {
    private let channel: ByteChannel
    init(_ channel: ByteChannel) { self.channel = channel }

    public var machine: MachineID { channel.link.machine }

    /// Only `.stdout` and the end. As in `PTYChannel.read`.
    public func read() async -> ChannelOutput? { await channel.read() }
    /// As in `PTYChannel.write`.
    public func write(_ bytes: [UInt8]) async throws(AccessError) { try await channel.write(bytes) }

    /// Keep a revocable source queued until it is this packet's turn at the transport.
    @_spi(PrivateRoute) public func writeResponse(_ fill: @escaping @Sendable (inout [UInt8]) throws -> Void)
        async throws(AccessError) {
        try await channel.writeResponse(fill)
    }
    public func close() { channel.close() }
}

final class ByteChannel: Sendable {
    let link: AuthenticatedLink
    private let channel: any SSHChannel
    // Writes wait for the window. In a queue of their own, they neither overlap nor hold the reader.
    private let writes = DispatchQueue(label: "tailterm.ssh.write")
    private let reading = Mutex<Promise<ChannelOutput>?>(nil)

    init(_ channel: any SSHChannel, link: AuthenticatedLink) {
        self.channel = channel
        self.link = link
    }

    private let closed = Mutex(false)
    deinit { close() }

    func read() async -> ChannelOutput? {
        guard !Task.isCancelled else { return nil }
        // A reading left by a cancelled task is still under way: take it over.
        let (promise, isNew) = reading.withLock { reading in
            if let reading { return (reading, false) }
            let promise = Promise<ChannelOutput>()
            reading = promise
            return (promise, true)
        }
        if isNew {
            Task { [channel, core = link.core] in
                promise.resolve(await Self.output(blocking { channel.read() }, core))
            }
        }
        guard let output = await promise.value() else { return nil }
        reading.withLock { if $0 === promise { $0 = nil } }
        return output
    }

    private static func output(_ value: SSHOutput, _ core: LinkCore) async -> ChannelOutput {
        switch value {
        case .data(let bytes, false): return .stdout(bytes)
        case .data(let bytes, true): return .stderr(bytes)
        case .exited(let status): return .ended(.exited(status))
        case .signal: return .ended(.signal)
        case .eof: return .ended(.eof)
        case .ended(.channelRefused), .ended(.commandRefused): return .ended(.refused)
        case .ended(let code):
            switch await core.failure(code) {
            // Only this side cancels: it closed the channel or the whole link.
            case .cancelled: return .ended(.closed)
            case .channelEnded: return .ended(.eof)
            case let cause: return .ended(.lost(cause))
            }
        }
    }

    func write(_ bytes: [UInt8]) async throws(AccessError) {
        try await send { channel throws(SSHCode) in try channel.write(bytes) }
    }

    func writeResponse(_ fill: @escaping @Sendable (inout [UInt8]) throws -> Void) async throws(AccessError) {
        try await send { channel throws(SSHCode) in
            var packet: [UInt8] = []
            defer { packet.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
            do { try fill(&packet) } catch { throw .closed }
            guard packet.count == 16 else { throw .invalidArgument }
            try channel.write(packet)
        }
    }

    func resize(columns: Int32, rows: Int32) async throws(AccessError) {
        try await send { channel throws(SSHCode) in try channel.resize(columns: columns, rows: rows) }
    }

    private var writable: Bool { !closed.withLock({ $0 }) && link.core.cause == nil }

    private func send(_ work: @escaping @Sendable (any SSHChannel) throws(SSHCode) -> Void) async throws(AccessError) {
        if let cause = link.core.cause { throw cause }
        // The queue may outlive a cancelled caller. Retain the transport handle only:
        // deinit must still be able to interrupt a write blocked on the SSH window.
        switch await attempt(on: writes, { [weak self, channel] () throws(SSHCode) in
            guard self?.writable == true else { throw .closed }
            try work(channel)
        }) {
        case nil: throw .cancelled
        case .success: return
        case .failure(let code): throw await link.core.failure(code)
        }
    }

    func close() {
        let first = closed.withLock { value in
            defer { value = true }
            return !value
        }
        if first { channel.close() }
    }
}

extension AuthenticatedLink: Redacted {}
