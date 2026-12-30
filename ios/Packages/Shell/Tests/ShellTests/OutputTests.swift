import Foundation
import Testing
@testable import Shell

let esc: [UInt8] = [27]
let osc = esc + [93]
let st = esc + [92]
let bell: [UInt8] = [7]
func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }
/// Sums of array literals take the compiler minutes.
func joined(_ parts: [UInt8]...) -> [UInt8] { Array(parts.joined()) }

struct Observed {
    var output: [UInt8] = []
    var copies: [String] = []
    var positions: [Int] = []
    var chunks: [[UInt8]] = []
}

// Alternate channels even in the middle of a scalar, an introducer or a terminator.
func observe(_ chunks: [[UInt8]]) async -> Observed {
    let session = TerminalSession()
    for (index, chunk) in chunks.enumerated() {
        for start in stride(from: 0, to: chunk.count, by: 4096) {
            let part = Array(chunk[start..<min(start + 4096, chunk.count)])
            let accepted = await session.offer(index.isMultiple(of: 2) ? .stdout(part) : .stderr(part))
            #expect(accepted)
        }
    }
    await session.end(.remoteExit(0))
    var result = Observed()
    reading: while let event = await session.next() {
        switch event {
        case .output(let data):
            result.output += data
            result.chunks.append(data)
        case .copy(let text, _):
            result.copies.append(text)
            result.positions.append(result.output.count)
        case .ended(let reason):
            #expect(reason == .remoteExit(0))
            break reading
        }
    }
    #expect(await session.takeWrite() == nil)
    return result
}

struct Vector {
    let input: [UInt8]
    let output: [UInt8]
    let copies: [String]
}

let starts: [[UInt8]] = [osc, [0x9d]]
let ends: [[UInt8]] = [bell, st, [0x9c]]
let states = ["", "\u{1b}[12;", "\u{1b}P1;", "\u{1b}Pzdata", "\u{1b}_data", "\u{1b}Xdata"]
let commands = ["0052;c;b2zDoQ==", "52;;?", "5522;type=read;dGV4dC9wbGFpbg==", "005522;type=write:id=w"]

/// The command that the introducer interrupts never leaves. A control that the emulator
/// runs at once does, and SUB always, although it does nothing there. A raw 9D in text is text:
/// the emulator prints it and all that follows, and there is no copy. Inside an APC it is payload,
/// and then 9C does not end anything.
func nested(_ state: String, _ control: String, _ start: [UInt8], _ command: String, _ end: [UInt8]) -> Vector {
    let runs: Bool = switch control {
    case "\u{1a}": true
    case "\r": state == "" || state == states[1]
    case "\u{18}": state == "" || state == states[1] || state == "\u{1b}_data"
    default: false
    }
    let inText = control == "\u{1a}" || (state == "" && !control.hasPrefix("\u{1b}")) || (state == "\u{1b}_data" && control == "\u{18}")
    let printed = start == [0x9d] && inText
    let payload = start == [0x9d] && state == "\u{1b}_data" && control.isEmpty
    return Vector(input: joined(bytes("A" + state + control), start, bytes(command), end, bytes("Z")),
                  output: joined(bytes("A" + (runs ? control : "")), printed ? joined(start, bytes(command), end) : [],
                                 payload && end == [0x9c] ? [] : bytes("Z")),
                  copies: command == commands[0] && !printed && !payload ? ["olá"] : [])
}

/// Text, and whole commands in 7 bits that are not guarded. Written apart from the filter,
/// so that CI, without SwiftTerm, checks the one property that everything depends on.
func isClean(_ output: [UInt8]) -> Bool {
    var rest = output[...]
    func take(_ range: ClosedRange<UInt8>) -> [UInt8] {
        let taken = Array(rest.prefix { range.contains($0) })
        rest = rest.dropFirst(taken.count)
        return taken
    }
    while let start = rest.firstIndex(of: 27) {
        rest = rest[(start + 1)...]
        guard let kind = rest.popFirst() else { return false }
        switch kind {
        case 91: // CSI
            _ = take(0x20...0x3f)
            guard let final = rest.popFirst(), (0x40...0x7e).contains(final) else { return false }
        case 93, 80: // OSC, DCS
            guard let end = rest.firstIndex(where: { $0 < 32 }) else { return false }
            let body = Array(rest[..<end])
            rest = rest[end...]
            guard rest.starts(with: st) || (kind == 93 && rest.first == 7) else { return false }
            rest = rest.dropFirst(rest.first == 7 ? 1 : 2)
            guard let text = String(validating: body, as: UTF8.self) else { return false }
            if kind == 80 {
                guard body.allSatisfy({ $0 < 0x7f }), text.contains(/^[0-9;]*[$+]q/) else { return false }
            } else {
                guard let number = Int(text.prefix { $0 != ";" }) else { return false }
                if [52, 1337, 5522, 7577].contains(number) { return false }
            }
        case 88, 94, 95: return false // SOS, PM, APC
        default:
            if (0x20...0x2f).contains(kind) {
                _ = take(0x20...0x2f)
                guard let final = rest.popFirst(), (0x30...0x7e).contains(final) else { return false }
            } else if !(0x30...0x7e).contains(kind) { return false }
        }
    }
    return true
}

func exercise(_ vector: Vector, cuts: [Int], index: Int) async {
    var previous = 0
    var parts: [[UInt8]] = []
    for cut in cuts + [vector.input.count] {
        parts.append(Array(vector.input[previous..<cut]))
        previous = cut
    }
    let result = await observe(parts)
    #expect(result.output == vector.output, "case \(index), cuts \(cuts)")
    #expect(result.copies == vector.copies, "case \(index), cuts \(cuts)")
    #if canImport(SwiftTerm)
    compareWithEmulator(parts, result, index: index, cuts: cuts)
    #endif
}

@Test func everyBoundary() async {
    var index = 0
    for state in states {
        for start in starts {
            for command in commands {
                for end in ends {
                    let vector = nested(state, "", start, command, end)
                    for cut in 0...vector.input.count {
                        await exercise(vector, cuts: [cut], index: index)
                    }
                    await exercise(vector, cuts: Array(vector.input.indices), index: index)
                    index += 1
                }
            }
        }
    }
}

@Test func seededCombinations() async {
    var seed: UInt64 = 0x52005522
    func pick<T>(_ items: [T]) -> T {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return items[Int(seed >> 32) % items.count]
    }
    for index in 0..<512 {
        let control = pick(["", "\r", "\u{18}", "\u{1a}", "\u{1b}[", "\u{1b}_"])
        let command = pick(commands + ["52;s;%%", "52;8;YQ==", "52;q;/w=="])
        let vector = nested(pick(states), control, pick(starts), command, pick(ends))
        await exercise(vector, cuts: vector.input.indices.filter { _ in pick([true, false]) }, index: index)
    }
}

@Test func splitUTF8AndOrdinaryOutput() async {
    let ordinary = bytes("aÝÜ🝜\u{1b}]2;ÝÜ\u{7}\u{1b}[m\u{1b}]4;c;YQ==\u{7}")
    #expect(await observe([bytes("\u{1b}]520;c;YQ==\u{7}")]).output.isEmpty) // The emulator has no such command.
    let input = [ordinary, osc, bytes("52;c;ÝÜ"), bell, ordinary, esc].flatMap { $0 }
    let vector = Vector(input: input, output: ordinary + ordinary, copies: [])
    for cut in input.indices { await exercise(vector, cuts: [cut], index: cut) }
    let result = await observe(bytes("Ý52;c;YQ==\u{7}").map { [$0] })
    #expect(result.output == bytes("Ý52;c;YQ==\u{7}"))
    #expect(result.copies.isEmpty)
}

@Test func validationAndCancellation() async {
    for invalid in ["?", "c;?", "x;YQ==", "8;YQ==", "c;!!!", "c;====", "c;/w==", "c;A", "c;YQ=\n="] {
        let vector = Vector(input: bytes("A\u{1b}]52;" + invalid + "\u{7}B"), output: [65, 66], copies: [])
        await exercise(vector, cuts: Array(vector.input.indices), index: 0)
    }
    for cancel: UInt8 in [24, 26] {
        let input = bytes("A\u{1b}]52;c;YQ==") + [cancel, 66]
        await exercise(Vector(input: input, output: [65, cancel, 66], copies: []), cuts: [], index: 1)
    }
    let good = await observe([bytes("L\u{1b}]52;cpsq01234567;YQ==\u{7}M\u{1b}]52;;\u{7}R")])
    #expect(good.output == bytes("LMR"))
    #expect(good.copies == ["a", ""])
    #expect(good.positions == [1, 2])
    let partial = await observe([bytes("ok\u{1b}]52;c;YQ==")])
    #expect(partial.output == bytes("ok"))
    #expect(partial.copies.isEmpty)
}

@Test func payloadLimitIncludesSelectorAndSeparator() async {
    // Both encodings are valid. A fifth byte in the selector crosses the limit.
    let encoded = String(repeating: "YWFh", count: 24_999)
    for selector in ["cps", "cpsq"] {
        let input = bytes("a\u{1b}]52;\(selector);\(encoded)\u{7}b")
        let copies = selector == "cps" ? [String(repeating: "a", count: 74_997)] : []
        await exercise(Vector(input: input, output: [97, 98], copies: copies), cuts: [7, 100_000], index: 0)
    }
}

@Test func ignoredControlsAndSplicedCommands() async {
    for prefix in ["\u{1b}\0]0\u{7f}5\02", "\u{1b}]5\u{1}2"] {
        let result = await observe([bytes("a" + prefix + ";c;YQ==\u{7}b")])
        // A control inside ESC runs at once. Inside an OSC it is ignored.
        #expect(result.output == bytes(prefix.hasPrefix("\u{1b}\0") ? "a\0b" : "ab"))
        #expect(result.copies.isEmpty)
    }
    for prefix in ["\u{1b}", "\u{1b}]5"] {
        let tail = prefix == "\u{1b}" ? "]52;c;YQ==" : "2;c;YQ=="
        let input = bytes(prefix + "\u{1b}]52;c;?\u{7}" + tail + "\u{7}")
        let result = await observe([input])
        #expect(result.copies.isEmpty)
        #expect(result.output == bytes(tail + "\u{7}"))
        #if canImport(SwiftTerm)
        compareWithEmulator([input], result, index: 0, cuts: [])
        #endif
    }
}

// SwiftTerm keeps ESC and DCS headers open across CAN, and reads C1 controls
// inside valid scalars while a DCS or a malformed CSI is open.
@Test func emulatorStatesThatOutliveTheText() async {
    let image = "0;0q#1;2;100;0;0#1!3~\u{1b}\\"
    let hidden = [
        "\u{1b}\u{18}]52;c;?\u{7}", "\u{1b}\u{18}]52;c;YQ==\u{7}",
        "\u{1b}Pzdata\u{dd}52;c;?\u{7}", "\u{1b}Pzdata\u{dd}52;c;YQ==\u{7}",
        "\u{1b}P1:\u{dd}52;c;YQ==\u{7}", "\u{1b}[1<\u{dd}52;c;YQ==\u{7}",
        "\u{1b}[1<\u{d0}z\u{dd}52;c;YQ==\u{7}",
        "\u{1b}P\u{18}" + image, "\u{1b}Pzdata\u{d0}" + image,
    ]
    for (index, text) in hidden.enumerated() {
        let input = bytes("A" + text + "B")
        for parts in [[input], input.map { [$0] }] {
            let result = await observe(parts)
            #expect(result.copies.isEmpty, "case \(index)")
            #expect(result.output.count < input.count, "case \(index)")
            #if canImport(SwiftTerm)
            // Cutting a scalar changes what the emulator itself accepts.
            let reached = compareWithEmulator(parts, result, index: index, cuts: [])
            #expect(reached > 0 || parts.count > 1, "case \(index) is not a real request")
            #endif
        }
    }
    // Nor may an open DCS header claim the text after a removed command.
    let spliced = bytes("\u{1b}P1;\u{1b}]52;;?\u{7}" + image)
    let result = await observe([spliced])
    #expect(result.output == bytes(image))
    #if canImport(SwiftTerm)
    compareWithEmulator([spliced], result, index: hidden.count, cuts: [])
    #endif
    // The 98 inside this scalar opens an SOS there, which a letter does not close.
    let nestedString = bytes("\u{1b}[1<\u{d8}z")
    #expect(await observe([nestedString + osc + bytes("52;;?") + bell + [66]]).output == [66])
    // The same scalars are ordinary text everywhere else.
    let text = bytes("\u{dd}52;c;?\u{7}\u{1b}[1m\u{201d}52;c;?\u{7}\u{1b}]2;\u{dd}52;c;?\u{7}\u{d0}0q")
    #expect(await observe(text.map { [$0] }).output == text)
}

@Test func seededControlSoup() async {
    var seed: UInt64 = 0x52005522
    func random(_ bound: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int(seed >> 33) % bound
    }
    let neutral: [[UInt8]] = ["\u{1b}", "\u{1b}", "]", "P", "[", "_", "X", "\\", "1", "5", ";", ":", "<", " ", "z",
                              "\0", "\u{7}", "\u{18}", "\u{1a}", "\u{7f}", "\u{e9}", "\u{dd}", "\u{d0}", "\u{dc}", "\u{201d}"]
        .map { bytes($0) } + [[0x84], [0x90], [0x98], [0x9b], [0x9c], [0x9d], [0x9d], [0x9f], [0xc3]]
    // Every way into a string, then a request. Noise between them is optional.
    let openers: [[UInt8]] = ["\u{1b}]", "\u{1b}", "\u{1b}P", "\u{1b}Pz\u{dd}", "\u{1b}P\u{d0}", "\u{1b}[1<\u{dd}", "\u{dd}"]
        .map { bytes($0) } + [[0x9d], [0x90]]
    let guarded = ["52;c;?", "52;c;YQ==", "]0052;c;?", "]52;c;YQ==", "5522;type=read;dGV4dC9wbGFpbg==", "2;c;?",
                   "0;0q#1;2;100;0;0#1!3~"].map { bytes($0) }
    var reached = 0
    for index in 0..<4500 {
        let plain = index.isMultiple(of: 3)
        var input: [UInt8] = []
        func noise(_ limit: Int) { for _ in 0..<random(limit) { input += neutral[random(neutral.count)] } }
        if plain { noise(16) }
        for _ in 0..<(plain ? 0 : 1 + random(2)) {
            noise(4)
            input += openers[random(openers.count)]
            noise(3)
            input += guarded[random(guarded.count)] + ends[random(ends.count)]
        }
        var parts: [[UInt8]] = [[]]
        let cutting = index.isMultiple(of: 2)
        for byte in input {
            if cutting && random(4) == 0 { parts.append([]) }
            parts[parts.count - 1].append(byte)
        }
        let result = await observe(parts)
        #expect(isClean(result.output), "case \(index)")
        #if canImport(SwiftTerm)
        reached += compareWithEmulator(parts, result, index: index, cuts: [], repliesAllowed: true)
        #endif
    }
    #if canImport(SwiftTerm)
    #expect(reached > 100, "the generator no longer reaches the emulator's own requests")
    #endif
}

@Test func oversizedCommandNumber() async {
    let zeros = String(repeating: "0", count: 120_000)
    let title = bytes("a\u{1b}]" + zeros + "2;title\u{7}b")
    // Over the limit for a held command, and for the emulator too.
    #expect(await observe([title]).output == bytes("ab"))
    let copy = await observe([bytes("a\u{1b}]" + zeros + "52;c;?\u{7}b")])
    #expect(copy.output == bytes("ab") && copy.copies.isEmpty)
}
