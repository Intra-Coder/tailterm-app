import Foundation

struct EditorInputChange: Sendable {
    let range: NSRange
    let text: String

    init?(editedRange: NSRange, delta: Int, storage: NSString) {
        let oldLength = editedRange.length - delta
        guard oldLength >= 0, editedRange.location <= storage.length,
              editedRange.length <= storage.length - editedRange.location else { return nil }
        range = NSRange(location: editedRange.location, length: oldLength)
        text = storage.substring(with: editedRange)
    }

    init(range: NSRange, text: String) {
        self.range = range
        self.text = text
    }

    /// Text already in the editor's format must survive the package's one
    /// normalization pass. An extra CR before LF escapes a literal CR.
    func packageText(alreadyNormalized: Bool) -> String {
        guard alreadyNormalized, text.utf8.contains(13) else { return text }
        return text.replacingOccurrences(of: "\n", with: "\r\n", options: .literal)
    }

    /// The actor and the view normally share the same Swift string storage.
    /// Use byte equality when a freshly read or recovered string has another allocation.
    static func sameText(_ first: String, _ second: String) -> Bool {
        guard first.utf8.count == second.utf8.count else { return false }
        let same = first.utf8.withContiguousStorageIfAvailable { left in
            second.utf8.withContiguousStorageIfAvailable { right in
                left.baseAddress == right.baseAddress || left.elementsEqual(right)
            }
        }
        return (same ?? nil) ?? first.utf8.elementsEqual(second.utf8)
    }

    /// TextKit can deliver a compound edit without a single edited range.
    static func difference(from old: String, to new: String) -> (range: Range<Int>, text: String)? {
        let left = old.unicodeScalars
        let right = new.unicodeScalars
        var a = left.startIndex
        var b = right.startIndex
        var start = 0
        while a < left.endIndex, b < right.endIndex, left[a] == right[b] {
            start += left[a].value > 0xFFFF ? 2 : 1
            left.formIndex(after: &a)
            right.formIndex(after: &b)
        }
        if a == left.endIndex, b == right.endIndex { return nil }
        var x = left.endIndex
        var y = right.endIndex
        var end = old.utf16.count
        while x > a, y > b {
            let previous = left.index(before: x)
            let other = right.index(before: y)
            guard left[previous] == right[other] else { break }
            x = previous
            y = other
            end -= left[x].value > 0xFFFF ? 2 : 1
        }
        return (start..<end, String(right[b..<y]))
    }
}
