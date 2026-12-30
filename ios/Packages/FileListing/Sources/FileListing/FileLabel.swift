/// The original decoded text is also the accessibility label. Only the drawing changes.
public struct FileLabel: Equatable, Sendable {
    public let fullText: String

    init(_ bytes: [UInt8]) {
        fullText = String(decoding: bytes, as: UTF8.self)
    }

    public var oneLine: String {
        var result = ""
        for scalar in fullText.unicodeScalars {
            switch scalar.value {
            case 0..<32: result.unicodeScalars.append(Unicode.Scalar(0x2400 + scalar.value)!)
            case 127: result.append("␡")
            case 128...159, 0x2028, 0x2029: result.append("�")
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// The caller measures a whole line with its actual font, in the same units as width.
    public func shortened(to width: Int, measure: (String) -> Int) -> String {
        let text = oneLine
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
