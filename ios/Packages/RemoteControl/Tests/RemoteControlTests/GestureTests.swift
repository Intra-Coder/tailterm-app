import RemoteControl
import RemoteScreen
import Testing

func pointer(_ x: Int, _ y: Int, _ buttons: UInt8) -> RemoteInput {
    .pointer(x: x, y: y, buttons: buttons)
}

extension RemoteControl {
    func run(_ events: ControlEvent...) -> [RemoteInput] {
        events.flatMap { handle($0).inputs }
    }
}

private let click = [pointer(500, 250, 1), pointer(500, 250, 0)]
private let down = ControlEvent.down(1, centre)
private let drag = ControlEvent.move(1, Point(210, 405))

@Test func tapsAndSlop() {
    let c = RemoteControl(viewport: fitted())
    #expect(c.run(down, .up(1, centre)) == click)
    #expect(c.run(down, .move(1, Point(204, 403)), .up(1, Point(204, 403))) == click)
    let outside = Point(200, 100)
    #expect(c.run(.down(1, outside), .up(1, outside)).isEmpty)
    #expect(c.run(.down(1, outside), drag, .up(1, centre)).isEmpty)
    let long = RemoteControl(viewport: fitted(1280, 720, 360, 720))
    let point = Point(180, 360)
    #expect(long.run(.down(7, point), .tick(seconds: 10)).isEmpty)
    #expect(long.run(.up(7, point)) == [pointer(640, 360, 1), pointer(640, 360, 0)])
}

@Test func dragAndClamp() {
    let c = RemoteControl(viewport: fitted())
    #expect(c.run(down, .move(1, Point(204, 402))).isEmpty)
    #expect(c.run(drag, .move(1, Point(220, 410)), .up(1, Point(230, 415))) == [
        pointer(500, 250, 1), pointer(525, 262, 1), pointer(550, 275, 1), pointer(575, 287, 0)])
    let outside = Point(500, 100)
    #expect(c.run(down, .move(1, outside), .up(1, outside)) == [
        pointer(500, 250, 1), pointer(999, 0, 1), pointer(999, 0, 0)])
}

@Test func interruptedDragReleasesOnce() {
    for stop in [ControlEvent.cancel, .focusLost, .inactive, .background, .leave, .zoom(by: 2), .down(2, Point(300, 400))] {
        let c = RemoteControl(viewport: fitted())
        #expect(c.run(down, drag, stop, .cancel, .up(1, centre), .leave) == [
            pointer(500, 250, 1), pointer(525, 262, 1), pointer(525, 262, 0)])
    }
}

@Test func pinchAndExtraFingers() {
    let c = RemoteControl(viewport: fitted())
    let a = Point(100, 400), b = Point(300, 400)
    #expect(c.run(.down(1, a), .down(2, b), .move(1, Point(50, 400)), .move(2, Point(350, 400)),
                  .up(1, a), .move(2, centre), .up(2, b)).isEmpty)
    #expect(abs(c.viewport.scale - 0.6) < 0.001)
    #expect(abs(c.viewport.offset.x + 100) < 0.001 && abs(c.viewport.offset.y - 250) < 0.001)
    let zoom = c.viewport
    #expect(c.run(.down(1, a), .down(2, b), .down(3, centre), .up(2, b), .move(1, b),
                  .up(1, b), .up(3, centre)).isEmpty)
    #expect(c.viewport == zoom)
    #expect(c.run(down, .up(1, centre)) == click)
    let fresh = RemoteControl(viewport: fitted())
    #expect(fresh.run(down, drag, .down(2, b), .move(2, Point(350, 400))).last == pointer(525, 262, 0))
    #expect(fresh.viewport.scale > 0.4)
}

@Test func localPanAndRemoteWheel() {
    let c = RemoteControl(viewport: fitted(500, 1000).zoomed(by: 2, around: centre))
    #expect(c.run(.down(1, Point(100, 300)), .down(2, Point(300, 500)),
                  .move(1, Point(150, 320)), .move(2, Point(350, 520)), .up(1, centre), .up(2, centre)).isEmpty)
    #expect(c.viewport.offset == Point(-150, -380))
    let v = fitted()
    let wheel = RemoteControl(viewport: v)
    #expect(wheel.run(.scroll(2, at: centre), .scroll(-1), .scroll(4, at: Point(200, 100))) == [
        pointer(500, 250, 16), pointer(500, 250, 0), pointer(500, 250, 16), pointer(500, 250, 0),
        pointer(500, 250, 8), pointer(500, 250, 0)])
    #expect(wheel.run(down, drag, .scroll(1, at: Point(220, 410)), .cancel).suffix(3) == [
        pointer(550, 275, 17), pointer(550, 275, 1), pointer(550, 275, 0)])
    #expect(wheel.viewport == v)
}

@Test func keyboardAndFrameChanges() throws {
    let c = RemoteControl(viewport: fitted(1440, 900, 1080, 2340))
    let mid = Point(540, 500)
    #expect(c.run(.resize(width: 1080, height: 1000), .down(1, mid), .up(1, mid)) == [
        pointer(720, 450, 1), pointer(720, 450, 0)])
    #expect(c.viewport.scale == 0.75 && c.viewport.offset == Point(0, 162.5))
    let zoom = c.viewport.zoomed(by: 2, around: mid).panned(by: Point(120, -80))
    let target = try #require(zoom.position(of: Pixel(900, 600)))
    let z = RemoteControl(viewport: zoom)
    #expect(z.run(.down(1, target), .up(1, target)) == [pointer(900, 600, 1), pointer(900, 600, 0)])
    #expect(z.run(.frame(width: 1440, height: 900)).isEmpty && z.viewport == zoom)
    #expect(z.run(.frame(width: 540, height: 500)).isEmpty)
    #expect(z.viewport == fitted(540, 500, 1080, 1000))
}

@Test func pointerEdgeAndFrozenClick() {
    let zoom = fitted(400, 800).zoomed(by: 2, around: centre)
    let c = RemoteControl(viewport: zoom)
    let edge = Point(388, 788)
    #expect(c.run(.hover(edge), .tick(seconds: 0.1)).isEmpty)
    #expect(c.viewport.offset == Point(-230, -430))
    let frozen = c.viewport
    #expect(c.run(.down(1, edge, pointer: true), .tick(seconds: 1), .up(1, edge)) == [
        pointer(309, 609, 1), pointer(309, 609, 0)])
    #expect(c.viewport == frozen)
    #expect(c.run(.scroll(-1, at: edge)) == [pointer(309, 609, 8), pointer(309, 609, 0)])
    #expect(c.run(.hover(nil), .tick(seconds: 1)).isEmpty && c.viewport == frozen)
    let fit = RemoteControl(viewport: fitted(400, 800))
    #expect(fit.run(.hover(edge), .tick(seconds: 1)).isEmpty && fit.viewport == fitted(400, 800))
}

@Test func stationaryPointerDragAtEdge() {
    let zoom = fitted(400, 800).zoomed(by: 2, around: centre)
    let c = RemoteControl(viewport: zoom)
    let edge = Point(388, 400)
    #expect(c.run(.down(1, centre, pointer: true), .move(1, edge), .tick(seconds: 0.1),
                  .tick(seconds: 0.1), .tick(seconds: 0.001)) == [
        pointer(200, 400, 1), pointer(294, 400, 1), pointer(309, 400, 1), pointer(324, 400, 1)])
    for _ in 0..<10 { _ = c.handle(.tick(seconds: 0.1)) }
    #expect(c.viewport.offset.x == -400)
    #expect(c.run(.tick(seconds: 1), .cancel, .cancel, .tick(seconds: 1)) == [pointer(394, 400, 0)])
    let finger = RemoteControl(viewport: zoom)
    #expect(finger.run(down, .move(1, edge), .tick(seconds: 1), .cancel).count == 3)
    #expect(finger.viewport == zoom)
}

@Test func inactiveAndEndedAttempts() {
    let c = RemoteControl(viewport: fitted())
    #expect(c.handle(.inactive).end == nil)
    #expect(c.run(down, drag, .up(1, centre), .down(1, centre), .down(2, Point(300, 400)),
                  .move(2, Point(350, 400)), .scroll(3), .edit(.commit("abc"))).isEmpty)
    #expect(c.viewport == fitted())
    #expect(c.run(.active, down, .up(1, centre)) == click)
    #expect(c.handle(.background).end == .background)
    #expect(c.handle(.background).end == nil && c.handle(.leave).end == nil)
    #expect(c.run(.active, down, drag, .scroll(1), .edit(.control(.enter))).isEmpty)
    let retry = RemoteControl(viewport: fitted())
    #expect(retry.run(.up(1, centre), .edit(.finish)).isEmpty)
    #expect(retry.run(down, .up(1, centre)) == click)
    #expect(retry.handle(.leave).end == .leave)
    #expect(retry.handle(.background).end == nil)
}

@Test func exitStopsEdgePan() {
    let zoom = fitted(400, 800).zoomed(by: 2, around: centre)
    let c = RemoteControl(viewport: zoom)
    let edge = Point(388, 400)
    _ = c.run(.down(1, centre, pointer: true), .move(1, edge))
    #expect(c.run(.hover(nil), .tick(seconds: 0.1)).isEmpty)
    #expect(c.viewport == zoom)
    #expect(c.run(.move(1, Point(401, 400)), .tick(seconds: 0.1), .cancel) == [
        pointer(300, 400, 1), pointer(300, 400, 0)])
    #expect(c.viewport == zoom)
}

@Test func wheelPreservesButtonAndPosition() {
    let c = RemoteControl(viewport: fitted())
    #expect(c.run(.scroll(1)) == [pointer(500, 250, 16), pointer(500, 250, 0)])
    #expect(c.run(down, drag, .scroll(1), .cancel, .up(1, centre)) == [
        pointer(500, 250, 1), pointer(525, 262, 1), pointer(525, 262, 17),
        pointer(525, 262, 1), pointer(525, 262, 0)])
    #expect(c.run(down, drag, .scroll(-1, at: Point(220, 410)), .cancel, .cancel) == [
        pointer(500, 250, 1), pointer(525, 262, 1), pointer(550, 275, 9),
        pointer(550, 275, 1), pointer(550, 275, 0)])
}

@Test func layoutReleasesDragAndKeepsKeyPaired() {
    for layout in [ControlEvent.resize(width: 800, height: 400), .frame(width: 800, height: 600)] {
        let c = RemoteControl(viewport: fitted())
        #expect(c.run(down, drag, .edit(.keyDown(.left)), layout, .edit(.keyUp(.left)),
                      .cancel, .up(1, centre)) == [
            pointer(500, 250, 1), pointer(525, 262, 1),
            .key(keysym: 0xff51, pressed: true), .key(keysym: 0xff51, pressed: false),
            pointer(525, 262, 0)])
    }
}

@Test func lateTickHasBoundedTravel() {
    let c = RemoteControl(viewport: fitted(400, 800).zoomed(by: 2, around: centre))
    #expect(c.run(.hover(Point(388, 788)), .tick(seconds: 1)).isEmpty)
    #expect(c.viewport.offset == Point(-230, -430))
}

@Test func continuousWheelUsesSignedRemainderAndCap() {
    let c = RemoteControl(viewport: fitted())
    let here = Point(220, 410)
    let step = [pointer(550, 275, 16), pointer(550, 275, 0)]
    #expect(c.run(.scrollPoints(25), .scrollPoints(-10), .scrollPoints(24)).isEmpty)
    #expect(c.run(.scrollPoints(2, at: here)) == step)
    #expect(c.run(.scrollPoints(39, at: here)) == step)
    #expect(c.run(.scrollPoints(415, at: here)) == Array(repeating: step, count: 8).flatMap { $0 })
    #expect(c.run(.scrollPoints(25, at: here)) == step)
    #expect(c.run(.scrollPoints(-81)) == [pointer(500, 250, 8), pointer(500, 250, 0),
                                         pointer(500, 250, 8), pointer(500, 250, 0)])
    #expect(c.run(.scrollPoints(41, inertia: true), .scrollPoints(.infinity),
                  .scrollPoints(.nan), .scrollPoints(39), .scrollEnded, .scrollPoints(1)).isEmpty)
    #expect(c.run(.scrollPoints(39, at: here)) == step)
    #expect(c.run(.scrollPoints(39), .focusLost, .scrollPoints(1)).isEmpty)
}

@Test func localZoomAndPanNeedNoContacts() {
    let c = RemoteControl(viewport: fitted(400, 800))
    #expect(c.run(.zoom(by: 2), .pan(by: Point(30, -10))).isEmpty)
    #expect(c.viewport.scale == 2 && c.viewport.offset == Point(-170, -410))
    #expect(c.run(.zoom(by: 2, around: Point(30, 10))).isEmpty)
    #expect(c.viewport.scale == 4 && c.viewport.offset == Point(-370, -830))
    let previous = c.viewport
    #expect(c.run(.inactive, .pan(by: Point(200, 200)), .zoom(by: 0.125)).isEmpty)
    #expect(c.viewport == previous)
}

@Test func upwardWheelCapsAndKeepsRemainder() {
    let c = RemoteControl(viewport: fitted())
    let step = [pointer(500, 250, 8), pointer(500, 250, 0)]
    #expect(c.run(.scrollPoints(-415)) == Array(repeating: step, count: 8).flatMap { $0 })
    #expect(c.run(.scrollPoints(-25)) == step)
}

@Test func panReleasesZoomedDrag() {
    let c = RemoteControl(viewport: fitted())
    #expect(c.run(.zoom(by: 2), down, drag, .pan(by: Point(10, 0)), .up(1, centre)) == [
        pointer(500, 250, 1), pointer(512, 256, 1), pointer(512, 256, 0)])
}
