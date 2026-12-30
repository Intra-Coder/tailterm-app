#if canImport(SwiftTerm)
import Foundation
import SwiftTerm
import Testing
@testable import Shell

/// The commands that never leave although SwiftTerm knows them: the clipboard, files and
/// images, and one that it only announces to observers.
private let withheld: Set<Int> = [52, 1337, 5522, 7577]

/// Reads the dispatch tables in the source that this very build linked. A command that a
/// later SwiftTerm adds fails here until someone decides whether it may pass.
@Test func theListMatchesTheTablesOfSwiftTerm() throws {
    let source = "checkouts/SwiftTerm/Sources/SwiftTerm/EscapeSequenceParser.swift"
    var directory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    while directory.path != "/" && !FileManager.default.fileExists(atPath: directory.appending(path: source).path) {
        directory.deleteLastPathComponent()
    }
    let text = try String(contentsOf: directory.appending(path: source), encoding: .utf8)
    func body(_ name: String) throws -> Substring {
        let start = try #require(text.range(of: "    func \(name)"))
        let end = try #require(text.range(of: "\n    }\n", range: start.upperBound..<text.endIndex))
        return text[start.lowerBound..<end.lowerBound]
    }
    let osc = try body("dispatchOsc"), listed = osc.matches(of: /\n        case ([0-9, ]+):/)
    #expect(listed.count == osc.matches(of: /\n        case\b/).count) // None is a range or a name.
    let numbers = listed.flatMap { $0.1.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
    #expect(Set(numbers) == OutputFilter.allowed.union(withheld))
    let queries = try body("dispatchDcs").matches(of: /collect(?: == |\.)(.*?) && code == (0x..)/).map { "\($0.1) \($0.2)" }
    #expect(queries == ["[0x24] 0x71", "[0x2b] 0x71", "isEmpty 0x71"]) // The last one is Sixel.
    #expect(try body("dispatchApc").matches(of: /case (0x..):/).map { String($0.1) } == ["0x47"]) // Kitty images.
}

/// One emulator fed with the bytes as they come, and one behind the filter.
final class Pair {
    let raw = Probe(), behind = Probe()
    private let first: Terminal, second: Terminal
    private var filter = OutputFilter()

    private let rows: Int

    init(rows: Int = 3) {
        self.rows = rows
        (first, second) = (raw.makeTerminal(rows: rows), behind.makeTerminal(rows: rows))
    }

    var shown: [String] { rows(of: first) }
    var behindShown: [String] { rows(of: second) }
    var showsTheSame: Bool { rows(of: first) == rows(of: second) }

    func feed(_ input: [UInt8]) {
        first.feed(byteArray: input)
        for case .output(let data) in filter.accept(input) { second.feed(byteArray: data) }
    }

    /// The same screen, titles, replies and cursor. Asks both for modes, colors and style.
    func isSame(asking: Bool = true) -> Bool {
        if asking {
            var questions: String = "\u{1b}[6n\u{1b}[?u\u{1b}P$qm\u{1b}\\\u{1b}P$qr\u{1b}\\\u{1b}P$q q\u{1b}\\\u{1b}]4;1;?\u{7}\u{1b}]10;?\u{7}\u{1b}]11;?\u{7}\u{1b}]12;?\u{7}"
            for mode in [1, 5, 6, 7, 12, 25, 45, 66, 69, 1000, 1002, 1003, 1004, 1006, 1007, 1016, 1049, 2004, 2026, 2027, 2031, 2048, 5522] {
                questions += "\u{1b}[?\(mode)$p"
            }
            for terminal in [first, second] { terminal.feed(text: questions) }
        }
        return raw.sent == behind.sent && raw.titles == behind.titles && showsTheSame
    }

    private func rows(of terminal: Terminal) -> [String] {
        (0..<rows).map { terminal.getLine(row: $0)?.translateToString(trimRight: true) ?? "" }
    }
}

@Test func knownCommandsLeaveTheEmulatorAlike() {
    #expect(Set(samples.keys) == OutputFilter.allowed)
    let pair = Pair()
    pair.feed(bytes("ab\r\ncd"))
    for (number, contents) in samples.sorted(by: { $0.key < $1.key }) {
        for content in contents {
            for end in ends {
                pair.feed(joined(bytes("\u{1b}]\(number);\(content)"), end, bytes("x")))
                #expect(pair.isSame(), "OSC \(number);\(content), \(end)")
            }
        }
        pair.feed(bytes("\u{1b}]\(number)\u{7}"))
        #expect(pair.isSame(), "OSC \(number)")
    }
    for query in ["$qm", "$qr", "$q q", "$qs", "$q\"p", "$q\"q", "$q?", "+q544e", "+q544e;436f", "+q7a7a", "1$qm"] {
        for end in [st, [0x9c]] {
            pair.feed(bytes("\u{1b}P" + query) + end)
            #expect(pair.isSame(), "DCS \(query), \(end)")
        }
    }
}

@Test func everyQueryIsAnsweredAsWithoutTheFilter() {
    for query in ["\u{1b}[c", "\u{1b}[>c", "\u{1b}[5n", "\u{1b}[6n", "\u{1b}[?6n", "\u{1b}[>q", "\u{1b}[18t", "\u{1b}[?u", "\u{1b}Z",
                  "\u{1b}[?2004$p", "\u{1b}[4$p", "\u{1b}[?5522$p", "\u{1b}P$qm\u{1b}\\", "\u{1b}P$q q\u{1b}\\", "\u{1b}P+q544e\u{1b}\\", "\u{1b}]4;1;?\u{7}",
                  "\u{1b}]10;?\u{7}", "\u{1b}]11;?\u{1b}\\", "\u{1b}]12;?\u{7}"] {
        let pair = Pair()
        pair.feed(bytes(query))
        #expect(!pair.raw.sent.isEmpty && pair.isSame(asking: false), "\(query.debugDescription)")
    }
}

/// CSI and ESC have no list: every well-formed one passes, byte for byte, new ones included.
@Test func everyWellFormedSequencePasses() {
    let pair = Pair()
    for final in UInt8(0x30)...0x7e {
        pair.feed(bytes("ab\r\ncd"))
        for between in ["", " ", "#", "$", "%", "(", ")", "*", "+"] {
            let input = joined(bytes("\u{1b}" + between), [final])
            if between.isEmpty && [0x50, 0x58, 0x5b, 0x5d, 0x5e, 0x5f].contains(final) { continue }
            if filtered([input]).output != input { Issue.record("\(input)") }
            pair.feed(input)
        }
        if final >= 0x40 {
            for prefix in ["", "?", ">", "=", "<"] {
                for parameters in ["", "1", "2;2", "4:3"] {
                    for between in ["", " ", "!", "\"", "$", "'", "*"] {
                        if prefix.isEmpty && parameters.first == ":" { continue }
                        let input = joined(bytes("\u{1b}[\(prefix)\(parameters)\(between)"), [final])
                        if filtered([input]).output != input { Issue.record("\(input)") }
                        pair.feed(input)
                    }
                }
            }
        }
        #expect(pair.isSame(), "final \(final)")
    }
}

/// What SwiftTerm itself does with a raw 9D or 90, filter off, with every cut around it.
@Test func whatARawIntroducerDoesInEachState() {
    var opened: Set<String> = []
    for state in openStates {
        for (byte, request) in [(UInt8(0x9d), "52;c;?\u{7}"), (0x9d, "52;c;YQ==\u{7}"), (0x90, image)] {
            let input = joined([65], state.bytes, [byte], bytes(request), bytes("visible"))
            let halves = input.indices.dropFirst().map { [Array(input[..<$0]), Array(input[$0...])] }
            for parts in [[input], input.map { [$0] }] + halves {
                let probe = Probe()
                let terminal = probe.makeTerminal(cols: 90)
                for part in parts { terminal.feed(byteArray: part) }
                // The delegate denies what gets to it, and answers nothing.
                #expect(probe.clipboardAccesses == 0 && probe.sent.isEmpty, "\(state.name): \(parts)")
                let asked = probe.queries + probe.writes + probe.images > 0
                if asked { opened.insert(state.name) }
                let row = terminal.getLine(row: 0)?.translateToString(trimRight: true) ?? ""
                if state.name == "text" {
                    let printed = request.prefix { $0 != "\u{7}" && $0 != "\u{1b}" }
                    #expect(!asked && row.contains(printed) && row.hasSuffix("visible"), "\(row)")
                }
                #expect(!reachesBehindFilter(parts), "\(state.name): \(parts)")
            }
        }
    }
    // Text is the only state where it is just a character.
    #expect(opened == Set(openStates.map(\.name)).subtracting(["text"]), "\(opened)")
}

private func reachesBehindFilter(_ parts: [[UInt8]]) -> Bool {
    let meter = Meter()
    return filtered(parts).chunks.map { meter.feed($0) }.contains(true)
}
#endif
