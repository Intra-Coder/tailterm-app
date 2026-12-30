/// Coordinates in the drawable area, in points, from its top left.
public struct Point: Equatable, Sendable {
    public let x, y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }

    var finite: Bool { x.isFinite && y.isFinite }
    func distance(to p: Point) -> Double {
        let dx = x - p.x, dy = y - p.y
        return (dx * dx + dy * dy).squareRoot()
    }
    func midpoint(_ p: Point) -> Point { Point((x + p.x) / 2, (y + p.y) / 2) }
}

public struct Pixel: Equatable, Sendable {
    public let x, y: Int
    public init(_ x: Int, _ y: Int) { self.x = x; self.y = y }
}

/// The drawing and hit testing share one transform. Only a drag may leave the image.
public struct Viewport: Equatable, Sendable {
    public let frameWidth, frameHeight: Int
    public let width, height: Double
    public private(set) var scale: Double
    public private(set) var offset: Point

    public init?(frameWidth: Int, frameHeight: Int, width: Double, height: Double) {
        guard frameWidth > 0, frameHeight > 0, width > 0, height > 0,
              width.isFinite, height.isFinite else { return nil }
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.width = width
        self.height = height
        scale = min(width / Double(frameWidth), height / Double(frameHeight))
        guard scale > 0, (scale * 8 * Double(max(frameWidth, frameHeight))).isFinite else { return nil }
        offset = Point((width - Double(frameWidth) * scale) / 2, (height - Double(frameHeight) * scale) / 2)
    }

    public static func needsPadding(keyboard: Int, root: Int, window: Int) -> Bool {
        keyboard > 0 && root > 0 && window > 0 && root > window - keyboard
    }

    var centre: Point { Point(width / 2, height / 2) }
    private var fit: Double { min(width / Double(frameWidth), height / Double(frameHeight)) }

    public func position(of p: Pixel) -> Point? {
        guard (0..<frameWidth).contains(p.x), (0..<frameHeight).contains(p.y) else { return nil }
        return Point(offset.x + (Double(p.x) + 0.5) * scale, offset.y + (Double(p.y) + 0.5) * scale)
    }

    public func pixel(at p: Point) -> Pixel? {
        guard p.x >= 0, p.y >= 0, p.x < width, p.y < height,
              p.x >= offset.x, p.y >= offset.y,
              p.x < offset.x + Double(frameWidth) * scale,
              p.y < offset.y + Double(frameHeight) * scale else { return nil }
        return clampedPixel(at: p)
    }

    public func clampedPixel(at p: Point) -> Pixel {
        func index(_ value: Double, _ count: Int) -> Int {
            guard value > 0 else { return 0 }
            return value >= Double(count) ? count - 1 : Int(value)
        }
        return Pixel(index((p.x - offset.x) / scale, frameWidth), index((p.y - offset.y) / scale, frameHeight))
    }

    public func zoomed(by factor: Double, around focus: Point) -> Self {
        guard factor.isFinite, factor > 0, focus.finite else { return self }
        return transformed(from: self, factor: factor, anchor: focus, target: focus)
    }

    public func resized(width: Double, height: Double) -> Self {
        guard width != self.width || height != self.height,
              let next = Self(frameWidth: frameWidth, frameHeight: frameHeight, width: width, height: height)
        else { return self }
        return next.transformed(from: self, factor: scale / fit, anchor: centre, target: next.centre)
    }

    private func transformed(from old: Self, factor: Double, anchor: Point, target: Point) -> Self {
        var result = self
        result.scale = min(max(fit, scale * factor), fit * 8)
        return result.placed(at: Point(target.x - (anchor.x - old.offset.x) / old.scale * result.scale,
                                       target.y - (anchor.y - old.offset.y) / old.scale * result.scale))
    }

    public func panned(by delta: Point) -> Self {
        guard delta.finite else { return self }
        return placed(at: Point(offset.x + delta.x, offset.y + delta.y))
    }

    private func placed(at p: Point) -> Self {
        func axis(_ value: Double, _ space: Double) -> Double {
            space >= 0 ? space / 2 : min(0, max(space, value))
        }
        var result = self
        result.offset = Point(axis(p.x, width - Double(frameWidth) * scale),
                              axis(p.y, height - Double(frameHeight) * scale))
        return result
    }

    func following(_ pointer: Point, seconds: Double) -> Self {
        guard scale > fit, pixel(at: pointer) != nil, seconds > 0, seconds.isFinite else { return self }
        func pan(_ position: Double, _ size: Double) -> Double {
            let band = min(24, size / 2)
            let near = max(0, band - position), far = max(0, band - (size - position))
            return (near - far) / band * 600 * min(seconds, 0.1)
        }
        return panned(by: Point(pan(pointer.x, width), pan(pointer.y, height)))
    }
}
