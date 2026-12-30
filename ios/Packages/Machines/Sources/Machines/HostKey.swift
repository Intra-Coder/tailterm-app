import Foundation
#if os(Linux)
internal import COpenSSL
#else
import CryptoKit
#endif

public struct HostKey: Hashable, Sendable {
    public let algorithm: String
    public let fingerprint: String
}

/// SSH wire format, not a signature or a textual OpenSSH line. The SSH adapter
/// remains responsible for cryptographic validation during key exchange.
public struct HostKeyBlob: Hashable, Sendable {
    public let bytes: [UInt8]
    public let display: HostKey
    public var algorithm: String { display.algorithm }

    public init?(_ bytes: [UInt8]) {
        var wire = bytes[...]
        guard let algorithm = wire.field().flatMap({ String(bytes: $0, encoding: .ascii) }) else { return nil }
        switch algorithm {
        case "ssh-ed25519":
            guard wire.field()?.count == 32 else { return nil }
        case "ssh-rsa":
            guard wire.positiveMPInt(), wire.positiveMPInt() else { return nil }
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            let curve = String(algorithm.dropFirst("ecdsa-sha2-".count))
            let size = curve == "nistp256" ? 65 : curve == "nistp384" ? 97 : 133
            guard wire.field()?.elementsEqual(curve.utf8) == true,
                  let point = wire.field(), point.first == 4, point.count == size else { return nil }
        default: return nil
        }
        guard wire.isEmpty else { return nil }
        #if os(Linux)
        var digest = [UInt8](repeating: 0, count: 32)
        guard SHA256(bytes, bytes.count, &digest) != nil else { return nil }
        #else
        let digest = SHA256.hash(data: Data(bytes))
        #endif
        let fingerprint = "SHA256:" + Data(digest).base64EncodedString().dropLast()
        self.bytes = bytes
        display = HostKey(algorithm: algorithm, fingerprint: fingerprint)
    }

    public init?(openSSH line: String) {
        let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard fields.count >= 2, !line.contains("\n"), !line.contains("\r"),
              let data = Data(base64Encoded: String(fields[1])) else { return nil }
        self.init(Array(data))
        guard fields[0] == algorithm else { return nil }
    }
}

private extension ArraySlice where Element == UInt8 {
    mutating func field() -> Self? {
        guard count >= 4 else { return nil }
        let length = prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        removeFirst(4)
        guard length <= count else { return nil }
        defer { removeFirst(length) }
        return prefix(length)
    }

    mutating func positiveMPInt() -> Bool {
        guard let bytes = field(), let first = bytes.first, first < 128 else { return false }
        return first != 0 || (bytes.dropFirst().first ?? 0) >= 128
    }
}
