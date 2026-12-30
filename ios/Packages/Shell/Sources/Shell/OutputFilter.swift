import Foundation

/// Lets through only what it recognises: text, and whole commands from a known list.
///
/// A command is held until it is complete and leaves in one piece, in its 7-bit form. So the
/// emulator is back in plain text after every piece, where it prints any byte from 0x20 up
/// and opens a command only at ESC. A wrong guess here about how the emulator reads a
/// malformed command can change the text on screen, but cannot start a command.
struct OutputFilter {
    private enum State {
        case text
        case escape, escapeIntermediate
        case csiEntry, csiParameter, csiIntermediate, csiIgnore
        case osc, apc, sos // PM is read as SOS.
        case dcsEntry, dcsParameter, dcsIntermediate, dcsIgnore, dcsData
    }

    /// Bytes held for one command. It fits a copy of 100,000 payload bytes.
    static let limit = 100_016
    /// The OSC commands that SwiftTerm 1.99.6 runs (EscapeSequenceParser.swift:846-878), without
    /// the clipboard (52 and 5522), files and images (1337) and 7577, which it only announces.
    static let allowed: Set<Int> = [
        0, 1, 2, 4, 6, 7, 8, 9, 10, 11, 12, 22, 104, 110, 111, 112, 133, 777, 7501,
    ]

    private var state = State.text
    private var held: [UInt8] = []
    /// ESC arrived inside a string. Only a backslash right after it completes the command.
    private var closing = false
    /// Too long, or with bytes that the emulator does not read the way they look.
    private var rejected = false
    /// A control was left out of it, or it began inside a scalar. It never approves a copy.
    private var altered = false
    /// Right after a string starts, or after a control inside it, a C1 is a control as well.
    private var afterControl = false
    /// The start of a scalar in text, as the emulator would keep it until the rest arrives.
    private var partial: [UInt8] = []
    /// Continuation bytes that an OSC still expects. Controls in between do not count.
    private var owed = 0
    /// The same as owed, over the raw bytes, where anything else in between ends the scalar.
    private var remaining = 0
    private var insideScalar = false
    private var output: [UInt8] = []
    private var events: [FilteredOutput] = []
    private var lease: Lease?
    private var commandLease: Lease?
    /// A legacy title can use byte 9C as £. Prefer BEL or ESC backslash for titles on the terminal.
    var titleUsesSevenBitST = false

    var retained: Int { held.count + partial.count }

    /// Whatever is still incomplete when the Session ends is dropped with the filter.
    mutating func accept(_ bytes: [UInt8]) -> [SessionEvent] {
        deliveries(bytes, lease: nil).map(\.event)
    }

    mutating func deliveries(_ bytes: [UInt8], lease: Lease?) -> [FilteredOutput] {
        self.lease = lease
        for byte in bytes {
            insideScalar = remaining > 0 && Self.isContinuation(byte)
            remaining = insideScalar ? remaining - 1 : Self.length(byte) - 1
            step(byte)
        }
        return drain()
    }

    private mutating func flush() {
        if !output.isEmpty { events.append(FilteredOutput(.output(output))) }
        output = []
    }

    private mutating func drain() -> [FilteredOutput] {
        flush()
        defer { events = [] }
        return events
    }

    // MARK: Reading

    private mutating func step(_ byte: UInt8) {
        switch state {
        case .text: text(byte)
        default: command(byte)
        }
    }

    private mutating func text(_ byte: UInt8) {
        if byte == 27 {
            open(.escape, [27])
        } else if byte < 32 {
            output.append(byte)
        } else if !partial.isEmpty {
            // As in the emulator, a lead byte takes the bytes it announced, valid or not.
            partial.append(byte)
            if partial.count == Self.length(partial[0]) {
                output += partial
                partial = []
            }
        } else if Self.length(byte) > 1 {
            partial = [byte]
        } else {
            // A raw 9D or 90 too: text that is not UTF-8 has them, and the emulator prints them here.
            output.append(byte)
        }
    }

    private mutating func command(_ byte: UInt8) {
        if closing {
            closing = false
            if byte == 92 { complete([27, 92]); return }
            // Any other byte after ESC cancels the command that ESC would have ended.
            open(.escape, [27])
        }
        if byte == 27 {
            if isString { closing = true } else { open(.escape, [27]) }
        } else if byte < 32 {
            control(byte)
        } else if state == .osc || state == .apc {
            string(byte)
        } else if byte == 0x7f {
            altered = true
            if state == .dcsData { rejected = true }
        } else if byte >= 0xa0 {
            // Only these read on after a byte that is not ASCII, and then none of them may leave.
            if state == .csiIgnore || state == .dcsIgnore || state == .dcsData { rejected = true } else { close() }
        } else if byte == 0x9c && state == .dcsData {
            complete([27, 92])
        } else if byte >= 0x80 {
            introduce(byte)
        } else {
            advance(byte)
        }
    }

    private var isString: Bool {
        switch state {
        case .osc, .apc, .sos, .dcsEntry, .dcsParameter, .dcsIntermediate, .dcsIgnore, .dcsData: true
        default: false
        }
    }

    /// SwiftTerm reads OSC 7501 and 7577 by rules of their own.
    private var isStrict: Bool {
        state == .osc && (held.starts(with: Array("\u{1b}]7501;".utf8)) || held.starts(with: Array("\u{1b}]7577;".utf8)))
    }

    private mutating func control(_ byte: UInt8) {
        let text = state == .osc || state == .apc
        if byte == 7 && text {
            complete([7])
        } else if byte == 0x19 || byte == 0x1a || (byte == 0x18 && text) {
            close()
            // The emulator prints EM in text.
            if byte != 0x19 { output.append(byte) }
        } else {
            altered = true
            if state == .dcsData { rejected = true }
            // Inside ESC and CSI the emulator runs a control at once, and reads on.
            if !isString { output.append(byte) }
            // A program status keeps the control, and so nothing after it is special.
            if isStrict { owed = 0; return }
        }
        afterControl = true
    }

    private var isTitle: Bool {
        guard state == .osc, let separator = held.prefix(10).firstIndex(of: 59), let number = Self.number(held[2..<separator]) else { return false }
        return (0...2).contains(number)
    }

    private mutating func string(_ byte: UInt8) {
        let first = afterControl
        afterControl = false
        let c1 = (0x80...0x9f).contains(byte) && byte != 0x9c
        // In a PTY title, a C1 after TAB (or another C0) can still be a legacy character.
        let legacyTitle = titleUsesSevenBitST && (c1 && first || byte == 0x9c) && isTitle
        if c1 && first && !legacyTitle {
            introduce(byte)
        } else if owed > 0 && Self.isContinuation(byte) {
            owed -= 1
            hold(byte)
        } else if byte == 0x9c && state == .osc && !legacyTitle {
            complete([27, 92])
        } else {
            // Any other C1 is payload here, which makes the command invalid.
            owed = max(Self.length(byte) - 1, 0)
            hold(byte)
        }
    }

    /// A C1 control abandons the command it interrupts. Its two-byte form means the same.
    private mutating func introduce(_ byte: UInt8) {
        let fromText = insideScalar || owed > 0
        close()
        guard [0x84, 0x85, 0x88, 0x90, 0x98, 0x9b, 0x9d, 0x9e, 0x9f].contains(byte) else { return }
        open(.escape, [27])
        advance(byte - 0x40)
        // Text for the owner never approves a copy.
        altered = fromText
    }

    /// One printable ASCII byte, by the parser table of SwiftTerm 1.99.6.
    private mutating func advance(_ byte: UInt8) {
        let intermediate = byte < 0x30, digit = byte < 0x3a || byte == 0x3b, final = byte >= 0x40
        hold(byte)
        switch state {
        case .escape:
            switch byte {
            case 0x20...0x2f: state = .escapeIntermediate
            case 0x50: state = .dcsEntry
            case 0x58, 0x5e: state = .sos
            case 0x5b: state = .csiEntry
            case 0x5d, 0x5f:
                state = byte == 0x5d ? .osc : .apc
                afterControl = true
            default: complete([])
            }
        case .escapeIntermediate: if !intermediate { complete([]) }
        case .csiEntry, .csiParameter, .csiIntermediate:
            if final { complete([]) }
            else if intermediate { state = .csiIntermediate }
            else if state == .csiEntry && byte == 0x3a { close() }
            else if state == .csiEntry || (state == .csiParameter && (digit || byte == 0x3a)) { state = .csiParameter }
            else { state = .csiIgnore }
        case .csiIgnore: if final { close() }
        case .dcsEntry, .dcsParameter, .dcsIntermediate:
            if final { state = .dcsData }
            else if intermediate { state = .dcsIntermediate }
            else if (state == .dcsEntry && byte != 0x3a) || (state == .dcsParameter && digit) { state = .dcsParameter }
            else { state = .dcsIgnore }
        default: break
        }
    }

    // MARK: Holding

    private mutating func open(_ next: State, _ bytes: [UInt8]) {
        close()
        // ESC makes the emulator forget an unfinished scalar.
        partial = []
        state = next
        held = bytes
        commandLease = lease
    }

    private mutating func close() {
        state = .text
        held = []
        closing = false
        rejected = false
        altered = false
        afterControl = false
        owed = 0
        commandLease = nil
    }

    private mutating func hold(_ byte: UInt8) {
        // APC, SOS and PM never leave, and nor does a malformed command.
        if state == .apc || state == .sos || state == .csiIgnore || state == .dcsIgnore { return }
        if held.count < Self.limit { held.append(byte) } else { rejected = true }
    }

    // MARK: Deciding

    private mutating func complete(_ terminator: [UInt8]) {
        defer { close() }
        guard !rejected else { return }
        switch state {
        case .osc:
            let body = held.dropFirst(2)
            let end = body.firstIndex(of: 59) ?? body.endIndex
            guard let number = Self.number(body[..<end]) else { return }
            if number == 52 && !altered, let text = Self.copy(body[end...].dropFirst()) {
                flush()
                events.append(FilteredOutput(.copy(text)))
            }
            // The emulator refuses a program status with a control inside, so do not mend it.
            guard number != 7501 || !altered else { return }
            guard Self.allowed.contains(number), String(validating: body, as: UTF8.self) != nil else { return }
        case .dcsData:
            // Only the two queries, $q and +q. A final q alone would be a Sixel image.
            let body = held.dropFirst(2).drop { (48...59).contains($0) }
            guard body.starts(with: [36, 113]) || body.starts(with: [43, 113]) else { return }
        case .escape, .escapeIntermediate, .csiEntry, .csiParameter, .csiIntermediate: break
        default: return
        }
        if state == .csiEntry || state == .csiParameter || state == .csiIntermediate,
           !altered, let query = TerminalQuery(held) {
            flush()
            events.append(FilteredOutput(.output(held), query: .query(query, lease: commandLease)))
        } else {
            output += held + terminator
        }
    }

    private static func copy(_ payload: ArraySlice<UInt8>) -> String? {
        guard payload.count <= 100_000, let separator = payload.firstIndex(of: 59),
              payload[..<separator].allSatisfy({ "cpsq01234567".utf8.contains($0) }) else { return nil }
        let encoded = payload[(separator + 1)...]
        guard let decoded = Data(base64Encoded: Data(encoded)),
              decoded.base64EncodedData().elementsEqual(encoded) else { return nil }
        return String(validating: decoded, as: UTF8.self)
    }

    private static func number(_ digits: ArraySlice<UInt8>) -> Int? {
        guard !digits.isEmpty else { return nil }
        var number = 0
        for digit in digits {
            guard (48...57).contains(digit) else { return nil }
            number = min(number * 10 + Int(digit - 48), 1_000_000)
        }
        return number
    }

    private static func isContinuation(_ byte: UInt8) -> Bool { (0x80...0xbf).contains(byte) }

    /// How many bytes the scalar that starts here has. A byte that starts none counts as one.
    private static func length(_ byte: UInt8) -> Int {
        switch byte {
        case 0xc2...0xdf: 2
        case 0xe0...0xef: 3
        case 0xf0...0xf4: 4
        default: 1
        }
    }
}

struct FilteredOutput {
    let event: SessionEvent
    let query: TerminalDelivery?

    init(_ event: SessionEvent, query: TerminalDelivery? = nil) {
        self.event = event
        self.query = query
    }
}
