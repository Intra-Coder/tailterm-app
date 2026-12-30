import Access
import Foundation
import Synchronization

// The generated classes carry text and flags. These functions give them their Swift form and
// reject what the contract does not have. They touch no generated class, so Linux tests them.

extension SSHCode {
    /// The text of every error from the transport is one of its codes.
    init(text: String) { self = SSHCode(rawValue: text) ?? .internal }
    init(_ error: any Error) { self.init(text: (error as NSError).localizedDescription) }
}

extension SSHEvent {
    init(kind: String, data: Data?, question: Int64, rekey: Bool, code: String) {
        switch kind {
        case "hostKey": self = .hostKey([UInt8](data ?? Data()), question: question, rekey: rekey)
        case "banner": self = .banner([UInt8](data ?? Data()))
        case "loggedIn": self = .loggedIn
        case "ended": self = .ended(SSHCode(text: code))
        default: self = .ended(.internal)
        }
    }
}

extension SSHOutput {
    init(data: Data?, isError: Bool, ended: Bool, end: String, status: Int64) {
        guard ended else {
            self = .data([UInt8](data ?? Data()), isError: isError)
            return
        }
        switch end {
        case "exited": self = .exited(status)
        case "signal": self = .signal
        case "eof": self = .eof
        default: self = .ended(SSHCode(text: end))
        }
    }
}

extension RemoteAttributes {
    /// nil for a kind that the contract does not have.
    init?(kind: String, mode: Int32?, size: Int64?, owner: (user: Int64, group: Int64)?, modified: Int64?) {
        guard let kind = Kind(rawValue: kind) else { return nil }
        self.init(kind: kind, mode: mode, size: size, user: owner?.user, group: owner?.group, modified: modified)
    }
}

enum Blocking {
    /// False on the main thread and inside any task, whose thread belongs to the cooperative pool.
    static var allowed: Bool { !Thread.isMainThread && withUnsafeCurrentTask { $0 == nil } }

    /// Stops a test build at a call that would hold one of those threads.
    static func check(_ call: StaticString = #function) {
        assert(allowed, "\(call) blocks its thread")
    }
}

/// A probe uses the network only after the login, which cannot end before the yes to the key. Until
/// that yes it tells the state of the connection and returns at once, so any thread may call it.
final class ProbeRule: Sendable {
    private let accepted = Atomic(false)

    /// Before the answer leaves.
    func answer(_ trusted: Bool) {
        if trusted { accepted.store(true, ordering: .sequentiallyConsistent) }
    }

    var allowed: Bool { !accepted.load(ordering: .sequentiallyConsistent) || Blocking.allowed }

    func check() { assert(allowed, "probe() blocks its thread after the login") }
}
