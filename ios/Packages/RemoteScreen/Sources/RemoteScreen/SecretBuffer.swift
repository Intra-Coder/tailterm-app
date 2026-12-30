internal import Foundation
internal import CVNC

extension Array where Element: FixedWidthInteger {
    mutating func wipe(_ kind: Wipe? = nil) {
        withUnsafeMutableBytes { vnc_clear($0.baseAddress, $0.count) }
        if let kind, !isEmpty { Wipe.observer?(kind, allSatisfy { $0 == 0 }) }
    }
}

/// Sole owner of an eight-byte allocation. No pointer escapes, even during submission.
public struct SecretBuffer: ~Copyable, @unchecked Sendable {
    private let key: UnsafeMutablePointer<UInt8>
    let isEmpty: Bool

    /// Consumes the contents of the caller's mutable UTF-16 buffer, including unused units.
    public init(_ units: inout [UInt16]) {
        defer { units.wipe() }
        isEmpty = units.isEmpty
        key = .allocate(capacity: 8)
        key.initialize(repeating: 0, count: 8)
        for i in 0..<min(8, units.count) {
            var byte = UInt8(truncatingIfNeeded: units[i])
            for _ in 0..<8 {
                key[i] = (key[i] << 1) | (byte & 1)
                byte >>= 1
            }
        }
    }

    consuming func response(to challenge: [UInt8]) throws -> [UInt8] {
        guard challenge.count == 16 else { throw ScreenEnd.protocolError }
        var result = [UInt8](repeating: 0, count: 16)
        guard vnc_encrypt(key, challenge, &result) else {
            result.wipe()
            throw ScreenEnd.authenticationFailed
        }
        return result
    }

    deinit {
        vnc_clear(key, 8)
        Wipe.observer?(.key, UnsafeBufferPointer(start: key, count: 8).allSatisfy { $0 == 0 })
        key.deallocate()
    }
}

/// Verification sees only the category and a zero check, never the bytes or their address.
enum Wipe: Sendable {
    case key, challenge, response
    @TaskLocal static var observer: (@Sendable (Wipe, Bool) -> Void)?
}

/// A suspended transport holds this revocable handle. It can borrow the bytes
/// synchronously only when ready to write, never across its wait for capacity.
final class AuthenticationResponse: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8]

    init(_ bytes: consuming [UInt8]) { self.bytes = bytes }

    func withBytes(_ write: (UnsafeRawBufferPointer) throws -> Void) throws {
        try lock.withLock {
            guard !bytes.isEmpty else { throw ScreenEnd.dropped }
            try bytes.withUnsafeBytes(write)
        }
    }

    func wipe() {
        lock.withLock {
            guard !bytes.isEmpty else { return }
            bytes.wipe(.response)
            bytes = []
        }
    }
}
