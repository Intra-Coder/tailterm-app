import CoreGraphics
import Foundation
import ImageIO
import Machines
import Transfers

/// The Image I/O source and file reads stay on one disk executor. Thumbnail
/// requests are demand-driven, so the view keeps only the currently drawn frame.
actor TransferImageReader {
    private let queue = DiskQueue("tailterm.transfer.image")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    typealias Failure = TransferImageLimits.Failure

    struct Playback: Sendable {
        let delays: [Double]
        // A missing GIF loop extension plays once. Zero in the extension means unlimited.
        let repeats: Int?
    }

    private struct Image {
        let source: CGImageSource
        let dimensions: TransferImageLimits.Dimensions
        let orientation: Int
        let playback: Playback
    }

    private let url: URL
    private var image: Image?

    init(_ url: URL) { self.url = url }

    func playback() throws -> Playback {
        try prepare().playback
    }

    func thumbnail(at index: Int, viewport: CGSize) throws -> CGImage {
        try Task.checkCancellation()
        let image = try prepare()
        guard image.playback.delays.indices.contains(index),
              let side = image.dimensions.thumbnailSide(viewportWidth: Double(viewport.width),
                                                        viewportHeight: Double(viewport.height),
                                                        exif: image.orientation) else { throw Failure.cannotOpen }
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
              thumbnail.width * thumbnail.height <= TransferImageLimits.maximumThumbnailPixels else { throw Failure.cannotOpen }
        return thumbnail
    }

    private func prepare() throws -> Image {
        if let image { return image }
        try Task.checkCancellation()
        try TransferImageLimits.checkFileSize(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let prefix = try readHeader()
        try TransferImageLimits.checkPNGHeader(prefix)
        let gif = try TransferGIF.matches(prefix) ? TransferGIF(Data(contentsOf: url, options: .mappedIfSafe)) : nil
        let input: CGImageSource?
        if let gif {
            input = CGImageSourceCreateWithData(gif.data as CFData, options)
        } else {
            input = CGImageSourceCreateWithURL(url as CFURL, options)
        }
        guard let source = input else { throw Failure.cannotOpen }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw Failure.cannotOpen }

        var dimensions = gif?.dimensions
        var orientation = 1
        var delays: [Double] = []
        for index in 0..<min(count, gif?.frameCount ?? 1) {
            try Task.checkCancellation()
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
                  let width = integer(properties[kCGImagePropertyPixelWidth]),
                  let height = integer(properties[kCGImagePropertyPixelHeight]) else { throw Failure.cannotOpen }
            let frame = try TransferImageLimits.Dimensions(width: width, height: height)
            if dimensions == nil {
                dimensions = frame
                orientation = integer(properties[kCGImagePropertyOrientation]) ?? 1
            }
            guard CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { throw Failure.cannotOpen }
            let timing = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (timing?[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
                ?? (timing?[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue ?? 0.1
            delays.append(delay.isFinite && delay >= 0.02 ? min(delay, 600) : 0.1)
        }
        guard let dimensions, CGImageSourceGetStatus(source) == .statusComplete else { throw Failure.cannotOpen }
        let properties = CGImageSourceCopyProperties(source, options) as? [CFString: Any]
        let animation = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let loops = integer(animation?[kCGImagePropertyGIFLoopCount])
        let prepared = Image(source: source, dimensions: dimensions, orientation: orientation,
                             playback: Playback(delays: delays, repeats: loops == 0 ? nil : (loops ?? 0)))
        image = prepared
        return prepared
    }

    private func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        return Int(exactly: number.doubleValue)
    }

    private func readHeader() throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try file.read(upToCount: TransferImageLimits.pngHeaderByteCount) ?? Data()
    }
}
