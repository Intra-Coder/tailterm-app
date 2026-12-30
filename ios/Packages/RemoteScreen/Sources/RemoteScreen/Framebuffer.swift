#if canImport(Darwin)
internal import Darwin
#else
internal import Glibc
#endif

/// Only the reader mutates this buffer. Array copy-on-write preserves delivered frames.
extension ScreenEngine {
    func nextFrame(from wire: Wire, size: Dimensions) async throws -> ScreenEvent {
        while true {
            switch try await wire.read(1)[0] {
            case 0:
                try await update(from: wire, size: size)
                return .frame(ScreenFrame(width: size.width, height: size.height, pixels: pixels))
            case 2: continue // Bell
            case 3:
                let header = try await wire.read(7)
                try await wire.discard(header.u32(3), limit: 65_536)
            default: throw ScreenEnd.protocolError
            }
        }
    }

    private func update(from wire: Wire, size: Dimensions) async throws {
        let count = try await wire.read(3).u16(1)
        var budget = min(4 * pixels.count, 33_554_432)
        for _ in 0..<count {
            let header = try await wire.read(12)
            let x = header.u16(0), y = header.u16(2)
            let w = header.u16(4), h = header.u16(6)
            let encoding = Int32(truncatingIfNeeded: header.u32(8))
            guard encoding == 0 || encoding == 1 else { throw ScreenEnd.unsupportedEncoding(encoding) }
            guard size.contains(x: x, y: y, w: w, h: h), w * h <= budget else { throw ScreenEnd.protocolError }
            budget -= w * h
            if encoding == 0 {
                for start in stride(from: 0, to: w * h, by: 4096) {
                    let chunk = try await wire.read(4 * min(4096, w * h - start))
                    guard !pixels.isEmpty else { throw ScreenEnd.dropped }
                    for i in stride(from: 0, to: chunk.count, by: 4) {
                        let p = start + i / 4
                        let index = (y + p / w) * size.width + x + p % w
                        pixels[index] = 0xff000000 | UInt32(chunk[i]) | UInt32(chunk[i + 1]) << 8
                            | UInt32(chunk[i + 2]) << 16
                    }
                }
            } else {
                let origin = try await wire.read(4)
                guard !pixels.isEmpty else { throw ScreenEnd.dropped }
                let sx = origin.u16(0), sy = origin.u16(2)
                guard size.contains(x: sx, y: sy, w: w, h: h) else { throw ScreenEnd.protocolError }
                let stride = size.width
                pixels.withUnsafeMutableBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return }
                    for i in 0..<h {
                        let row = y > sy ? h - 1 - i : i
                        memmove(base + (y + row) * stride + x, base + (sy + row) * stride + sx,
                                w * MemoryLayout<UInt32>.stride)
                    }
                }
            }
        }
    }
}
