import Foundation

/// Compute once per name. The original UTF-16 code units implement Kotlin's String.compareTo.
/// Distinct invalid UTF-8 byte sequences may decode to the very same string.
struct ListingKey: Comparable {
    let folder: Bool
    let primary: [Int]
    let exact: [UInt16]
    let bytes: [UInt8]

    init(_ row: FileRow) {
        folder = row.action == .openFolder
        primary = ListingOrder.shared.key(row.name.fullText)
        exact = Array(row.name.fullText.utf16)
        bytes = row.entry.name
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.folder != rhs.folder { return lhs.folder }
        if lhs.primary != rhs.primary { return lhs.primary.lexicographicallyPrecedes(rhs.primary) }
        if lhs.exact != rhs.exact { return lhs.exact.lexicographicallyPrecedes(rhs.exact) }
        return lhs.bytes.lexicographicallyPrecedes(rhs.bytes)
    }
}

/// Pinned primary weights, independent of the platform's ICU and Unicode versions.
private struct ListingOrder: Sendable {
    static let shared = ListingOrder()
    private let ranges: [(first: UInt32, weights: [Int])]
    private let contractions: [UInt32: [([UInt32], [Int])]]
    private let digits: [UInt32: Int]

    private init() {
        // The exporter emits unsigned LEB128, terminated by zero in each section.
        var data = Data(base64Encoded: primaryData, options: .ignoreUnknownCharacters)!.makeIterator()
        func read() -> Int {
            var value = 0
            var shift = 0
            while true {
                let byte = data.next()!
                value |= Int(byte & 127) << shift
                if byte < 128 { return value }
                shift += 7
            }
        }
        var previous = 0
        func weights() -> [Int] {
            (0..<read()).map { _ in
                let delta = read()
                previous += (delta >> 1) ^ -(delta & 1)
                return previous
            }
        }

        var values: [UInt32: Int] = [:]
        while case let zero = read(), zero != 0 {
            for digit in 0...9 { values[UInt32(zero + digit)] = digit }
        }
        digits = values

        var intervals: [(UInt32, [Int])] = []
        var first = -1
        while case let distance = read(), distance != 0 {
            first += distance
            intervals.append((UInt32(first), weights()))
        }
        ranges = intervals

        var groups: [UInt32: [([UInt32], [Int])]] = [:]
        while case let length = read(), length != 0 {
            let scalars = (0..<length).map { _ in UInt32(read()) }
            groups[scalars[0], default: []].append((scalars, weights()))
        }
        contractions = groups.mapValues { $0.sorted { $0.0.count > $1.0.count } }
    }

    func key(_ name: String) -> [Int] {
        let scalars = name.unicodeScalars.map(\.value)
        var key: [Int] = []
        key.reserveCapacity(scalars.count)
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if digits[scalar] != nil {
                // All decimal scripts share a weight. Compare significant length, then digits.
                // A zero has length zero. No integer conversion or 254-digit segmentation.
                key.append(numericWeight)
                let length = key.count
                key.append(0)
                while i < scalars.count, let digit = digits[scalars[i]] {
                    if digit != 0 || key.count > length + 1 { key.append(digit) }
                    i += 1
                }
                key[length] = key.count - length - 1
            } else if let match = contractions[scalar]?.first(where: { scalars[i...].starts(with: $0.0) }) {
                key.append(contentsOf: match.1)
                i += match.0.count
            } else {
                appendWeights(of: scalar, to: &key)
                i += 1
            }
        }
        return key
    }

    private func appendWeights(of scalar: UInt32, to key: inout [Int]) {
        var low = 0
        var high = ranges.count
        while low + 1 < high {
            let mid = (low + high) / 2
            if ranges[mid].first <= scalar { low = mid } else { high = mid }
        }
        let range = ranges[low]
        guard !range.weights.isEmpty else { return }
        key.append(contentsOf: range.weights)
        key[key.count - 1] += Int(scalar - range.first)
    }
}
