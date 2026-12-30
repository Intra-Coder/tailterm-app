import Foundation

extension String.UTF8View {
    // The concrete overload keeps Sequence.elementsEqual's byte semantics while
    // avoiding iterator work when the two strings already have contiguous UTF-8.
    func elementsEqual(_ other: Self) -> Bool {
        guard count == other.count else { return false }
        let compared = withContiguousStorageIfAvailable { left in
            other.withContiguousStorageIfAvailable { right in
                guard let a = left.baseAddress, let b = right.baseAddress else { return left.isEmpty && right.isEmpty }
                return a == b || memcmp(a, b, left.count) == 0
            }
        }
        return (compared ?? nil) ?? elementsEqual(other, by: ==)
    }
}
