import Foundation

public struct SessionID: Sendable, Hashable {
    private let id = UUID()
    public init() {}
}

public struct SceneID: Sendable, Hashable {
    private let id = UUID()
    public init() {}
}

public struct Lease: Sendable, Equatable {
    let session: SessionID
    let attempt: UUID
    let scene: SceneID
    let revision = UUID()
}

public struct Grid: Sendable, Equatable {
    public let columns, rows, widthPixels, heightPixels: Int
    public init(columns: Int = 80, rows: Int = 24, widthPixels: Int = 0, heightPixels: Int = 0) {
        self.columns = columns
        self.rows = rows
        self.widthPixels = widthPixels
        self.heightPixels = heightPixels
    }
}

public enum EndReason: Sendable, Equatable {
    case remoteExit(Int), remoteSignal(String), dropped, hostKeyMismatch, closedByOwner
}

public enum SessionEvent: Sendable, Equatable {
    case output([UInt8])
    /// Shell gives every copy its origin. Without one it is never written by itself.
    case copy(String, CopyOrigin? = nil)
    case ended(EndReason)
}

public enum InputError: Error {
    /// The Lease is no longer this one: another window has the Session.
    case stale
    /// The Lease is good. The question or the paste was already used, or is from another moment.
    case spent
    case closed, invalidGrid
}

public struct KeyStroke: Sendable {
    let bytes: [UInt8]
    let reply: TerminalReply?

    init(bytes: [UInt8], reply: TerminalReply? = nil) {
        self.bytes = bytes
        self.reply = reply
    }
    public static let enter = KeyStroke(bytes: [13])
    public static let escape = KeyStroke(bytes: [27])
    public static let tab = KeyStroke(bytes: [9])
    public static let backspace = KeyStroke(bytes: [127])

    public static func text(_ text: String) -> Self? {
        guard !text.isEmpty, text.unicodeScalars.allSatisfy({
            switch $0.value {
            case 0...31, 127...159, 0x2028, 0x2029: false
            default: true
            }
        }) else { return nil }
        return Self(bytes: Array(text.utf8))
    }
    public static func control(_ key: Character) -> Self? {
        guard let ascii = key.asciiValue else { return nil }
        switch ascii {
        case 32, 64...95, 97...122: return Self(bytes: [ascii & 31])
        case 63: return .backspace
        default: return nil
        }
    }
}

public struct PasteRequest: Sendable, Equatable {
    let id = UUID()
    public let lineCount: Int
}

public struct SafePaste: Sendable, Equatable {
    let id = UUID()
}

public enum PasteDecision: Sendable {
    case ready(SafePaste), ask(PasteRequest), ignored
}

public protocol Session: Sendable {
    /// The next event, in order. The newest call replaces one still waiting.
    /// `nil` only means that this reading stopped, by cancellation or replacement:
    /// the Session goes on and its output stays for the next reader. After all
    /// output comes `.ended`, again on every later call, so stop reading there.
    func next() async -> SessionEvent?
    func nextTerminalDelivery() async -> TerminalDelivery?
    func write(_ key: KeyStroke, lease: Lease) async throws(InputError)
    func resize(_ size: Grid, lease: Lease) async throws(InputError)
    func preparePaste(_ text: String, lease: Lease) async throws(InputError) -> PasteDecision
    func decide(_ request: PasteRequest, allow: Bool, lease: Lease) async throws(InputError) -> SafePaste?
    func paste(_ value: SafePaste, lease: Lease) async throws(InputError)
    func close() async
}

public extension Session {
    func nextTerminalDelivery() async -> TerminalDelivery? {
        await next().map(TerminalDelivery.event)
    }
}

enum PTYOutput: Sendable { case stdout([UInt8]), stderr([UInt8]) }
enum PTYWrite: Sendable, Equatable { case bytes([UInt8]), resize(Grid) }

