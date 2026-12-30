#if canImport(Transport)
import Access
import Foundation
import Transport

// One wrapper for each generated class. The Go objects take calls from any thread, and a wrapper
// holds only a constant reference, so sharing one is safe. Nothing here decides or logs.

public struct TransportDialer: SSHDialer {
    public init() {}

    public func connection(to literal: String, forwardPort: UInt16) throws(SSHCode) -> any SSHConnection {
        var error: NSError?
        let made = TransportNewConnection(literal, Int32(forwardPort), &error)
        return try BridgedConnection(made, error)
    }
}

#if TAILTERMTEST && targetEnvironment(simulator)
/// Leads fictional Machines to the test server of this Mac. The product has neither this type nor
/// the Go function it calls: the first needs a debug build for the simulator, the second the tag
/// tailtermtest.
public struct TestDialer: SSHDialer {
    private let ports: [String: Int32]

    /// Ports of the test server on 127.0.0.1, by the literal address of each fictional Machine.
    public init(ports: [String: Int32]) { self.ports = ports }

    public func connection(to literal: String, forwardPort: UInt16) throws(SSHCode) -> any SSHConnection {
        guard let port = ports[literal] else { throw .unreachable }
        var error: NSError?
        let made = TransportNewTestConnection(port, Int32(forwardPort), &error)
        return try BridgedConnection(made, error)
    }
}
#endif

private func bridged<Value>(_ call: StaticString = #function, _ work: () throws -> Value) throws(SSHCode) -> Value {
    Blocking.check(call)
    return try coded(work)
}

/// A failed call always has one of the codes as its text.
private func coded<Value>(_ work: () throws -> Value) throws(SSHCode) -> Value {
    do { return try work() } catch let code as SSHCode { throw code } catch { throw SSHCode(error) }
}

private func bytes(_ data: Data?) throws(SSHCode) -> [UInt8] {
    guard let data else { throw .internal }
    return [UInt8](data)
}

private final class BridgedConnection: SSHConnection, @unchecked Sendable {
    private let go: TransportConnection
    private let probing = ProbeRule()

    init(_ go: TransportConnection?, _ error: NSError?) throws(SSHCode) {
        if let error { throw SSHCode(error) }
        guard let go else { throw .internal }
        self.go = go
    }

    /// Waits for nothing. Access calls it from any thread.
    func preferHostKey(_ blob: [UInt8]) throws(SSHCode) {
        do { try go.preferHostKey(Data(blob)) } catch { throw SSHCode(error) }
    }
    func connect() throws(SSHCode) { try bridged { try go.connect() } }
    func login(user: String) throws(SSHCode) { try bridged { try go.login(user) } }

    func next() -> SSHEvent {
        Blocking.check()
        guard let event = go.next() else { return .ended(.internal) }
        return SSHEvent(kind: event.kind, data: event.data, question: event.question,
                        rekey: event.rekey, code: event.code)
    }

    func answer(_ question: Int64, trusted: Bool) throws(SSHCode) {
        probing.answer(trusted)
        try bridged { try go.answer(question, trusted: trusted) }
    }
    /// Access asks for the state from its own tasks until it accepts the key.
    func probe() throws(SSHCode) {
        probing.check()
        try coded { try go.probe() }
    }

    func openTerminal(command: [UInt8], columns: Int32, rows: Int32) throws(SSHCode) -> any SSHChannel {
        try bridged { BridgedChannel(try go.openTerminal(Data(command), columns: columns, rows: rows)) }
    }
    func run(_ command: [UInt8]) throws(SSHCode) -> any SSHChannel {
        try bridged { BridgedChannel(try go.run(Data(command))) }
    }
    func openLoopback() throws(SSHCode) -> any SSHChannel { try bridged { BridgedChannel(try go.openLoopback()) } }
    func seedQuery() { go.seedQuery() }
    func fileOpening() -> any SSHFileOpening { BridgedOpening(go.fileOpening()) }

    func close() {
        Blocking.check()
        go.close()
    }
}

private final class BridgedChannel: SSHChannel, @unchecked Sendable {
    private let go: TransportChannel
    init(_ go: TransportChannel) { self.go = go }

    func read() -> SSHOutput {
        Blocking.check()
        guard let output = go.read() else { return .ended(.internal) }
        return SSHOutput(data: output.data, isError: output.isError, ended: output.ended,
                         end: output.end, status: output.status)
    }
    func write(_ bytes: [UInt8]) throws(SSHCode) { try bridged { try go.write(Data(bytes)) } }
    func resize(columns: Int32, rows: Int32) throws(SSHCode) { try bridged { try go.resize(columns, rows: rows) } }
    func close() { go.close() }
}

private final class BridgedOpening: SSHFileOpening, @unchecked Sendable {
    private let go: TransportFileOpening?
    init(_ go: TransportFileOpening?) { self.go = go }
    func cancel() { go?.cancel() }
    func start() throws(SSHCode) -> any SSHFiles {
        guard let go else { throw .internal }
        return try bridged { BridgedFiles(try go.start()) }
    }
}

private final class BridgedFiles: SSHFiles, @unchecked Sendable {
    private let go: TransportFiles
    init(_ go: TransportFiles) { self.go = go }

    func realPath(_ name: [UInt8]) throws(SSHCode) -> [UInt8] { try bridged { try bytes(try go.realPath(Data(name))) } }
    func resolve(_ name: [UInt8]) throws(SSHCode) -> [UInt8] { try bridged { try bytes(try go.resolve(Data(name))) } }
    func readLink(_ name: [UInt8]) throws(SSHCode) -> [UInt8] { try bridged { try bytes(try go.readLink(Data(name))) } }
    func stat(_ name: [UInt8]) throws(SSHCode) -> RemoteAttributes { try bridged { try attributes(try go.stat(Data(name))) } }
    func lstat(_ name: [UInt8]) throws(SSHCode) -> RemoteAttributes { try bridged { try attributes(try go.lstat(Data(name))) } }

    func list(_ name: [UInt8]) throws(SSHCode) -> [RemoteEntry] {
        try bridged {
            let listing = try go.list(Data(name))
            return try (0..<listing.count()).map { index in
                guard let entry = listing.entry(index) else { throw SSHCode.internal }
                return RemoteEntry(name: try bytes(entry.name), attributes: try attributes(entry.attributes))
            }
        }
    }
    func openDownload(_ name: [UInt8]) throws(SSHCode) -> any SSHDownload {
        try bridged { try BridgedDownload(try go.openDownload(Data(name))) }
    }
    func checkWritable(_ name: [UInt8]) throws(SSHCode) { try bridged { try go.checkWritable(Data(name)) } }
    func createStaging(_ name: [UInt8]) throws(SSHCode) -> any SSHStaging {
        try bridged { BridgedStaging(try go.createStaging(Data(name))) }
    }
    func remove(_ name: [UInt8]) throws(SSHCode) { try bridged { try go.remove(Data(name)) } }
    func close() { go.close() }
}

private final class BridgedDownload: SSHDownload, @unchecked Sendable {
    let attributes: RemoteAttributes
    private let go: TransportDownload

    init(_ go: TransportDownload) throws(SSHCode) {
        do { attributes = try TransportBridge.attributes(go.attributes) } catch {
            go.close()
            throw error
        }
        self.go = go
    }
    func next() throws(SSHCode) -> (bytes: [UInt8], last: Bool) {
        try bridged {
            let piece = try go.next()
            return ([UInt8](piece.data ?? Data()), piece.ended)
        }
    }
    func close() { go.close() }
}

private final class BridgedStaging: SSHStaging, @unchecked Sendable {
    private let go: TransportStaging
    init(_ go: TransportStaging) { self.go = go }

    func finish(_ content: [UInt8], group: Int64, mode: Int32) throws(SSHCode) -> RemoteAttributes {
        try bridged { try attributes(try go.finish(Data(content), group: group, mode: mode)) }
    }
    func close() { go.close() }
}

private func attributes(_ found: TransportAttributes?) throws(SSHCode) -> RemoteAttributes {
    guard let found, let value = RemoteAttributes(
        kind: found.kind,
        mode: found.hasMode ? found.mode : nil,
        size: found.hasSize ? found.size : nil,
        owner: found.hasOwner ? (found.user, found.group) : nil,
        modified: found.hasTime ? found.modified : nil
    ) else { throw .internal }
    return value
}
#endif
