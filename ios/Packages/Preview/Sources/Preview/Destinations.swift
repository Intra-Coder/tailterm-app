import FileListing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum PreviewLink: Sendable {
    case none, inactive(visible: String), review(Target)

    public struct Target: Sendable {
        let address: String
        let revision: Revision
        let site: String?
        let asciiSite: String?
    }

    public func hasSameTarget(as other: PreviewLink) -> Bool {
        guard case .review(let first) = self, case .review(let second) = other else { return false }
        return first.revision === second.revision && first.address.utf8.elementsEqual(second.address.utf8)
    }

    init(_ address: String, revision: Revision) {
        guard address.unicodeScalars.count <= 8192, hasScheme(address) else {
            self = .inactive(visible: LinkReview.visible(address))
            return
        }
        let scheme = String(address.unicodeScalars.prefix { $0 != ":" }).lowercased()
        guard scheme == "http" || scheme == "https" else {
            self = .review(Target(address: address, revision: revision, site: nil, asciiSite: nil))
            return
        }
        guard let host = Self.webHost(address) else {
            self = .inactive(visible: LinkReview.visible(address))
            return
        }
        self = .review(Target(address: address, revision: revision, site: host.name, asciiSite: host.ascii))
    }

    private static func webHost(_ address: String) -> (name: String, ascii: String?)? {
        let suffix = address.unicodeScalars.drop { $0 != ":" }.dropFirst()
        guard suffix.starts(with: ["/", "/"]) else { return nil }
        let authority = suffix.dropFirst(2).prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        // Reject ambiguous authority boundaries before Foundation can normalize them.
        let parts = authority.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count <= 2, let server = parts.last, !server.isEmpty,
              !server.contains("%"), !authority.contains("\\"),
              !authority.contains(where: {
                  $0.properties.isWhitespace || $0.properties.isDefaultIgnorableCodePoint ||
                  $0.properties.generalCategory == .control
              }),
              let components = URLComponents(string: address),
              let host = components.host, !host.isEmpty,
              let ascii = components.url?.host, !ascii.isEmpty,
              components.port.map({ (0...65535).contains($0) }) ?? true else { return nil }
        // URL.host can omit IPv6 brackets and accept bracketed non-addresses.
        if server.first == "[" {
            guard let end = server.firstIndex(of: "]") else { return nil }
            let literal = String(server[..<end].dropFirst())
            var bytes = in6_addr()
            guard inet_pton(AF_INET6, literal, &bytes) == 1,
                  server.last == "]" || components.port != nil else { return nil }
            return ("[\(literal)]", nil)
        }
        let dns = ascii.hasSuffix(".") ? ascii.dropLast() : ascii[...]
        // An empty port is refused too: a colon must come with a number.
        guard !server.contains(":") || components.port != nil,
              dns.utf8.count <= 253, dns.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0.utf8.count <= 63 && !$0.hasPrefix("-") && !$0.hasSuffix("-") &&
                  $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
              }) else { return nil }
        return (host, ascii == host ? nil : ascii)
    }
}

/// Constructed only by an explicit tap. No URL handler, data detector or opener.
public struct LinkReview: Sendable, Identifiable {
    public let id = UUID()
    public let exact: String
    public let visible: String
    public let site: String?
    public let asciiSite: String?

    init(_ target: PreviewLink.Target) {
        exact = target.address
        visible = Self.visible(exact)
        site = target.site.map(Self.visible)
        asciiSite = target.asciiSite.map(Self.visible)
    }

    fileprivate static func visible(_ value: String) -> String {
        var result = ""
        for scalar in value.unicodeScalars {
            let properties = scalar.properties
            if scalar != " " && (properties.isWhitespace || properties.isDefaultIgnorableCodePoint ||
                properties.generalCategory == .control || properties.generalCategory == .format) {
                // String(format:) is too slow for an address full of controls.
                let hex = String(scalar.value, radix: 16, uppercase: true)
                result += "⟦U+" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex + "⟧"
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

private func hasScheme(_ text: String) -> Bool {
    func letter(_ c: UInt8) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
    guard let first = text.utf8.first, letter(first) else { return false }
    for byte in text.utf8.dropFirst() {
        if byte == 58 { return true }
        if !letter(byte) && !(48...57).contains(byte) && byte != 43 && byte != 45 && byte != 46 { return false }
    }
    return false
}

public struct PreviewImage: Sendable {
    public let alt: String?
    public let link: PreviewLink
    public let path: RemotePath?
    let revision: Revision

    static func resolve(_ destination: String, at markdown: RemotePath) -> RemotePath? {
        // Decode bytes only once. A stray percent sign is part of the filename.
        let input = Array(destination.utf8)
        var decoded = [UInt8]()
        var index = 0
        while index < input.count {
            if input[index] == 37, index + 2 < input.count,
               let high = hex(input[index + 1]), let low = hex(input[index + 2]) {
                decoded.append(high * 16 + low)
                index += 3
            } else {
                decoded.append(input[index])
                index += 1
            }
        }
        guard !decoded.contains(0), let name = String(validating: decoded, as: UTF8.self) else { return nil }
        let path = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, !path.utf8.starts(with: [47, 47]), !hasScheme(path),
              markdown.bytes.first == 47, !markdown.bytes.contains(0) else { return nil }

        var components: [[UInt8]] = []
        func append(_ bytes: [UInt8]) {
            for part in bytes.split(separator: 47) {
                if part.elementsEqual([46]) { continue }
                if part.elementsEqual([46, 46]) { _ = components.popLast() }
                else { components.append(Array(part)) }
            }
        }
        if path.utf8.first != 47 {
            append(Array(markdown.bytes.prefix(upTo: markdown.bytes.lastIndex(of: 47) ?? 0)))
        }
        append(Array(path.utf8))
        guard let last = components.last, FileRow.action(for: String(decoding: last, as: UTF8.self)) == .viewImage
        else { return nil }
        return RemotePath(bytes: [47] + components.joined(separator: [47]))
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: nil
        }
    }
}
