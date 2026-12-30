import Foundation
#if os(Linux)
internal import CDraftCrypto
#else
import CryptoKit
#endif

/// The combined representation on both platforms is nonce || ciphertext || tag.
enum Platform {
    static func nonce() -> Data {
        var random = SystemRandomNumberGenerator()
        return Data((0..<12).map { _ in UInt8.random(in: .min ... .max, using: &random) })
    }

    static func seal(_ data: Data, key: Data, aad: Data, nonce: Data = nonce()) throws -> Data {
        guard key.count == 32, nonce.count == 12 else { throw DraftError.storage }
        #if os(Linux)
        var tag = [UInt8](repeating: 0, count: 16)
        var output = [UInt8](repeating: 0, count: data.count + 16)
        guard draft_gcm(1, Array(key), Array(nonce), Array(aad), aad.count, Array(data), data.count,
                        &output, &tag) == 1 else { throw DraftError.storage }
        return nonce + output.prefix(data.count) + tag
        #else
        let box = try AES.GCM.seal(data, using: SymmetricKey(data: key),
                                   nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        guard let combined = box.combined else { throw DraftError.storage }
        return combined
        #endif
    }

    static func open(_ data: Data, key: Data, aad: Data) throws -> Data {
        guard key.count == 32 else { throw DraftError.storage }
        guard data.count >= 28 else { throw DraftError.damaged }
        #if os(Linux)
        var tag = Array(data.suffix(16))
        let input = Array(data.dropFirst(12).dropLast(16))
        var output = [UInt8](repeating: 0, count: input.count + 16)
        let result = draft_gcm(0, Array(key), Array(data.prefix(12)), Array(aad), aad.count,
                               input, input.count, &output, &tag)
        guard result == 1 else { throw result == 0 ? DraftError.damaged : DraftError.storage }
        return Data(output.prefix(input.count))
        #else
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: data),
                                    using: SymmetricKey(data: key), authenticating: aad)
        } catch CryptoKitError.authenticationFailure { throw DraftError.damaged }
        catch { throw DraftError.storage }
        #endif
    }

    static func mac(_ data: Data, key: Data) throws -> Data {
        #if os(Linux)
        var output = [UInt8](repeating: 0, count: 32)
        guard let size = Int32(exactly: key.count),
              HMAC(EVP_sha256(), Array(key), size, Array(data), data.count, &output, nil) != nil
        else { throw DraftError.storage }
        return Data(output)
        #else
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
        #endif
    }

    static func verified(_ signature: Data, data: Data, key: Data) throws -> Bool {
        #if os(Linux)
        let expected = try mac(data, key: key)
        return signature.count == 32 && CRYPTO_memcmp(Array(signature), Array(expected), 32) == 0
        #else
        return HMAC<SHA256>.isValidAuthenticationCode(signature, authenticating: data, using: SymmetricKey(data: key))
        #endif
    }

    static func digest(_ data: Data) throws -> Data {
        #if os(Linux)
        var output = [UInt8](repeating: 0, count: 32)
        guard SHA256(Array(data), data.count, &output) != nil else { throw DraftError.storage }
        return Data(output)
        #else
        return Data(SHA256.hash(data: data))
        #endif
    }
}
