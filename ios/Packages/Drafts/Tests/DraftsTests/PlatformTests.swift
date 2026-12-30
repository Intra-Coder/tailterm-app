import Foundation
import Testing
@testable import Drafts

private func hex(_ s: String) -> Data {
    var data = Data()
    var bytes = s[...]
    while !bytes.isEmpty {
        data.append(UInt8(bytes.prefix(2), radix: 16)!)
        bytes = bytes.dropFirst(2)
    }
    return data
}

@Test func publishedVectors() throws {
    // NIST GCM examples, AES-256 #5. RFC 4231 §4.2.
    let key = hex(String(repeating: "feffe9928665731c6d6a8f9467308308", count: 2))
    let iv = hex("cafebabefacedbaddecaf888")
    let aad = hex("3ad77bb40d7a3660a89ecaf32466ef97f5d3d585")
    let plain = hex("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
                    + "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39")
    let sealed = iv + hex("522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa"
                         + "8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662"
                         + "e097195f4532da895fb917a5a55c6aa0")
    #expect(try Platform.seal(plain, key: key, aad: aad, nonce: iv) == sealed)
    #expect(try Platform.open(sealed, key: key, aad: aad) == plain)
    #expect(throws: (any Error).self) { try Platform.open(sealed, key: key, aad: Data()) }
    let mac = try Platform.mac(Data("Hi There".utf8), key: Data(repeating: 11, count: 20))
    #expect(mac == hex("b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"))
}
