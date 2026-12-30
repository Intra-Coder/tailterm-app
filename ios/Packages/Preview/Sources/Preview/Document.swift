import FileListing

/// Source positions use the editor's UTF-16 offsets.
public struct PreviewDocument: Sendable, Identifiable {
    public enum Result: Sendable {
        case ready(PreviewDocument), empty, overLimit

        public var document: PreviewDocument? {
            if case .ready(let document) = self { document } else { nil }
        }
    }

    public enum Alert: String, Sendable, CaseIterable {
        case note, tip, important, warning, caution
    }

    public enum Alignment: Sendable { case natural, left, center, right }
    public enum Kind: Sendable, Equatable {
        case heading(Int), paragraph, quote, rule, alert(Alert), code
        case orderedList(start: Int), unorderedList, item(Bool?)
        case table(columns: Int), header, body, row, cell(Alignment)
    }

    public struct Code: Sendable {
        public let language: String?
        private let text: Substring
        public let lines: [Substring]

        let starts: [Int32]

        /// `breaks` are the UTF-8 ranges that end each line of `text`. Splitting by
        /// Character would join a CR to the LF of the blank line after it.
        init(language: String?, text: String, breaks: [Range<Int>], starts: ArraySlice<Int32>) {
            func index(_ offset: Int) -> String.Index { text.utf8.index(text.startIndex, offsetBy: offset) }
            var start = text.startIndex
            var lines: [Substring] = []
            lines.reserveCapacity(max(1, breaks.count))
            for line in breaks {
                lines.append(text[start..<index(line.lowerBound)])
                start = index(line.upperBound)
            }
            self.language = language
            self.text = text[..<index(breaks.last?.lowerBound ?? 0)]
            self.lines = lines.isEmpty ? [""] : lines
            self.starts = Array(starts.prefix(self.lines.count))
        }

        public func copy() -> String { String(text) }
    }

    public struct Style: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let emphasis = Style(rawValue: 1)
        public static let strong = Style(rawValue: 2)
        public static let strike = Style(rawValue: 4)
        public static let code = Style(rawValue: 8)
    }

    public struct Run: Sendable {
        public let text: String
        public let style: Style
        public let link: PreviewLink
        public let image: PreviewImage?

        public func replacingText(with text: String) -> Self {
            Self(text: text, style: style, link: link, image: image)
        }
    }

    public struct Block: Sendable {
        public let kind: Kind
        public internal(set) var source: Range<Int>
        public internal(set) var runs: [Run] = []
        public internal(set) var children: [Block] = []
        public internal(set) var code: Code?
        public var plainText: String {
            if case .item = kind, runs.isEmpty {
                return children.filter { $0.kind == .paragraph }.map(\.plainText).joined(separator: "\n")
            }
            return runs.map(\.text).joined()
        }
    }

    public let blocks: [Block]
    public let images: [PreviewImage]
    public var id: ObjectIdentifier { ObjectIdentifier(revision) }
    let revision: Revision

    /// Zero-based indices through blocks and children, stopping at a table row.
    /// Code lines exclude the fences. Paths belong to one revision only.
    public struct Anchor: Hashable, Sendable {
        public let path: [Int]
        public let codeLine: Int?

        public init(path: [Int], codeLine: Int? = nil) {
            self.path = path
            self.codeLine = codeLine
        }
    }

    public func block(at offset: Int) -> Int? {
        blocks.floorIndex(at: offset) { $0.source.lowerBound }
    }

    public func anchor(at offset: Int) -> Anchor? {
        guard let first = block(at: offset) else { return nil }
        var path = [first]
        var block = blocks[first]
        while block.kind != .row,
              let index = block.children.floorIndex(at: offset, start: { $0.source.lowerBound }),
              block.children[index].source.lowerBound <= offset {
            path.append(index)
            block = block.children[index]
        }
        let line = block.code?.starts.floorIndex(at: offset, start: Int.init)
        return Anchor(path: path, codeLine: line)
    }

    /// Apply one editor replacement to a saved UTF-16 position, then locate it
    /// in this new document. Positions inside a deletion stay at its start.
    public func anchor(at previous: Int, afterReplacing range: Range<Int>, with text: String) -> Anchor? {
        guard previous >= 0, range.lowerBound >= 0 else { return nil }
        if previous < range.lowerBound { return anchor(at: previous) }
        if previous < range.upperBound { return anchor(at: range.lowerBound) }
        let (offset, overflow) = (previous - range.count).addingReportingOverflow(text.utf16.count)
        return overflow ? nil : anchor(at: offset)
    }

    public func position(of anchor: Anchor) -> Int? {
        var siblings = blocks
        var selected: Block?
        for index in anchor.path {
            guard siblings.indices.contains(index) else { return nil }
            selected = siblings[index]
            siblings = siblings[index].children
        }
        guard let line = anchor.codeLine else { return selected?.source.lowerBound }
        guard let starts = selected?.code?.starts, starts.indices.contains(line) else { return nil }
        return Int(starts[line])
    }

    public func position(of block: Int) -> Int? {
        blocks.indices.contains(block) ? blocks[block].source.lowerBound : nil
    }
}

// Identity, including when a later edit restores the exact same source.
final class Revision: Sendable {}

extension Array {
    func floorIndex(at offset: Int, start: (Element) -> Int) -> Int? {
        guard !isEmpty else { return nil }
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if start(self[mid]) <= offset { lo = mid + 1 } else { hi = mid }
        }
        return Swift.max(0, lo - 1)
    }
}
