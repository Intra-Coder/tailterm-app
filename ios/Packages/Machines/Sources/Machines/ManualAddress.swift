import Directory
import Foundation

// Kotlin's Char.isWhitespace includes separator categories and Java whitespace controls.
extension String {
    var trimmed: String {
        let bounds = unicodeScalars.drop(while: isSpace).reversed().drop(while: isSpace)
        return String(String.UnicodeScalarView(bounds.reversed()))
    }
}

private func isSpace(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .spaceSeparator, .lineSeparator, .paragraphSeparator: true
    default: (9...13).contains(scalar.value) || (28...31).contains(scalar.value)
    }
}

/// What a person typed. The canonical form is the same as everywhere else. Only the refusal of
/// a short name made of digits belongs to typing. The whole name of that Machine is accepted.
public struct ManualAddress: Sendable {
    public enum Failure: Error {
        case empty, invalidLabel, numericName, outsideMagicDNS, invalidIPv4, outsideTailnet, ipv6
    }

    public let name: String

    public init(_ entry: String) throws(Failure) {
        let name: CanonicalName
        do { name = try CanonicalName(entry.trimmed) } catch {
            switch error {
            case .empty: throw .empty
            case .invalidLabel: throw .invalidLabel
            case .outsideMagicDNS: throw .outsideMagicDNS
            case .invalidIPv4: throw .invalidIPv4
            case .outsideTailnet: throw .outsideTailnet
            case .ipv6: throw .ipv6
            }
        }
        guard name.kind != .short || !name.text.utf8.allSatisfy({ (48...57).contains($0) }) else { throw .numericName }
        self.name = name.text
    }
}
