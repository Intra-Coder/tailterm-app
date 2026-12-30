/// The adapter owns one already-open stream. Close must interrupt both directions,
/// and invalidation must reject even writes already waiting for capacity.
protocol RFBLink: Sendable {
    var loss: LinkLoss? { get async }
    func read(upTo limit: Int) async throws -> [UInt8]
    func write(_ message: [UInt8]) async throws
    func writeResponse(_ response: AuthenticationResponse) async throws
    func close() async
}

extension Array where Element == UInt8 {
    func u16(_ i: Int) -> Int { Int(self[i]) << 8 | Int(self[i + 1]) }
    func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }
}

struct Dimensions: Sendable {
    let width: Int
    let height: Int

    init(header: [UInt8]) throws {
        width = header.u16(0)
        height = header.u16(2)
        guard (1...8192).contains(width), (1...8192).contains(height),
              width * height <= 8_388_608 else { throw ScreenEnd.protocolError }
    }

    func contains(x: Int, y: Int, w: Int = 1, h: Int = 1) -> Bool {
        w > 0 && h > 0 && x >= 0 && y >= 0 && x <= width - w && y <= height - h
    }

    func request(incremental: Bool) -> [UInt8] {
        [3, incremental ? 1 : 0, 0, 0, 0, 0, UInt8(width >> 8), UInt8(truncatingIfNeeded: width),
         UInt8(height >> 8), UInt8(truncatingIfNeeded: height)]
    }
}

struct Wire: Sendable {
    let link: any RFBLink

    /// Callers bound lengths before fetching payloads. An empty read means EOF.
    func read(_ count: Int, banner: Bool = false) async throws -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(count)
        while bytes.count < count {
            try Task.checkCancellation()
            let left = count - bytes.count
            let part = try await link.read(upTo: left)
            guard !part.isEmpty else { throw banner && bytes.isEmpty ? ScreenEnd.unreachable : .dropped }
            guard part.count <= left else { throw ScreenEnd.protocolError }
            bytes += part
        }
        return bytes
    }

    func discard(_ length: Int, limit: Int) async throws {
        guard length <= limit else { throw ScreenEnd.protocolError }
        var left = length
        while left > 0 {
            let count = min(left, 8192)
            _ = try await read(count)
            left -= count
        }
    }

    func negotiate() async throws -> [UInt8] {
        let v = try await read(12, banner: true)
        guard v.prefix(4).elementsEqual("RFB ".utf8), v[7] == 46, v[11] == 10,
              (v[4...6] + v[8...10]).allSatisfy({ (48...57).contains($0) })
        else { throw ScreenEnd.protocolError }
        guard v[4...6].elementsEqual("003".utf8) else { throw ScreenEnd.unsupportedVersion }
        let minor = String(decoding: v[8...10], as: UTF8.self)
        let reply = switch minor {
        case "889", "008": "008"
        case "007": "007"
        default: "003"
        }
        try await link.write(Array("RFB 003.\(reply)\n".utf8))
        if reply == "003" {
            switch try await read(4).u32(0) {
            case 2: break
            case 1: throw ScreenEnd.unauthenticatedRefused
            default: throw ScreenEnd.unsupportedAuthentication
            }
        } else {
            let count = try await read(1)[0]
            guard count > 0 else { throw ScreenEnd.unsupportedAuthentication }
            let types = try await read(Int(count))
            guard types.contains(2) else {
                throw types.allSatisfy { $0 == 1 } ? ScreenEnd.unauthenticatedRefused : .unsupportedAuthentication
            }
            try await link.write([2])
        }
        return try await read(16)
    }

    func initialize() async throws -> Dimensions {
        guard try await read(4).u32(0) == 0 else { throw ScreenEnd.authenticationFailed }
        try await link.write([1]) // shared
        let header = try await read(24)
        let size = try Dimensions(header: header)
        let bits = Int(header[4])
        guard [8, 16, 24, 32].contains(bits), (1...bits).contains(Int(header[5])),
              header[6] <= 1, header[7] == 1 else { throw ScreenEnd.protocolError }
        for channel in 0..<3 {
            let maximum = header.u16(8 + 2 * channel)
            let used = Int.bitWidth - maximum.leadingZeroBitCount
            guard maximum > 0, Int(header[14 + channel]) + used <= bits else { throw ScreenEnd.protocolError }
        }
        try await discard(header.u32(20), limit: 4096)
        let format: [UInt8] = [0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0]
        let encodings: [UInt8] = [2, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 1]
        try await link.write(format + encodings + size.request(incremental: false))
        return size
    }
}
