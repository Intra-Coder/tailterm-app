import Foundation
import Testing
@testable import Shell

// Commands that a removal could assemble out of pieces the Machine sent apart.
let image = "0;0q#1;2;100;0;0#1!3~\u{1b}\\"
let openStates: [(name: String, bytes: [UInt8])] = [
    ("text", []), ("ESC", esc), ("ESC SP", bytes("\u{1b} ")),
    ("CSI", bytes("\u{1b}[1;")), ("CSI ignored", bytes("\u{1b}[1<")),
    ("OSC number", bytes("\u{1b}]5")), ("OSC title", bytes("\u{1b}]2;ti")),
    ("DCS", bytes("\u{1b}P1;")), ("DCS ignored", bytes("\u{1b}P1:")), ("DCS data", bytes("\u{1b}Pzda")),
    ("APC", bytes("\u{1b}_x")), ("PM", bytes("\u{1b}^x")), ("SOS", bytes("\u{1b}Xx")),
]
private let cutShort: [[UInt8]] = [
    "\u{1b}]52", "\u{1b}]0052", "\u{1b}]52;c", "\u{1b}]52;c;YQ==", "\u{1b}]5522", "\u{1b}]5522;type=read",
    "\u{1b}P1", "\u{1b}P0;0q#1",
].map { bytes($0) } + [[0x9d, 53, 50], [0x90, 49]]
private let interruptions: [[UInt8]] = [
    [24], [26], esc, st, bell, [0x9c], bytes("\u{9c}"), [0x9d], bytes("\u{9d}"), bytes("\u{dd}"),
    [0x90], bytes("\u{90}"), [0x9b], [0x84], [0x19],
]
private let rests: [[UInt8]] = [
    "", "]52;c;?\u{7}", "]52;c;YQ==\u{7}", "52;c;?\u{7}", ";c;?\u{7}", "2;c;YQ==\u{7}",
    "]5522;type=read;dGV4dC9wbGFpbg==\u{7}", image, "P" + image,
].map { bytes($0) }

/// Every open state, target cut short, interruption and rest, followed by text.
func interrupted(_ open: [UInt8]) -> [[UInt8]] {
    var inputs: [[UInt8]] = []
    for target in cutShort {
        for stop in interruptions {
            for rest in rests {
                var input: [UInt8] = [65]
                for part in [open, target, stop, rest, bytes("visible")] { input += part }
                inputs.append(input)
            }
        }
    }
    return inputs
}

/// The filter alone, one call to accept per part.
func filtered(_ parts: [[UInt8]]) -> (output: [UInt8], copies: [String], chunks: [[UInt8]]) {
    var filter = OutputFilter()
    var result: (output: [UInt8], copies: [String], chunks: [[UInt8]]) = ([], [], [])
    for event in parts.flatMap({ filter.accept($0) }) {
        switch event {
        case .output(let data):
            result.output += data
            result.chunks.append(data)
        case .copy(let text, _): result.copies.append(text)
        case .ended: break
        }
    }
    return result
}

// From the regression review. Expected bytes were checked against SwiftTerm 1.99.6.
@Test(arguments: [
    ("clipboard read", "\u{1b}\u{1b}]52\u{18}]52;c;?\u{7}", "\u{18}]52;c;?\u{7}"),
    ("clipboard write", "\u{1b}\u{1b}]52\u{18}]52;c;bWFsd2FyZQ==\u{7}", "\u{18}]52;c;bWFsd2FyZQ==\u{7}"),
    ("OSC 5522", "\u{1b}\u{1b}]5522\u{18}]5522;type=read;dGV4dC9wbGFpbg==\u{7}",
     "\u{18}]5522;type=read;dGV4dC9wbGFpbg==\u{7}"),
    ("Sixel", "\u{1b}P1;\u{1b}]52\u{18}" + image, "\u{18}" + image),
    ("lost letter", "A\u{1b}[1;\u{1b}]52\u{18}visible", "A\u{18}visible"),
])
func cancelledCommandDoesNotJoinTheNext(name: String, input: String, expected: String) async {
    for cancel: UInt8 in [24, 26] {
        let raw = bytes(input).map { $0 == 24 ? cancel : $0 }
        let wanted = bytes(expected).map { $0 == 24 ? cancel : $0 }
        for cuts in [[], Array(raw.indices)] + raw.indices.map({ [$0] }) {
            await exercise(Vector(input: raw, output: wanted, copies: []), cuts: cuts, index: Int(cancel))
            // A valid copy afterwards still counts, once each, the empty one too.
            let later = bytes("\u{1b}]52;;\u{7}\u{1b}]52;c;YQ==\u{7}")
            await exercise(Vector(input: raw + later, output: wanted, copies: ["", "a"]), cuts: cuts, index: Int(cancel))
        }
    }
}

// SwiftTerm leaves an OSC at a C1 that follows a C0, so the filter stops removing there.
@Test func controlAfterControlDoesNotJoinTheNext() async {
    for command in ["52", "0052", "5522", "52;c;YQ=="] {
        let tail = bytes("]52;c;?\u{7}visible")
        let raw = esc + osc + bytes(command + "\0") + [0x81] + tail
        for cuts in [[], Array(raw.indices)] + raw.indices.map({ [$0] }) {
            await exercise(Vector(input: raw, output: tail, copies: []), cuts: cuts, index: 0)
        }
    }
}

// The offline record of what the SwiftTerm run approved: 1,350 inputs per state. The command
// that was open leaves nothing behind, so the states that read a raw C1 alike give the same output.
// A deliberate change to the output needs that run again before a new value here.
private func approved(_ state: String) -> UInt64 {
    switch state {
    case "text": 9164266984861143877
    case "OSC number", "OSC title": 2114604140526715490
    case "APC": 16152876284618842584
    default: 3210561317527505739
    }
}

@Test(arguments: openStates.indices)
func interruptedCommandsMatchTheRecord(state: Int) {
    var digest: UInt64 = 0xcbf29ce484222325
    func add(_ data: [UInt8]) { for byte in data + [255] { digest = (digest ^ UInt64(byte)) &* 0x100000001b3 } }
    let inputs = interrupted(openStates[state].bytes)
    for (index, input) in inputs.enumerated() {
        let whole = filtered([input])
        if !isClean(whole.output) { Issue.record("not clean: \(input) → \(whole.output)") }
        add(whole.output)
        whole.copies.forEach { add(bytes($0)) }
        // Every cut for one rest of each combination, and all cuts at once for the others.
        let cuts = index % rests.count == (index / rests.count) % rests.count
            ? input.indices.map { [Array(input[..<$0]), Array(input[$0...])] } : [input.map { [$0] }]
        for parts in cuts {
            let result = filtered(parts)
            if result.output != whole.output || result.copies != whole.copies { Issue.record("\(input), \(parts.count)") }
        }
    }
    #expect(inputs.count == 1350)
    #expect(digest == approved(openStates[state].name), "\(openStates[state].name)")
}
