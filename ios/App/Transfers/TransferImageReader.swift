import CoreGraphics
import Foundation
import ImageIO
import Machines
import UniformTypeIdentifiers

/// The Image I/O source and file reads stay on one disk executor. Thumbnail
/// requests are demand-driven, so the view keeps only the currently drawn frame.
actor TransferImageReader {
    private let queue = DiskQueue("tailterm.transfer.image")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    enum Failure: Error, Equatable { case cannotOpen, exceedsLimits }

    struct Playback: Sendable {
        let delays: [Double]
        // A missing GIF loop extension plays once. Zero in the extension means unlimited.
        let repeats: Int?
    }

    private struct Image {
        let source: CGImageSource
        let width: Int
        let height: Int
        let playback: Playback
    }

    static let maximumZoom = 5.0
    private static let maximumFileBytes = 128 * 1024 * 1024
    private static let maximumSourceSide = 16_384
    private static let maximumFramePixels = 64_000_000
    private static let maximumGIFPixels = 128_000_000
    private static let maximumGIFFrames = 1024
    private static let maximumThumbnailSide = 4096
    private static let maximumThumbnailPixels = 8 * 1024 * 1024

    private let url: URL
    private var image: Image?

    init(_ url: URL) { self.url = url }

    func playback() throws -> Playback {
        try prepare().playback
    }

    func thumbnail(at index: Int, viewport: CGSize) throws -> CGImage {
        try Task.checkCancellation()
        let image = try prepare()
        guard image.playback.delays.indices.contains(index), viewport.width > 0, viewport.height > 0 else {
            throw Failure.cannotOpen
        }
        let width = Double(image.width), height = Double(image.height)
        let longest = max(width, height)
        let fit = min(Double(viewport.width) / width, Double(viewport.height) / height)
        let scale = min(1, fit * Self.maximumZoom, Double(Self.maximumThumbnailSide) / longest,
                        sqrt(Double(Self.maximumThumbnailPixels) / (width * height)))
        let side = max(1, Int((longest * scale).rounded(.down)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        defer { CGImageSourceRemoveCacheAtIndex(image.source, index) }
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(image.source, index, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(image.source, index) == .statusComplete,
              thumbnail.width <= side, thumbnail.height <= side,
              thumbnail.width * thumbnail.height <= Self.maximumThumbnailPixels else { throw Failure.cannotOpen }
        return thumbnail
    }

    private func prepare() throws -> Image {
        if let image { return image }
        try Task.checkCancellation()
        guard let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
            throw Failure.cannotOpen
        }
        guard bytes <= Self.maximumFileBytes else { throw Failure.exceedsLimits }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { throw Failure.cannotOpen }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw Failure.cannotOpen }
        let gif = CGImageSourceGetType(source).map { $0 as String } == UTType.gif.identifier
        guard !gif || count <= Self.maximumGIFFrames else { throw Failure.exceedsLimits }
        let canvas = try gif ? gifCanvas() : nil
        var width = canvas?.width ?? 0
        var height = canvas?.height ?? 0
        var total = 0
        var delays: [Double] = []
        for index in 0..<(gif ? count : 1) {
            try Task.checkCancellation()
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any] else {
                throw Failure.cannotOpen
            }
            let frame = try Self.dimensions(properties[kCGImagePropertyPixelWidth], properties[kCGImagePropertyPixelHeight])
            if index == 0, canvas == nil {
                let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                let sideways = (5...8).contains(orientation)
                width = sideways ? frame.height : frame.width
                height = sideways ? frame.width : frame.height
            }
            if gif {
                total += max(frame.width * frame.height, width * height)
                guard total <= Self.maximumGIFPixels else { throw Failure.exceedsLimits }
            }
            guard CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { throw Failure.cannotOpen }
            let timing = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (timing?[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
                ?? (timing?[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue ?? 0.1
            delays.append(delay.isFinite && delay >= 0.02 ? min(delay, 600) : 0.1)
        }
        guard CGImageSourceGetStatus(source) == .statusComplete else { throw Failure.cannotOpen }
        let properties = CGImageSourceCopyProperties(source, options) as? [CFString: Any]
        let animation = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let loops = (animation?[kCGImagePropertyGIFLoopCount] as? NSNumber)?.intValue
        let prepared = Image(source: source, width: width, height: height,
                             playback: Playback(delays: delays, repeats: loops == 0 ? nil : (loops ?? 0)))
        image = prepared
        return prepared
    }

    private static func dimensions(_ width: Any?, _ height: Any?) throws -> (width: Int, height: Int) {
        guard let w = (width as? NSNumber)?.doubleValue, let h = (height as? NSNumber)?.doubleValue,
              w.isFinite, h.isFinite, w >= 1, h >= 1 else { throw Failure.cannotOpen }
        guard w <= Double(maximumSourceSide), h <= Double(maximumSourceSide),
              w * h <= Double(maximumFramePixels) else { throw Failure.exceedsLimits }
        return (Int(w), Int(h))
    }

    // Frame metadata alone may describe only the part that changes. Bound the
    // declared logical screen as well, even when every frame is a small patch.
    private func gifCanvas() throws -> (width: Int, height: Int) {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let header = try file.read(upToCount: 10), header.count == 10 else { throw Failure.cannotOpen }
        try file.seek(toOffset: try file.seekToEnd() - 1)
        guard try file.read(upToCount: 1) == Data([0x3B]) else { throw Failure.cannotOpen }
        let width = Int(header[6]) | (Int(header[7]) << 8)
        let height = Int(header[8]) | (Int(header[9]) << 8)
        return try Self.dimensions(width, height)
    }
}
