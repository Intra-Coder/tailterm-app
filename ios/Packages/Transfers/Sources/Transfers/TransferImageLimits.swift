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
