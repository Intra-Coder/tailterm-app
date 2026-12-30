import Drafts
import Foundation

public enum ReadFailure: Error, Equatable {
    case tooLarge(UInt64), invalidUTF8, permission, missing, dropped, identityMismatch, failed
}

/// The reader owns the handle, including cleanup on any error. Supply the actual
/// byte version at EOF. The listing and handle sizes are only early refusals.
public protocol TextReader: Sendable {
    func read(_ path: Data, into buffer: inout TextBuffer) async throws(ReadFailure) -> Version
}

public struct TextBuffer: Sendable, PrivateValue {
    private var bytes = Data()
    private var started = false
    public init() {}

    static func check(_ size: UInt64?) throws(ReadFailure) {
        if let size, size > 1_048_576 { throw .tooLarge(size) }
    }

    public mutating func begin(size: UInt64?) throws(ReadFailure) {
        guard !started else { throw .failed }
        try Self.check(size)
        started = true
    }

    public mutating func append(_ chunk: Data) throws(ReadFailure) {
        guard started else { throw .failed }
        try Self.check(UInt64(bytes.count) + UInt64(chunk.count))
        bytes.append(chunk)
    }

    public func finish(version: Version) throws(ReadFailure) -> Edit {
        guard started, version.size == bytes.count, version.sha256.count == 32 else { throw .failed }
        guard let content = String(validating: bytes, as: UTF8.self) else { throw .invalidUTF8 }
        let crlf = bytes.firstIndex(of: 10).map { $0 > 0 && bytes[$0 - 1] == 13 } ?? false
        let final = bytes.last == 10
        var body = normalized(content)
        if final { body.unicodeScalars.removeLast() }
        return Edit(text: body, crlf: crlf, finalNewline: final, base: version, revision: 0)
    }
}

/// Work on bytes, not grapheme clusters. A literal CR may already precede
/// the insertion, or precede a pair within the inserted run.
func normalized(_ text: String) -> String {
    guard text.utf8.contains(13) else { return text }
    var result = [UInt8]()
    for byte in text.utf8 {
        if byte == 10 && result.last == 13 { result.removeLast() }
        result.append(byte)
    }
    return String(decoding: result, as: UTF8.self)
}

extension Edit {
    func replacing(_ range: Range<Int>, with inserted: String) -> Edit? {
        let units = text.utf16
        guard range.lowerBound >= 0, range.upperBound <= units.count, revision < .max else { return nil }
        let lower = units.index(units.startIndex, offsetBy: range.lowerBound)
        let upper = units.index(units.startIndex, offsetBy: range.upperBound)
        guard let start = lower.samePosition(in: text.unicodeScalars),
              let end = upper.samePosition(in: text.unicodeScalars) else { return nil }
        var result = text
        result.unicodeScalars.replaceSubrange(start..<end, with: normalized(inserted).unicodeScalars)
        guard !result.utf8.elementsEqual(text.utf8) else { return nil }
        return Edit(text: result, crlf: crlf, finalNewline: finalNewline, base: base, revision: revision + 1)
    }
}
