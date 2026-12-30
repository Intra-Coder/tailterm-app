import Foundation
import Testing
@testable import Shell

private let requests = [
    "52;c;?\u{7}", "52;c;bWFsd2FyZQ==\u{7}", "52;;?\u{1b}\\", "5522;type=read;dGV4dC9wbGFpbg==\u{7}",
].map { bytes($0) }

/// The three findings of the regression review: input, and the text that stays.
private let findings: [(name: String, blocks: [[UInt8]], text: [UInt8]?)] = {
    var all: [(name: String, blocks: [[UInt8]], text: [UInt8]?)] = []
    for request in requests {
        // P0-1: 9E opens an SOS, 9F an APC, and 9D in either opens an OSC.
        for scalar in ["\u{279d}", "\u{27dd}", "\u{1f7dd}", "\u{1f79d}", "\u{dd}", "\u{5e79d}", "\u{de79d}"] {
            for open in ["\u{1b}[1<", "\u{1b}P1:", "\u{1b}Pz"] {
                all.append(("scalar", [joined(bytes("A" + open + scalar), request, bytes("visible"))], bytes("Avisible")))
            }
        }
        // P0-2: the emulator skips the C0 and takes 9C as the rest of the scalar.
        let title = bytes("A\u{1b}]2;t"), rest = joined(bytes("1<\u{dd}"), request, bytes("visible"))
        all.append(("title", [joined(title, [0xc3, 0, 0x9c, 0, 0x9b], rest)], bytes("Avisible")))
        all.append(("title", [joined(title, [0xe2, 13, 0x9c, 0, 0x9b], rest)], bytes("Avisible")))
        all.append(("title", [joined(title, [0xc3, 0, 0x9d], request, bytes("visible"))], bytes("Avisible")))
        // Only the reads: a write that begins with its own ESC is a copy like any other.
        if request.contains(63) {
            for cut: [UInt8] in [[0xc3, 0, 0x9c], [0xe2, 13, 0x9c]] {
                all.append(("lost text", [joined(title, cut, osc, request, bytes("visible"))], bytes("Avisible")))
            }
        }
        // P1: the emulator does not save its state after ESC c.
        for code in ["7501", "7577"] {
            all.append(("reset", [bytes("\u{1b}c\u{1b}]\(code);x\u{1b}z"), joined(bytes("]"), request, bytes("visible"))], nil))
        }
    }
    return all
}()

@Test func reviewedCasesStayClosed() async {
    let later = bytes("\u{1b}]52;;\u{7}\u{1b}]52;c;YQ==\u{7}")
    for finding in findings {
        let input = Array(finding.blocks.joined())
        var deliveries = [finding.blocks, [input], input.map { [$0] }]
        for cut in input.indices.dropFirst() { deliveries.append([Array(input[..<cut]), Array(input[cut...])]) }
        for parts in deliveries {
            let result = await observe(parts)
            #expect(result.copies.isEmpty, "\(finding.name): \(input)")
            #expect(isClean(result.output), "\(finding.name): \(input) → \(result.output)")
            if let text = finding.text { #expect(result.output == text, "\(finding.name): \(input)") }
            // The next copy counts, once, the empty one too.
            let after = await observe(parts + [later])
            #expect(after.copies == ["", "a"] && after.output == result.output, "\(finding.name): \(input)")
            #if canImport(SwiftTerm)
            compareWithEmulator(parts, result, index: 0, cuts: [])
            #endif
        }
        #if canImport(SwiftTerm)
        // The bytes are a real request: without the filter the emulator asks, and the delegate denies.
        #expect(reaches(finding.blocks), "\(finding.name): \(input)")
        #endif
    }
}

/// Every scalar of two to four bytes made of a lead and C1 values, ending in 9D or 90.
private let shielded: [[UInt8]] = {
    var all: [[UInt8]] = []
    for lead: UInt8 in 0xc2...0xf4 {
        let size = lead < 0xe0 ? 2 : (lead < 0xf0 ? 3 : 4)
        var middles: [[UInt8]] = [[]]
        for _ in 0..<(size - 2) { middles = middles.flatMap { middle in (UInt8(0x80)...0x9f).map { middle + [$0] } } }
        for middle in middles {
            for last: UInt8 in [0x9d, 0x90] {
                let scalar = [lead] + middle + [last]
                if String(validating: scalar, as: UTF8.self) != nil { all.append(scalar) }
            }
        }
    }
    return all
}()

@Test func noScalarOpensACommand() {
    #expect(shielded.count > 5000)
    #if canImport(SwiftTerm)
    let meter = Meter()
    #endif
    let sixel = bytes(image), copy = bytes("52;c;YQ==\u{7}")
    for open in openStates {
        for scalar in shielded {
            let input = joined([65], open.bytes, scalar, scalar.last == 0x90 ? sixel : copy)
            let result = filtered([input])
            if !result.copies.isEmpty || !isClean(result.output) { Issue.record("\(open.name): \(input) → \(result)") }
            #if canImport(SwiftTerm)
            if meter.feed(result.output) { Issue.record("unmediated, \(open.name): \(input) → \(result.output)") }
            #endif
        }
    }
}

@Test func scalarsInTextAndTitlesAreUntouched() {
    let common = ["ação Ý ➝ ⟐ ❝ 🝝 👩‍💻 日本語", "\u{90}\u{9c}\u{9d}\u{9f}"]
    for text in common.map({ bytes($0) }) + shielded.map({ joined([116], $0, bytes("52;c;?")) }) {
        let inputs = [text, joined(bytes("\u{1b}]2;"), text, bell), joined(bytes("\u{1b}]0;"), text, st), joined(text, bytes("\u{1b}[1m"), text)]
        for input in inputs {
            var deliveries = [[input], input.map { [$0] }]
            if text.count > 20 {
                for cut in input.indices { deliveries.append([Array(input[..<cut]), Array(input[cut...])]) }
            }
            for parts in deliveries {
                let result = filtered(parts)
                if result.output != input || !result.copies.isEmpty { Issue.record("\(input) → \(result.output)") }
            }
        }
    }
}

/// What tmux, vim and less send, with made-up content.
let programs: [(name: String, output: String)] = [
    ("tmux", "\u{1b}[?1049h\u{1b}[22;0;0t\u{1b}[?1h\u{1b}=\u{1b}[H\u{1b}[2J\u{1b}[?12l\u{1b}[?25h\u{1b}[?1000l\u{1b}[?1006l\u{1b}]112\u{7}\u{1b}]2;obra:0 ➝ ação “Ý”\u{7}\u{1b}(B\u{1b}[m\u{1b}[1;22rana@obra:~$ \u{1b}[K\r\n\u{1b}(0lqqqk\u{1b}(B\u{1b}[23;1H\u{1b}[30m\u{1b}[42m[0] 0:bash* \u{1b}[23;60H\"obra\" 10:00\u{1b}(B\u{1b}[m\u{1b}]8;;\u{1b}\\\u{f}"),
    ("vim", "\u{1b}[?1049h\u{1b}[22;2t\u{1b}[22;1t\u{1b}[>4;2m\u{1b}[?1h\u{1b}=\u{1b}[?2004h\u{1b}[?1004h\u{1b}[1;24r\u{1b}[?12h\u{1b}[?12l\u{1b}[27m\u{1b}[m\u{1b}[H\u{1b}[2J\u{1b}[2;1H▽\u{1b}[6n\u{1b}[2;1H  \u{1b}[3;1H\u{1b}P+q436f\u{1b}\\\u{1b}P$q q\u{1b}\\\u{1b}]10;?\u{7}\u{1b}]11;?\u{7}\u{1b}[?25l\u{1b}[38;5;130m  1 \u{1b}[mlista de café, pão e ❝chá❞\r\n\u{1b}[94m~  \u{1b}[m\u{1b}[?25h"),
    ("less", "\u{1b}[?1049h\u{1b}[22;0;0t\u{1b}[?1h\u{1b}=\rprimeira linha: maçã\u{1b}[m\r\nb\u{8}bo\u{8}old _\u{8}x\r\n\u{1b}[7m(END)\u{1b}[27m\u{1b}[K\r\u{1b}[K\u{1b}[?1l\u{1b}>\u{1b}[?1049l\u{1b}[23;0;0t"),
]

@Test(arguments: programs.indices)
func programsPassUntouched(index: Int) async {
    let input = bytes(programs[index].output)
    for cuts in [[], Array(input.indices)] + input.indices.map({ [$0] }) {
        var previous = 0
        let parts = (cuts + [input.count]).map { cut in defer { previous = cut }; return Array(input[previous..<cut]) }
        let result = await observe(parts)
        #expect(result.output == input && result.copies.isEmpty, "\(programs[index].name), cuts \(cuts)")
    }
}

@Test func anUnfinishedCommandIsHeldWithinTheLimitAndDropped() {
    // A long title is whole up to the limit, whatever the reads.
    for (length, survives) in [(OutputFilter.limit - 4, true), (OutputFilter.limit - 3, false)] {
        let title = joined(bytes("\u{1b}]2;"), Array(repeating: 97, count: length), bell)
        for size in [1, 4096, title.count] {
            var filter = OutputFilter()
            var output: [UInt8] = []
            for start in stride(from: 0, to: title.count, by: size) {
                for case .output(let data) in filter.accept(Array(title[start..<min(start + size, title.count)])) { output += data }
                #expect(filter.retained <= OutputFilter.limit)
            }
            #expect(output == (survives ? title : []) && filter.retained == 0)
        }
    }
    var unfinished = openStates.dropFirst().map(\.bytes)
    unfinished.append(bytes("\u{1b}]52;c;YQ=="))
    unfinished.append([0xe2, 0x9e])
    for open in unfinished {
        var filter = OutputFilter()
        #expect(filter.accept(open).isEmpty && filter.retained <= open.count)
    }
}

/// What the owner may notice, declared: the filter drops what the emulator would not run or
/// would run from a command the Machine left unfinished.
@Test func droppedCommands() {
    let cases: [(String, String)] = [
        ("a\u{1b}]520;x\u{7}b", "ab"), ("a\u{1b}]1337;File=inline=1:SGk=\u{7}b", "ab"), ("a\u{1b}]7577;x\u{7}b", "ab"), ("a\u{1b}]7501;x\0\u{7}b", "ab"),
        ("a\u{1b}_Ga=q;x\u{1b}\\b", "ab"), ("a\u{1b}Ptmux;x\u{1b}\\b", "ab"), ("a\u{1b}^x\u{1b}\\b", "ab"),
        ("a\u{1b}[1<mb", "ab"), ("a\u{1b}]2;cut\u{1b}[1mb", "a\u{1b}[1mb"),
        // Only the title that ESC cut is lost, not the text or the command after it.
        ("a\u{1b}]2;cut\u{1b}]2;next\u{7}b", "a\u{1b}]2;next\u{7}b"), ("a\u{1b}]2;cut\u{1b}Mb", "a\u{1b}Mb"), ("a\u{1b}P$qm\u{7f}\u{1b}\\b", "ab"),
        // A control inside a title is left out, as in the emulator.
        ("a\u{1b}]2;t\ti\u{7}b", "a\u{1b}]2;ti\u{7}b"),
    ]
    for (input, output) in cases {
        #expect(filtered([bytes(input)]).output == bytes(output), "\(input.debugDescription)")
    }
    // A command opened by a C1 inside another one, and one ended by 9C, leave in 7 bits.
    let eight = joined(bytes("\u{1b}[1;"), [0x9b], bytes("2J\u{1b}]2;t"), [0x9c], bytes("\u{1b}P$qm"), [0x9c])
    #expect(filtered([eight]).output == bytes("\u{1b}[2J\u{1b}]2;t\u{1b}\\\u{1b}P$qm\u{1b}\\"))
    #expect(filtered([joined(bytes("a\u{1b}]2;"), [0xff], bytes("\u{7}b"))]).output == bytes("ab")) // Not UTF-8.
    // Without a tmux to unwrap it, the doubled ESC of an ST cuts the copy. BEL ends it.
    let wrapped = "a\u{1b}Ptmux;\u{1b}\u{1b}]52;c;YQ=="
    #expect(filtered([bytes(wrapped + "\u{7}\u{1b}\\b")]).copies == ["a"])
    #expect(filtered([bytes(wrapped + "\u{1b}\u{1b}\\\u{1b}\\b")]).copies.isEmpty)
    // ESC makes the emulator forget half a scalar.
    #expect(filtered([joined([97, 0xc3], bytes("\u{1b}[mb"))]).output == bytes("a\u{1b}[mb"))
    // In text the emulator prints a C1, and so it stays.
    let printed = joined([0x9d], bytes("2;t\u{7}"), [0x90], bytes("1$q"), [0x9b, 109])
    #expect(filtered([printed]).output == printed)
}
