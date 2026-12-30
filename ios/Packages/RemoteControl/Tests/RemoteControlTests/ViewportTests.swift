import RemoteControl
import Testing

let centre = Point(200, 400)

func fitted(_ w: Int = 1000, _ h: Int = 500, _ width: Double = 400, _ height: Double = 800) -> Viewport {
    Viewport(frameWidth: w, frameHeight: h, width: width, height: height)!
}

@Test func fitsAndMaps() {
    let v = fitted()
    #expect(v.scale == 0.4 && v.offset == Point(0, 300))
    #expect(v.pixel(at: centre) == Pixel(500, 250))
    #expect(v.pixel(at: Point(0, 300)) == Pixel(0, 0))
    #expect(v.pixel(at: Point(399.999, 499.999)) == Pixel(999, 499))
    for p in [Point(200, 299.9), Point(-1, 400), Point(400, 400), Point(200, 500), Point(.nan, 400)] {
        #expect(v.pixel(at: p) == nil)
    }
    #expect(v.clampedPixel(at: Point(-100, 100)) == Pixel(0, 0))
    #expect(v.clampedPixel(at: Point(9000, 9000)) == Pixel(999, 499))
    #expect(v.clampedPixel(at: centre) == Pixel(500, 250))
    #expect(fitted(400, 800, 800, 400).offset == Point(300, 0))
    #expect(v.panned(by: Point(120, 200)) == v)
    #expect(Viewport(frameWidth: 0, frameHeight: 1, width: 10, height: 20) == nil)
}

@Test func extremeRoundTrips() throws {
    for v in [fitted(8192, 1, 1, 3000), fitted(1, 8192, 3000, 1), fitted(1777, 911, 391, 754)] {
        for x in [0, v.frameWidth / 2, v.frameWidth - 1] {
            for y in [0, v.frameHeight / 2, v.frameHeight - 1] {
                let p = Pixel(x, y)
                let position = try #require(v.position(of: p))
                #expect(v.pixel(at: position) == p)
            }
        }
        #expect(v.position(of: Pixel(-1, 0)) == nil)
    }
}

@Test func zoomPanAndResize() {
    let v = fitted()
    let zoom = v.zoomed(by: 2, around: centre)
    #expect(zoom.scale == 0.8 && zoom.offset == Point(-200, 200))
    #expect(zoom.pixel(at: centre) == Pixel(500, 250))
    #expect(zoom.zoomed(by: 0.01, around: centre) == v)
    #expect(v.zoomed(by: 100, around: centre).scale == 3.2)
    let moved = fitted(500, 1000).zoomed(by: 2, around: centre).panned(by: Point(50, 30))
    #expect(moved.offset == Point(-150, -370))
    #expect(moved.panned(by: Point(10000, 10000)).offset == Point(0, 0))
    #expect(moved.panned(by: Point(-10000, -10000)).offset == Point(-400, -800))
    #expect(v.resized(width: 800, height: 400) == fitted(1000, 500, 800, 400))
    let rotated = zoom.resized(width: 800, height: 400)
    #expect(rotated.scale == 1.6 && rotated.offset == Point(-400, -200))
    #expect(rotated.pixel(at: Point(400, 200)) == Pixel(500, 250))
    let keyboard = v.resized(width: 400, height: 400)
    #expect(keyboard.scale == 0.4 && keyboard.offset == Point(0, 100))
    #expect(keyboard.pixel(at: Point(200, 200)) == Pixel(500, 250))
    #expect(zoom.resized(width: .nan, height: 0) == zoom)
}

@Test func keyboardInsetOnlyOnce() {
    for (inset, root, window, expected) in [(0, 2000, 2000, false), (750, 2000, 2000, true),
        (750, 1880, 2000, true), (750, 1250, 2000, false), (750, 1180, 2000, false),
        (500, 0, 2000, false), (500, 2000, 0, false), (-1, 2000, 2000, false)] {
        #expect(Viewport.needsPadding(keyboard: inset, root: root, window: window) == expected)
    }
}

@Test func visitPort() {
    var port = PortPreference()
    #expect(port.value == 5900)
    #expect(port.apply("5900") == .unchanged)
    for (text, value) in [("1", 1), ("5900", 5900), ("65535", 65535), (" 5901 ", 5901)] {
        #expect(port.apply(text) == .changed)
        #expect(port.value == value && PortPreference.isValid(value))
    }
    for text in ["", "  ", "0", "-1", "+5900", "5900.0", "590000", "65536", "59 00", "abc", "５９００"] {
        #expect(port.apply(text) == .invalid)
    }
    #expect(port.apply(nil) == .unchanged)
    #expect(port.value == 5901 && PortPreference().value == 5900)
    for n in [-1, 0, 65536] { #expect(!PortPreference.isValid(n)) }
}
