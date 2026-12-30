import Foundation

// Kotlin's Char.isWhitespace includes separator categories and Java whitespace controls.
extension String {
    var trimmed: String {
        let bounds = unicodeScalars.drop(while: isSpace).reversed().drop(while: isSpace)
        return String(String.UnicodeScalarView(bounds.reversed()))
    }

    var isMagicDNSLabel: Bool {
        (1...63).contains(utf8.count) && first != "-" && last != "-" &&
            utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
}

private func isSpace(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .spaceSeparator, .lineSeparator, .paragraphSeparator: true
    default: (9...13).contains(scalar.value) || (28...31).contains(scalar.value)
    }
}

public struct ManualAddress: Sendable {
    public enum Failure: Error {
        case empty, invalidLabel, numericName, outsideMagicDNS, invalidIPv4, outsideTailnet, ipv6
    }

    public let name: String

    public init(_ entry: String) throws(Failure) {
        var name = entry.trimmed.lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        guard !name.isEmpty else { throw .empty }
        if name.filter({ $0 == ":" }).count >= 2 && name.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }) {
            throw .ipv6
        }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if labels.count > 1 && labels.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) {
            guard labels.count == 4 else { throw .invalidIPv4 }
            let octets = labels.compactMap(UInt8.init)
            guard octets.map(String.init) == labels else { throw .invalidIPv4 }
            guard octets[0] == 100, (64...127).contains(octets[1]) else { throw .outsideTailnet }
        } else {
            guard labels.allSatisfy(\.isMagicDNSLabel) else { throw .invalidLabel }
            guard !labels[0].allSatisfy(\.isNumber) else { throw .numericName }
            guard labels.count == 1 || name.hasSuffix(".ts.net") else { throw .outsideMagicDNS }
        }
        self.name = name
    }
}
