import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Tailterm

struct TransferAppTests {
    #if DEBUG
    @MainActor @Test func startsTransferCleanupOnAppLaunch() async throws {
        // Reading shared would also start the cache, so check the launch first.
        try #require(TransferStorage.started)
        _ = await TransferStorage.shared.cache
    }
    #endif

    @Test func rejectsHugeDimensionsInPNGHeader() async throws {
        try await withImage({
            var png = try encode(.png, frames: [raster(width: 8, height: 8)])
            let side: UInt32 = 20_000
            let bytes = bigEndian(side)
            png.replaceSubrange(16..<24, with: bytes + bytes)
            png.replaceSubrange(29..<33, with: bigEndian(crc32(png[12..<29])))
            return png
        }) { reader in
            await #expect(throws: TransferImageReader.Failure.exceedsLimits) {
                try await reader.thumbnail(at: 0, viewport: CGSize(width: 160, height: 120))
            }
        }
    }

    @Test func downsamplesComplete24MegapixelJPEGForScreenAndZoom() async throws {
        try await withImage({ try encode(.jpeg, frames: [raster(width: 6000, height: 4000)]) }) { reader in
            let small = try await reader.thumbnail(at: 0, viewport: CGSize(width: 160, height: 120))
            #expect((760...800).contains(small.width))
            #expect(abs(Double(small.width) / Double(small.height) - 1.5) < 0.02)

            let large = try await reader.thumbnail(at: 0, viewport: CGSize(width: 2800, height: 2000))
            #expect(large.width > small.width)
            #expect(large.width <= 4096)
            #expect(large.width * large.height <= 8 * 1024 * 1024)
        }
    }

    @Test func readsManyGIFFramesOnDemand() async throws {
        try await withImage({
            let red = try raster(width: 12, height: 8, blue: false)
            let blue = try raster(width: 12, height: 8, blue: true)
            let frames = (0..<128).map { $0.isMultiple(of: 2) ? red : blue }
            return try encode(.gif, frames: frames)
        }) { reader in
            let playback = try await reader.playback()
            #expect(playback.delays.count == 128)
            #expect(playback.repeats == nil)
            let viewport = CGSize(width: 160, height: 120)
            let first = try await reader.thumbnail(at: 0, viewport: viewport)
            let middle = try await reader.thumbnail(at: 62, viewport: viewport)
            let last = try await reader.thumbnail(at: 127, viewport: viewport)
            for frame in [first, middle, last] { #expect(frame.width == 12 && frame.height == 8) }
            let firstPixels = try #require(first.dataProvider?.data)
            let lastPixels = try #require(last.dataProvider?.data)
            #expect(firstPixels as Data != lastPixels as Data)
        }
    }

    @Test func countsCanvasForEveryGIFFrame() async throws {
        try await withImage({
            let red = try raster(width: 4, height: 4, blue: false)
            let blue = try raster(width: 4, height: 4, blue: true)
            var gif = try encode(.gif, frames: (0..<32).map { $0.isMultiple(of: 2) ? red : blue })
            // A small patch on each frame leaves the logical canvas in use for all 32.
            gif.replaceSubrange(6..<10, with: [0, 8, 0, 8])
            return gif
        }) { reader in
            await #expect(throws: TransferImageReader.Failure.exceedsLimits) { try await reader.playback() }
        }
    }

    @Test func rejectsTruncatedImageWithReadableDimensions() async throws {
        try await withImage({
            let png = try encode(.png, frames: [raster(width: 64, height: 64)])
            return Data(png.prefix(43))
        }) { reader in
            await #expect(throws: TransferImageReader.Failure.cannotOpen) {
                try await reader.thumbnail(at: 0, viewport: CGSize(width: 160, height: 120))
            }
        }
    }
}

private func withImage(_ contents: @escaping @Sendable () throws -> Data,
                       verify: (TransferImageReader) async throws -> Void) async throws {
    let url = try await imageDisk {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try contents().write(to: file)
        return file
    }
    do {
        try await verify(TransferImageReader(url))
    } catch {
        try? await imageDisk { try FileManager.default.removeItem(at: url) }
        throw error
    }
    try await imageDisk { try FileManager.default.removeItem(at: url) }
}

private func imageDisk<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(with: Result(catching: work))
        }
    }
}

/// A complete raster with different scan lines and colors, encoded by Image I/O.
private func raster(width: Int, height: Int, blue: Bool = false) throws -> CGImage {
    let space = CGColorSpaceCreateDeviceRGB()
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: space,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let colors = [
        CGColor(red: blue ? 0.1 : 0.9, green: 0.4, blue: blue ? 0.9 : 0.1, alpha: 1),
        CGColor(red: 0.2, green: 0.7, blue: 0.4, alpha: 1),
    ]
    let gradient = try #require(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil))
    context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    return try #require(context.makeImage())
}

private func encode(_ type: UTType, frames: [CGImage]) throws -> Data {
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString,
                                                                       frames.count, nil))
    if type == .gif {
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [
            kCGImagePropertyGIFLoopCount: 0,
        ]] as CFDictionary)
    }
    for frame in frames {
        let options: CFDictionary? = type == .gif
            ? [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.07]] as CFDictionary
            : nil
        CGImageDestinationAddImage(destination, frame, options)
    }
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

private func bigEndian(_ number: UInt32) -> [UInt8] {
    [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: number >> $0) }
}

private func crc32(_ bytes: Data) -> UInt32 {
    var crc = UInt32.max
    for byte in bytes {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xEDB8_8320) }
    }
    return ~crc
}
