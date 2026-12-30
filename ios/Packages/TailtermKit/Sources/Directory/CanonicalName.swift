/// The only normalization of a Machine's name, whatever its origin: a status, a manual entry or a
/// Seed. Two texts name the same Machine only when their canonical texts are the same bytes.
public struct CanonicalName: Sendable, Hashable {
    /// The three never overlap: a full name has a dot, a short one has none, an address has four numbers.
    public enum Kind: Sendable { case short, full, address }
    public enum Failure: Error { case empty, invalidLabel, outsideMagicDNS, invalidIPv4, outsideTailnet, ipv6 }

    public let text: String
    public let kind: Kind

    /// What a person reads first. Never a key.
    public var label: String { kind == .full ? String(text.prefix { $0 != "." }) : text }

    /// ASCII only: another alphabet's letter is never folded into a valid name.
    public init(_ raw: String) throws(Failure) {
        var bytes = Array(raw.utf8)
        for index in bytes.indices where (65...90).contains(bytes[index]) { bytes[index] += 32 }
        if bytes.last == 46 { bytes.removeLast() }
        guard !bytes.isEmpty else { throw .empty }
        let text = String(decoding: bytes, as: UTF8.self)
        if text.filter({ $0 == ":" }).count >= 2 && text.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }) {
            throw .ipv6
        }
        let labels = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if labels.count > 1 && labels.allSatisfy(\.isDecimal) {
            guard labels.count == 4 else { throw .invalidIPv4 }
            let octets = labels.compactMap(UInt8.init)
            guard octets.map(String.init) == labels else { throw .invalidIPv4 }
            guard octets[0] == 100, (64...127).contains(octets[1]) else { throw .outsideTailnet }
            kind = .address
        } else {
            guard bytes.count <= 253, labels.allSatisfy(\.isDNSLabel) else { throw .invalidLabel }
            guard labels.count == 1 || text.hasSuffix(".ts.net") else { throw .outsideMagicDNS }
            kind = labels.count == 1 ? .short : .full
        }
        self.text = text
    }
}

extension String {
    var isDecimal: Bool { utf8.allSatisfy { (48...57).contains($0) } }

    /// Already lower case.
    public var isDNSLabel: Bool {
        (1...63).contains(utf8.count) && first != "-" && last != "-" &&
            utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
}
