import Foundation

/// Delimits complete GIF blocks before handing bytes to an image decoder.
/// Pixel data stays opaque. Keeps complete frames when the trailer is
/// missing or followed by extra bytes.
public struct TransferGIF: Sendable {
    public let dimensions: TransferImageLimits.Dimensions
    public let frameCount: Int
    public let data: Data

    public static func matches(_ data: Data) -> Bool {
        data.starts(with: "GIF87a".utf8) || data.starts(with: "GIF89a".utf8)
    }

    public init(_ data: Data) throws {
        try TransferImageLimits.checkFileSize(data.count)
        guard Self.matches(data), data.count >= 13 else { throw TransferImageLimits.Failure.cannotOpen }
        let scan = try data.withUnsafeBytes { bytes in
            var blocks = Blocks(bytes: bytes)
            return try blocks.scan()
        }
        dimensions = scan.dimensions
        frameCount = scan.count
        if let trailer = scan.trailer {
            self.data = data.prefix(trailer)
        } else {
            var completed = Data(data.prefix(scan.frameEnd))
            completed.append(0x3B)
            self.data = completed
        }
    }

    private struct Scan {
        let dimensions: TransferImageLimits.Dimensions
        let count: Int
        let frameEnd: Int
        let trailer: Int?
    }

    private struct Blocks {
        let bytes: UnsafeRawBufferPointer
        var position = 13

        mutating func scan() throws(TransferImageLimits.Failure) -> Scan {
            let canvas = try TransferImageLimits.Dimensions(width: word(6), height: word(8))
            guard skipColorTable(bytes[10]) else { throw .cannotOpen }
            var count = 0
            var firstEnd = 0
            var lastEnd = 0
            var trailer: Int?
            var badFrame: TransferImageLimits.Failure?
            records: while let marker = byte() {
                switch marker {
                case 0x00:
                    continue
                case 0x21:
                    guard skip(1), subblocks() else { break records }
                case 0x2C:
                    let descriptor = position
                    guard skip(9) else { break records }
                    guard skipColorTable(bytes[descriptor + 8]), skip(1), subblocks() else { break records }
                    count += 1
                    if count > TransferImageLimits.maximumGIFFrames {
                        return Scan(dimensions: canvas, count: 1, frameEnd: firstEnd, trailer: nil)
                    }
                    do throws(TransferImageLimits.Failure) {
                        _ = try TransferImageLimits.Dimensions(width: word(descriptor + 4), height: word(descriptor + 6))
                    } catch {
                        if count == 1 { throw error }
                        if badFrame == nil { badFrame = error }
                    }
                    if count == 1 { firstEnd = position }
                    lastEnd = position
                case 0x3B:
                    trailer = position
                    break records
                default:
                    break records
                }
            }
            guard count > 0 else { throw .cannotOpen }
            if let badFrame { throw badFrame }
            return Scan(dimensions: canvas, count: count, frameEnd: lastEnd, trailer: trailer)
        }

        private func word(_ index: Int) -> Int {
            Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
        }

        private mutating func byte() -> UInt8? {
            guard skip(1) else { return nil }
            return bytes[position - 1]
        }

        private mutating func skip(_ count: Int) -> Bool {
            guard count <= bytes.count - position else { return false }
            position += count
            return true
        }

        private mutating func skipColorTable(_ flags: UInt8) -> Bool {
            flags & 0x80 == 0 || skip(3 * (1 << (Int(flags & 7) + 1)))
        }

        private mutating func subblocks() -> Bool {
            while let size = byte() {
                if size == 0 { return true }
                guard skip(Int(size)) else { return false }
            }
            return false
        }
    }
}
