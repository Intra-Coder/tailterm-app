/// `fullText` is the original decoded text. Only the drawing uses `oneLine`.
public struct FileLabel: Equatable, Sendable {
    public let fullText: String

    public init(_ bytes: [UInt8]) {
        fullText = String(decoding: bytes, as: UTF8.self)
    }

    /// Controls, line separators and characters with no drawing of their own, such as the ones that
    /// reverse the text or have no width, appear as symbols or as ‹U+202E›. The bytes never change.
    /// A name that spells such a mark itself shows its first character as ‹U+2039›, and a spelled symbol as its code.
    public var oneLine: String {
        var result = ""
        let scalars = Array(fullText.unicodeScalars)
        var flagEnd = 0
        for (index, scalar) in scalars.enumerated() {
            let next = index + 1 < scalars.count ? scalars[index + 1] : nil
            let last = index > 0 ? scalars[index - 1] : nil
            if scalar.value == 0x1F3F4 { flagEnd = index + Self.flagTags(scalars[(index + 1)...]) }
            switch scalar.value {
            // The symbols used here for controls, spelled by the name itself.
            case 0x2400...0x2421: result += Self.mark(scalar)
            case 0..<32: result.unicodeScalars.append(Unicode.Scalar(0x2400 + scalar.value)!)
            case 127: result.append("␡")
            case 128...159, 0x2028, 0x2029: result.append("�")
            case 0x2039 where scalars[(index + 1)...].starts(with: "U+".unicodeScalars): result += Self.mark(scalar)
            // These belong to the drawing of an emoji, and only there.
            case 0x200D where next?.isPictograph == true &&
                (last?.isPictograph == true || last?.value == 0xFE0F && index > 1 && scalars[index - 2].isPictograph),
                 0xFE0E where last?.takesStyle == true, 0xFE0F where last?.takesStyle == true || next?.value == 0x20E3 && last?.takesKeycap == true,
                 0xE0020...0xE007F where index <= flagEnd:
                result.unicodeScalars.append(scalar)
            case _ where scalar.properties.isDefaultIgnorableCodePoint: result += Self.mark(scalar)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func mark(_ scalar: Unicode.Scalar) -> String {
        let code = String(scalar.value, radix: 16, uppercase: true)
        return "‹U+" + String(repeating: "0", count: max(0, 4 - code.count)) + code + "›"
    }

    /// How many tags after the black flag draw England, Scotland or Wales. No others have a drawing.
    private static func flagTags(_ rest: ArraySlice<Unicode.Scalar>) -> Int {
        for region in ["gbeng", "gbsct", "gbwls"] {
            let tags = region.unicodeScalars.map { $0.value + 0xE0000 } + [0xE007F]
            if rest.prefix(tags.count).map(\.value) == tags { return tags.count }
        }
        return 0
    }

    /// The caller measures a whole line with its actual font, in the same units as width.
    public func shortened(to width: Int, measure: (String) -> Int) -> String {
        Self.shorten(oneLine, to: width, measure: measure)
    }

    /// The lines of an already visible text. SwiftUI and UILabel both hyphenate a word
    /// that does not fit at the largest sizes, and a hyphen that is not in the name reads as part of it. A word wider
    /// than the line breaks after a separator, or anywhere. With a limit, the last line is shortened.
    public static func wrap(_ text: String, to width: Int, lines limit: Int = 0, measure: (String) -> Int) -> [String] {
        var result: [String] = []
        let paragraphs = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, paragraph) in paragraphs.enumerated() {
            var rest = paragraph
            while true {
                if limit > 0, result.count == limit - 1 {
                    let all = ([rest] + paragraphs[(index + 1)...]).joined(separator: " ")
                    return result + [shorten(all, to: width, measure: measure)]
                }
                if measure(String(rest)) <= width { break }
                let cut = lineEnd(rest, width: width, measure: measure)
                // A break stands for one space. Any others open the next line, where they can be seen.
                let line = rest[..<cut].reversed().drop { $0 == " " }.reversed()
                if line.isEmpty {
                    result.append(String(rest[..<cut]))
                    rest = rest[cut...]
                } else {
                    result.append(String(line))
                    rest = rest.dropFirst(line.count)
                    if rest.first == " " { rest = rest.dropFirst() }
                }
                if rest.isEmpty { break }
            }
            if !rest.isEmpty || paragraph.isEmpty { result.append(String(rest)) }
        }
        return result
    }

    private static func lineEnd(_ text: Substring, width: Int, measure: (String) -> Int) -> String.Index {
        let cuts = Array(text.indices.dropFirst())
        guard !cuts.isEmpty else { return text.endIndex }
        var low = 0, high = cuts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if measure(String(text[..<cuts[mid]])) <= width { low = mid } else { high = mid - 1 }
        }
        let fit = cuts[low]
        if text[fit] == " " { return fit }
        let space = text[..<fit].lastIndex(of: " ")
        let word = space.map(text.index(after:)) ?? text.startIndex
        let end = text[word...].firstIndex(of: " ") ?? text.endIndex
        if space != nil, measure(String(text[word..<end])) <= width { return word }
        // This word has to break somewhere, so it may as well fill the line.
        if let separator = text[word..<fit].lastIndex(where: { "/-_.".contains($0) }), separator > word {
            return text.index(after: separator)
        }
        return fit
    }

    private static func shorten(_ text: String, to width: Int, measure: (String) -> Int) -> String {
        if measure(text) <= width { return text }
        if measure("…") > width { return "…" }
        let cuts = Array(text.indices) + [text.endIndex]

        func longest(_ limit: Int, fits: (Int) -> Bool) -> Int {
            var low = 0
            var high = limit
            while low < high {
                let mid = (low + high + 1) / 2
                if fits(mid) { low = mid } else { high = mid - 1 }
            }
            return low
        }

        if let dot = text.extensionDot, let limit = cuts.firstIndex(of: dot) {
            let tail = "…" + text[dot...]
            if measure(String(tail)) <= width {
                let n = longest(limit) { measure(String(text[..<cuts[$0]] + tail)) <= width }
                return String(text[..<cuts[n]] + tail)
            }
        }
        let last = cuts.count - 1
        let n = longest(last) { measure(String(text[..<cuts[$0]]) + "…") <= width / 2 }
        let head = String(text[..<cuts[n]]) + "…"
        let m = longest(last - n) { measure(head + text[cuts[last - $0]...]) <= width }
        return head + text[cuts[last - m]...]
    }
}

extension String {
    var extensionDot: Index? {
        guard let dot = lastIndex(of: "."), dot != startIndex, index(after: dot) != endIndex else { return nil }
        return dot
    }
}

private extension Unicode.Scalar {
    /// Digits and the symbols of Latin-1 are also emoji for Unicode.
    var isPictograph: Bool { value > 0xFF && properties.isEmoji }
    /// ©️ and ®️ also choose between text and drawing.
    var takesKeycap: Bool { (48...57).contains(value) || value == 35 || value == 42 }
    var takesStyle: Bool { isPictograph || value == 0xA9 || value == 0xAE }
}
