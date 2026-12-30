import Foundation

/// The page where the owner approves a login. Its text is what the Machine sent, checked before
/// Foundation sees it and never corrected.
public struct ApprovalURL: Sendable, Hashable, Redacted {
    /// To show and select. Never log it.
    public let text: String

    /// Checked again on the way out. nil means: do not open it.
    public var url: URL? {
        guard Self.accepts(Array(text.utf8)), let url = URL(string: text), url.absoluteString == text,
              url.scheme == "https", url.host() == "login.tailscale.com", url.port == nil, url.user() == nil else { return nil }
        return url
    }

    init?(_ text: some Collection<UInt8>) {
        guard Self.accepts(Array(text)) else { return nil }
        self.text = String(decoding: text, as: UTF8.self)
        if url == nil { return nil }
    }

    /// The first address in a banner, without the punctuation of the sentence around it. The
    /// wording is not fixed, so only the address itself is matched.
    init?(banner: [UInt8]) {
        let scheme = Array("https://".utf8)
        for word in banner.split(whereSeparator: { [32, 9, 13, 10].contains($0) }) {
            guard let start = word.firstRange(of: scheme)?.lowerBound else { continue }
            var candidate = word[start...]
            while let last = candidate.last, #".,;:!?)]}>'""#.utf8.contains(last) { candidate.removeLast() }
            if let found = Self(candidate) {
                self = found
                return
            }
        }
        return nil
    }

    /// Exactly `https://login.tailscale.com/` and more path, in RFC 3986 characters.
    private static func accepts(_ text: [UInt8]) -> Bool {
        let prefix = Array("https://login.tailscale.com/".utf8)
        guard text.starts(with: prefix) else { return false }
        let rest = text.dropFirst(prefix.count)
        guard let first = rest.first, first != UInt8(ascii: "?"), first != UInt8(ascii: "#") else { return false }
        var inFragment = false
        var index = rest.startIndex
        while index < rest.endIndex {
            switch rest[index] {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), 48...57: break
            case let byte where "-._~!$&'()*+,;=:@/?".utf8.contains(byte): break
            case UInt8(ascii: "#") where !inFragment: inFragment = true
            case UInt8(ascii: "%"):
                let digits = rest[(index + 1)...].prefix(2)
                guard digits.count == 2, digits.allSatisfy({ Character(UnicodeScalar($0)).isHexDigit }) else { return false }
                index += 2
            default: return false
            }
            index += 1
        }
        return true
    }
}
