import Foundation

/// Bounds the encoded input, the source raster and the raster requested from a decoder.
public enum TransferImageLimits {
    public enum Failure: Error, Equatable { case cannotOpen, exceedsLimits }

    public static let maximumFileBytes = 128 * 1024 * 1024
    public static let maximumSourceSide = 16_384
    public static let maximumFramePixels = 64_000_000
    public static let maximumGIFFrames = 1024
    public static let maximumThumbnailSide = 4096
    public static let maximumThumbnailPixels = 8 * 1024 * 1024
    public static let maximumZoom = 5.0

    public static func checkFileSize(_ bytes: Int) throws(Failure) {
        guard bytes > 0 else { throw .cannotOpen }
        guard bytes <= maximumFileBytes else { throw .exceedsLimits }
    }

    public static let pngHeaderByteCount = 33

    /// A PNG starts with the signature and the fixed-size IHDR chunk. Its
    /// dimensions are available even if a decoder refuses the compressed data.
    public static func checkPNGHeader(_ prefix: Data) throws(Failure) {
        guard prefix.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return }
        guard prefix.count >= pngHeaderByteCount,
              prefix.dropFirst(8).prefix(8).elementsEqual([0, 0, 0, 13, 73, 72, 68, 82]) else { throw .cannotOpen }
        let dimensions = prefix.dropFirst(16).prefix(8)
        let width = dimensions.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        let height = dimensions.suffix(4).reduce(0) { ($0 << 8) | Int($1) }
        _ = try Dimensions(width: width, height: height)
    }

    public struct Dimensions: Sendable, Equatable {
        public let width: Int
        public let height: Int

        public init(width: Int, height: Int) throws(Failure) {
            guard width > 0, height > 0 else { throw .cannotOpen }
            guard width <= maximumSourceSide, height <= maximumSourceSide,
                  width * height <= maximumFramePixels else { throw .exceedsLimits }
            self.width = width
            self.height = height
        }

        /// Viewport dimensions are in screen pixels and Image I/O applies the EXIF transform.
        public func thumbnailSide(viewportWidth: Double, viewportHeight: Double, exif: Int = 1) -> Int? {
            guard viewportWidth.isFinite, viewportHeight.isFinite,
                  viewportWidth > 0, viewportHeight > 0 else { return nil }
            let sideways = (5...8).contains(exif)
            let displayedWidth = Double(sideways ? height : width)
            let displayedHeight = Double(sideways ? width : height)
            let longest = max(width, height)
            let shortest = min(width, height)
            let fit = min(viewportWidth / displayedWidth, viewportHeight / displayedHeight)
            let requested = min(Double(longest), Double(maximumThumbnailSide), fit * maximumZoom * Double(longest))
            var low = 1
            var high = max(low, Int(requested.rounded(.down)))
            while low < high {
                let side = (low + high + 1) / 2
                // The decoder may round the shorter side up, including for a one-pixel strip.
                let shortSide = (side * shortest + longest - 1) / longest
                if side * shortSide <= maximumThumbnailPixels { low = side }
                else { high = side - 1 }
            }
            return low
        }
    }
}
