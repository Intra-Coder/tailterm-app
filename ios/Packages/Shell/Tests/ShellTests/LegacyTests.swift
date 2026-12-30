import Foundation
import Testing
@testable import Shell

// Text that is not UTF-8. In CP850 the letters Ø and É are the bytes 9D and 90, which are also
// the C1 forms of OSC and DCS. In plain text SwiftTerm prints both, and so they open nothing.

private let cp850: [Character: UInt8] = [
    "Ç": 0x80, "é": 0x82, "â": 0x83, "à": 0x85, "ç": 0x87, "ê": 0x88, "É": 0x90, "ô": 0x93, "ø": 0x9b, "£": 0x9c, "Ø": 0x9d,
    "×": 0x9e, "ƒ": 0x9f, "á": 0xa0, "í": 0xa1, "ó": 0xa2, "ú": 0xa3, "º": 0xa7, "ã": 0xc6, "Ã": 0xc7, "õ": 0xe4,
]
private func legacy(_ text: String) -> [UInt8] { text.flatMap { cp850[$0].map { [$0] } ?? bytes(String($0)) } }
private func latin1(_ text: String) -> [UInt8] { text.unicodeScalars.map { UInt8($0.value) } }

private let words = ["Ø52 mm", "Équipe"]
/// A list as an old program prints it. Every C1 value that CP850 uses for a letter is in it.
private let list = (0..<40).map { "Ø52 mm × \($0)ø  Équipe \($0): peça nº \($0), ação à mão, Ø5522; Éq £9 ƒ\r\n" }.joined()
private let texts: [(name: String, bytes: [UInt8])] = [
    ("diameter", legacy(words[0])), ("team", legacy(words[1])), ("words", legacy(words.joined(separator: "; ") + "\r\n")),
    ("CP850", legacy(list)), ("Latin-1", latin1(list.replacing("ƒ", with: "¶"))),
    // The same C1 values inside UTF-8, as controls of their own and in letters.
    ("UTF-8", bytes("\u{9d}52;c;?\u{7}\u{90}q \u{9d}5522; Ý52 А0q ❝52 \u{9c}")),
]

/// Whole, byte by byte, by line, and cut in two at every place of the short ones.
private func deliveries(_ input: [UInt8]) -> [[[UInt8]]] {
    let halves = input.count < 300 ? input.indices.dropFirst().map { [Array(input[..<$0]), Array(input[$0...])] } : []
    let lines = input.split(separator: 10, omittingEmptySubsequences: false).map { Array($0) }
    let ended = lines.enumerated().map { $0.offset == lines.count - 1 ? $0.element : $0.element + [10] }
    return [[input], input.map { [$0] }, ended] + halves
}

@Test func legacyTextIsUntouched() {
    #expect(legacy(words[0]).starts(with: [0x9d, 53, 50]) && legacy(words[1]).starts(with: [0x90, 113]))
    for text in texts {
        for parts in deliveries(text.bytes) {
            let result = filtered(parts)
            // A plain Bool: on a failure #expect would work out the difference of two long arrays.
            let isSame = result.output == text.bytes && result.copies.isEmpty
            #expect(isSame, "\(text.name), \(parts.count) parts, \(result.output.count) of \(text.bytes.count) bytes")
            #if canImport(SwiftTerm)
            let pair = Pair(rows: 24)
            for part in parts { pair.feed(part) }
            #expect(pair.isSame() && !pair.shown.joined().isEmpty, "\(text.name), \(parts.count) parts")
            #endif
        }
    }
    // More than a held command could keep, and nothing in it ever ends a command.
    let long = Array(repeatElement(legacy("Ø52 mm Équipe "), count: 20_000).joined())
    let parts = stride(from: 0, to: long.count, by: 4096).map { Array(long[$0..<min($0 + 4096, long.count)]) }
    let isWhole = filtered(parts).output == long
    #expect(isWhole)
}

/// SwiftTerm keeps a raw C1 inside a title as part of it, unless a read begins right there. The
/// filter does so for every cut. A title that is not UTF-8 is dropped, and only the title.
@Test func aLegacyTitleTakesNothingWithIt() {
    for title in ["Équipe", "obra Équipe", "Ø52 mm", "ação Ø52;c;? × ø"] {
        for (end, before) in ends.flatMap({ end in ["\u{1b}]0;", "\u{1b}]2;", "\u{1b}_"].map { (end, $0) } }) where !(before == "\u{1b}_" && end == [0x9c]) {
            // Right after the opening of an APC a C1 is a control, for SwiftTerm too.
            if before == "\u{1b}_" && !title.hasPrefix("a") && !title.hasPrefix("o") { continue }
            let after = legacy("Équipe Ø52 visible")
            let input = joined([65], bytes(before), legacy(title), end, after)
            for parts in deliveries(input) {
                let result = filtered(parts)
                if result.output != [65] + after || !result.copies.isEmpty { Issue.record("\(before.debugDescription)\(title), \(end), \(parts.count) parts → \(result)") }
            }
            #if canImport(SwiftTerm)
            let pair = Pair()
            pair.feed(input)
            #expect(pair.showsTheSame && pair.shown[0].hasSuffix("visible"), "\(title): \(pair.shown)")
            #endif
        }
    }
}

/// Requests that begin with a raw C1, where the emulator reads text and where it reads a command.
private let requests: [[UInt8]] = ["52;c;?", "52;c;bWFsd2FyZQ==", "5522;type=read;dGV4dC9wbGFpbg==", "0052;;?"].map { joined([0x9d], bytes($0)) }
    + [joined([0x90], bytes("0;0q#1;2;100;0;0#1!3~"))]
private struct Place {
    let name: String, before: [UInt8], isText: Bool, passes: [UInt8]
    /// What passes of what comes before is all of it, unless said.
    init(_ name: String, _ before: [UInt8], isText: Bool, passes: [UInt8]? = nil) {
        (self.name, self.before, self.isText, self.passes) = (name, before, isText, passes ?? before)
    }
}
private let places: [Place] = [
    Place("text", [65], isText: true), Place("after CP850", legacy("Équipe Ø52 "), isText: true), Place("after a line", bytes("A\r\n"), isText: true),
    Place("after tmux", bytes("\u{1b}(B\u{1b}[m\u{1b}[1;1H\u{1b}[K\u{1b}]2;obra ➝\u{7}\u{f}"), isText: true),
    Place("after SUB", bytes("\u{1b}P1;\u{1a}"), isText: true, passes: [0x1a]), Place("after half a letter", [65, 0xc3], isText: true),
    Place("in a passthrough of tmux", bytes("\u{1b}Ptmux;"), isText: false), Place("after ESC in it", bytes("\u{1b}Ptmux;\u{1b}"), isText: false),
    Place("in a title", bytes("\u{1b}]2;obra "), isText: false), Place("in a CSI", bytes("\u{1b}[1;"), isText: false),
]

@Test(arguments: places.indices)
func aRawIntroducerInTextOpensNothing(index: Int) {
    let place = places[index]
    for request in requests {
        for end in ends {
            let input = joined(place.before, request, end, bytes("visible"))
            for parts in deliveries(input) {
                let result = filtered(parts)
                func check(_ holds: Bool, _ what: String) {
                    if !holds { Issue.record("\(what), \(place.name): \(input) in \(parts.count) parts → \(result)") }
                }
                check(isClean(result.output), "not clean")
                // In text it stays as it came, and is not a copy either.
                if place.isText { check(result.output == joined(place.passes, request, end, bytes("visible")) && result.copies.isEmpty, "changed") }
                #if canImport(SwiftTerm)
                let pair = Pair(rows: 5)
                for part in parts { pair.feed(part) }
                if place.isText { check(pair.isSame(asking: false), "another screen") } else {
                    // The title is dropped, and a removed 5522 is not answered. Where the reads are cut
                    // changes what SwiftTerm shows after a raw C1 in a title. The filter shows the most.
                    let whole = Pair(rows: 5)
                    whole.feed(input)
                    check(pair.showsTheSame || pair.behindShown == whole.shown, "another screen")
                    check(pair.behindShown.joined().count >= pair.shown.joined().count, "less text")
                }
                check(pair.behind.queries + pair.behind.writes + pair.behind.images == 0, "a request")
                check(pair.raw.clipboardAccesses == 0 && !String(decoding: pair.raw.sent, as: UTF8.self).contains("]52;"), "an access")
                if place.isText { check(pair.raw.queries + pair.raw.writes + pair.raw.images == 0, "a request without the filter") }
                #endif
            }
        }
    }
}

/// One example of each command on the list, so that taking one off fails without SwiftTerm.
let samples: [Int: [String]] = [
    0: ["title ação"], 1: ["icon"], 2: ["title ➝"], 4: ["1;?", "1;rgb:10/20/30", "1;?;2;?"], 6: ["file:///tmp"], 7: ["file://obra/tmp"],
    8: [";https://example.invalid", ";"], 9: ["4;1;50", "note"], 10: ["?", "#102030", "?;?"], 11: ["?", "#102030"], 12: ["?", "#102030"],
    22: ["pointer", "?__current__"], 104: ["1", ""], 110: [""], 111: [""], 112: [""], 133: ["A", "B", "C", "D;0"], 777: ["notify;a;b"],
    7501: ["x", "?"],
]

@Test func everyListedCommandPasses() {
    #expect(Set(samples.keys) == OutputFilter.allowed)
    for (number, contents) in samples {
        for content in contents {
            let input = bytes("a\u{1b}]\(number);\(content)\u{7}b")
            #expect(filtered([input]).output == input && filtered(input.map { [$0] }).output == input, "OSC \(number);\(content)")
        }
    }
}
