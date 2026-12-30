#if canImport(SwiftTerm)
import Foundation
@testable import SwiftTerm
import Testing
@testable import Shell

private struct Seen {
    var requests = 0
    var images = 0
    /// Left inside a command after one of the parts.
    var open = false
    var titles: [String] = []
    var rows: [String] = []
    /// An image moves the cursor, so only the words are comparable with one.
    var words: String { rows.joined() }
}

/// Behind the filter no command may even be dispatched. Without it, OSC 52 goes on to the delegate.
private func show(_ parts: [[UInt8]], filtered: Bool = true) -> Seen {
    let probe = Probe()
    let terminal = probe.makeTerminal(cols: 90)
    var seen = Seen()
    // The real parser, for the state after each part. ESC c resets this one.
    let parser = Mirror(reflecting: terminal).descendant("parser") as! EscapeSequenceParser
    for code in filtered ? [52, 5522] : [5522] { terminal.registerOscHandler(code: code) { _ in seen.requests += 1 } }
    for part in parts {
        terminal.feed(byteArray: part)
        seen.open = seen.open || parser.currentState != .ground
    }
    // The delegate denies what does arrive, and answers nothing.
    if probe.clipboardAccesses > 0 || probe.sent.starts(with: osc + bytes("52;")) { Issue.record("not denied: \(parts)") }
    seen.requests += probe.queries + probe.writes
    seen.titles = probe.titles
    seen.images = probe.images
    seen.rows = (0..<3).map { terminal.getLine(row: $0)?.translateToString(trimRight: true) ?? "" }
        // DEL has no width, and lands on a cell or not according to where a run of text begins.
        .map { $0.replacing("\u{7f}", with: "") }
    return seen
}

/// In plain text SwiftTerm prints EM or not according to what came before.
private func hasEMInText(_ input: [UInt8]) -> Bool {
    guard input.contains(0x19) else { return false }
    let probe = Probe()
    let terminal = probe.makeTerminal()
    let parser = EscapeSequenceParser()
    for byte in input {
        if byte == 0x19 && parser.currentState == .ground { return true }
        parser.parse(data: [byte], terminal)
    }
    return false
}

/// What the filter let through does nothing by itself, and shows the text the raw bytes show.
/// Returns whether the raw bytes asked for something, and whether the text was compared.
private func compare(_ input: [UInt8], _ parts: [[UInt8]]) -> (reached: Bool, text: Bool) {
    let result = filtered(parts)
    // The view may cut its reads anywhere, so try both extremes and the cuts given.
    let single = parts.count == input.count
    let outcomes = [show([result.output]), show(result.output.map { [$0] })] + (single ? [] : [show(result.chunks)])
    if !isClean(result.output) || show(result.chunks).open { Issue.record("left open: \(input) → \(result.chunks)") }
    for outcome in outcomes where outcome.requests + outcome.images > 0 {
        Issue.record("unmediated: \(input) → \(result.output)")
    }
    let raw = [show([input], filtered: false), show(input.map { [$0] }, filtered: false)]
        + (single ? [] : [show(parts, filtered: false)])
    let reached = raw.contains { $0.requests + $0.images > 0 }
    if hasEMInText(input) || hasEMInText(result.output) { return (reached, false) }
    // Without a filter some cuts already show different text. The filter shows what one of them
    // does, and never less than the emulator shows when it reads everything at once. After a CR
    // the count says nothing: it depends on how much of the old line the new text covers.
    let least = input.contains(13) ? 0 : raw[0].words.count
    for outcome in outcomes where outcome.words.count < least || !raw.contains(where: {
        $0.images > 0 ? $0.words == outcome.words : $0.rows == outcome.rows
    }) {
        Issue.record("text \(outcome.rows) instead of \(raw.map(\.rows)): \(input) → \(result.output)")
    }
    return (reached, true)
}

@Test(arguments: openStates.indices)
func interruptedCommandsInTheEmulator(state: Int) {
    var reached = 0, compared = 0
    for input in interrupted(openStates[state].bytes) {
        let result = compare(input, input.map { [$0] })
        if result.reached { reached += 1 }
        if result.text { compared += 1 }
    }
    print("\(openStates[state].name): 1350 inputs, \(reached) raw requests, \(compared) texts compared")
    #expect(reached > 100 && compared > 600, "\(openStates[state].name): \(reached) raw requests, \(compared) texts")
}

private struct Generator {
    var seed: UInt64
    mutating func below(_ bound: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int(seed >> 33) % bound
    }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

private let pieces: [[UInt8]] = [
    "\u{1b}", "\u{1b}", "]", "]", "P", "[", "_", "^", "X", "\\", "5", "2", "52", "52", "5522", "0", "1", ";", ";", ":", "<", " ",
    "z", "c;?", "c;YQ==", "]52;c;?\u{7}", "\u{1b}]52", "\u{1b}]52;c;YQ==", "\u{1b}]5522", "\u{1b}P1;", "q", "0;0q#1;2;100;0;0#1!3~",
    "\0", "\u{7}", "\u{18}", "\u{18}", "\u{1a}", "\u{19}", "\r", "\u{7f}", "\u{1b}\\", "\u{e9}", "\u{dd}", "\u{d0}", "\u{dc}", "\u{201d}", "\u{9c}", "\u{9d}",
    // Scalars of three and four bytes with C1 values in the middle and at the end.
    "\u{279d}", "\u{27d0}", "\u{27dd}", "\u{275d}", "\u{1f7dd}", "\u{1f750}", "\u{5e75d}", "\u{10f79d}", "[1<", "[1<\u{279d}", "Pz\u{27dd}",
    // The reset that leaves the emulator in ESC after a strict command.
    "\u{1b}c", "\u{1b}c\u{1b}]7501;x\u{1b}z", "\u{1b}c\u{1b}]7577;x\u{1b}z", "\u{1b}]7501;", "\u{1b}]7577;", "\u{1b}]2;t",
].map { bytes($0) } + [[0x84], [0x90], [0x98], [0x9b], [0x9c], [0x9d], [0x9e], [0x9f], [0xc3], [0xe2, 0x9c],
    // A lead byte, a C0 and then a C1.
    [0xc3, 0, 0x9c], [0xc3, 0, 0x9d], [0xe2, 13, 0x9c], [0xe2, 0, 0x9e, 0x9d], [0xf0, 0x9f, 7, 0x9d], [0xc3, 0x18, 0x9b]]

@Test(arguments: 0..<8)
func randomPiecesInTheEmulator(shard: Int) {
    var random = Generator(seed: 0x52005522 + UInt64(shard))
    var reached = 0, compared = 0
    for _ in 0..<3000 {
        var input: [UInt8] = [65]
        for _ in 0..<(3 + random.below(9)) { input += random.pick(pieces) }
        input += bytes("visible")
        var parts: [[UInt8]] = [[]]
        for byte in input {
            if random.below(4) == 0 { parts.append([]) }
            parts[parts.count - 1].append(byte)
        }
        let result = compare(input, parts)
        if result.reached { reached += 1 }
        if result.text { compared += 1 }
    }
    print("random shard \(shard): 3000 inputs, \(reached) raw requests, \(compared) texts compared")
    // Without the filter, only what gets as far as the delegate counts as a request.
    #expect(reached > 50 && compared > 1200, "\(reached) raw requests, \(compared) texts")
}
#endif
