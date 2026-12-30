struct Gestures {
    private struct Pinch {
        let start: Viewport
        let midpoint: Point
        let distance: Double
    }

    private enum Mode {
        case idle, single(Point), drag(Pixel), transform(Pinch), wait
    }

    private(set) var viewport: Viewport
    private let slop: Double
    private var mode = Mode.idle
    private var contacts: [Int: Point] = [:]
    private var pointerID: Int?
    private var hover: Point?
    private var wheelRemainder = 0.0

    init(viewport: Viewport, slop: Double) {
        self.viewport = viewport
        self.slop = slop.isFinite && slop >= 0 ? slop : 8
    }

    mutating func layout(_ next: Viewport, _ result: inout ControlResult) {
        guard next != viewport else { return }
        cancel(&result)
        viewport = next
    }

    mutating func reset() {
        wheelRemainder = 0
        contacts.removeAll()
        pointerID = nil
        hover = nil
        mode = .idle
    }

    mutating func cancel(_ result: inout ControlResult) {
        if case .drag(let last) = mode { result.pointer(last, 0) }
        reset()
    }

    mutating func handle(_ event: ControlEvent, _ result: inout ControlResult) {
        switch event {
        case let .down(id, p, pointer):
            guard p.finite, contacts[id] == nil else { return }
            contacts[id] = p
            hover = nil
            if contacts.count == 1 {
                pointerID = pointer ? id : nil
                mode = .single(p)
            } else {
                if case .drag(let last) = mode { result.pointer(last, 0) }
                if case .wait = mode { return }
                guard contacts.count == 2, let first = contacts.first(where: { $0.key != id })?.value
                else { mode = .wait; return }
                mode = .transform(Pinch(start: viewport, midpoint: first.midpoint(p), distance: first.distance(to: p)))
            }
        case let .move(id, p):
            guard contacts[id] != nil, p.finite else { return }
            contacts[id] = p
            if id == pointerID { hover = p }
            move(id, p, &result)
        case let .up(id, p):
            guard contacts.removeValue(forKey: id) != nil else { return }
            switch mode {
            case .single(let start):
                if let pixel = viewport.pixel(at: start) {
                    result.pointer(pixel, 1)
                    result.pointer(pixel, 0)
                }
            case .drag(let last):
                result.pointer(p.finite ? viewport.clampedPixel(at: p) : last, 0)
            default: break
            }
            if contacts.isEmpty { reset() } else { mode = .wait }
        case .cancel: cancel(&result)
        case .hover(let p):
            hover = p
        case .tick(let seconds): tick(seconds, &result)
        case let .zoom(factor, focus):
            layout(viewport.zoomed(by: factor, around: focus ?? viewport.centre), &result)
        case .pan(let delta):
            layout(viewport.panned(by: delta), &result)
        case .scrollEnded:
            wheelRemainder = 0
        case let .scrollPoints(delta, point, inertia):
            guard !inertia, delta.isFinite, let pixel = wheelPixel(point) else { return }
            let total = wheelRemainder + delta
            wheelRemainder = total.truncatingRemainder(dividingBy: 40)
            let steps = Int16(max(-8, min(8, total / 40)))
            scroll(steps, pixel, &result)
        case let .scroll(steps, point):
            if let pixel = wheelPixel(point) { scroll(steps, pixel, &result) }
        default: break
        }
    }

    private func wheelPixel(_ point: Point?) -> Pixel? {
        if let point { return viewport.pixel(at: point) }
        if case .drag(let last) = mode { return last }
        return viewport.pixel(at: viewport.centre)
    }

    private mutating func scroll(_ steps: Int16, _ pixel: Pixel, _ result: inout ControlResult) {
        guard steps != 0 else { return }
        let held: UInt8
        if case .drag = mode {
            held = 1
            mode = .drag(pixel)
        } else { held = 0 }
        for _ in 0..<steps.magnitude {
            result.pointer(pixel, held | (steps > 0 ? 16 : 8))
            result.pointer(pixel, held)
        }
    }

    private mutating func move(_ id: Int, _ p: Point, _ result: inout ControlResult) {
        switch mode {
        case .single(let start):
            guard p.distance(to: start) > slop else { return }
            guard let pixel = viewport.pixel(at: start) else { mode = .wait; return }
            result.pointer(pixel, 1)
            mode = .drag(pixel)
            fallthrough
        case .drag:
            let next = viewport.clampedPixel(at: p)
            result.pointer(next, 1)
            mode = .drag(next)
        case .transform(let pinch):
            guard let other = contacts.first(where: { $0.key != id })?.value else { return }
            let mid = p.midpoint(other)
            let factor = pinch.distance > 0.001 ? p.distance(to: other) / pinch.distance : 1
            viewport = pinch.start.zoomed(by: factor, around: pinch.midpoint)
                .panned(by: Point(mid.x - pinch.midpoint.x, mid.y - pinch.midpoint.y))
        case .idle, .wait: break
        }
    }

    private mutating func tick(_ seconds: Double, _ result: inout ControlResult) {
        switch mode {
        case .idle:
            if let hover { viewport = viewport.following(hover, seconds: seconds) }
        case .drag(let last):
            guard pointerID != nil, let p = hover else { return }
            let next = viewport.following(p, seconds: seconds)
            guard next != viewport else { return }
            viewport = next
            let pixel = viewport.clampedPixel(at: p)
            if pixel != last {
                result.pointer(pixel, 1)
                mode = .drag(pixel)
            }
        default: break
        }
    }
}
