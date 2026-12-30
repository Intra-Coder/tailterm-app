/// The inquiries with replies on the keyboard channel. There is no payload of arbitrary bytes.
public enum TerminalQuery: Sendable, Equatable {
    case primaryAttributes, secondaryAttributes
    case status(dec: Bool), cursor(dec: Bool)
    case privateMode(Mode)

    public struct Mode: Sendable, Equatable {
        public let number: Int

        public init?(_ number: Int) {
            guard (1...9999).contains(number) else { return nil }
            self.number = number
        }

        // libvterm's request_dec_mode. The remaining numbers get status 0.
        public var isKnown: Bool {
            switch number {
            case 1, 5, 6, 7, 12, 25, 69, 1000, 1002, 1003, 1004, 1005, 1006, 1015, 1047, 2004: true
            default: false
            }
        }
    }

    init?(_ bytes: [UInt8]) {
        guard bytes.count <= 16, bytes.starts(with: [27, 91]) else { return nil }
        switch String(decoding: bytes.dropFirst(2), as: UTF8.self) {
        case "c", "0c": self = .primaryAttributes
        case ">c", ">0c": self = .secondaryAttributes
        case "5n": self = .status(dec: false)
        case "?5n": self = .status(dec: true)
        case "6n": self = .cursor(dec: false)
        case "?6n": self = .cursor(dec: true)
        default:
            let digits = bytes.dropFirst(3).dropLast(2)
            guard bytes.count >= 6, bytes[2] == 63, bytes.suffix(2).elementsEqual([36, 112]),
                  digits.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(String(decoding: digits, as: UTF8.self)),
                  let mode = Mode(number) else { return nil }
            self = .privateMode(mode)
        }
    }
}

/// One reply retained until it leaves the writer or is discarded. The bytes are always built here.
public final class TerminalReply: Sendable {
    private let suffix: String
    private init(_ suffix: String) { self.suffix = suffix }

    public static func primaryAttributes() -> TerminalReply { TerminalReply("?1;2c") }
    public static func secondaryAttributes() -> TerminalReply { TerminalReply(">0;100;0c") }
    public static func status(dec: Bool) -> TerminalReply { TerminalReply(dec ? "?0n" : "0n") }

    public static func cursor(dec: Bool, row: Int, column: Int) -> TerminalReply {
        let row = min(max(row, 1), 65535)
        let column = min(max(column, 1), 65535)
        return TerminalReply("\(dec ? "?" : "")\(row);\(column)R")
    }

    public static func privateMode(_ mode: TerminalQuery.Mode, set: Bool) -> TerminalReply {
        TerminalReply("?\(mode.number);\(mode.isKnown ? (set ? 1 : 2) : 0)$y")
    }

    public var key: KeyStroke { KeyStroke(bytes: [27, 91] + suffix.utf8, reply: self) }
}

public enum TerminalDelivery: Sendable {
    case event(SessionEvent)
    case query(TerminalQuery, lease: Lease?)
}
