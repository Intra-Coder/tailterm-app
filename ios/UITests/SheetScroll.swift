import XCTest

extension XCUIApplication {
    /// Waits for a sheet that focuses a field by itself: the field, and then its keyboard, which comes after the form.
    /// Scrolling only then keeps that keyboard from passing for the work of a drag.
    @MainActor
    func waitForFocused(_ field: XCUIElement, within timeout: TimeInterval = 8, line: UInt = #line) {
        XCTAssertTrue(field.waitForExistence(timeout: timeout), line: line)
        XCTAssertTrue(keyboards.firstMatch.waitForExistence(timeout: 8), "No keyboard for \(field).", line: line)
    }

    /// Scrolls the front form by starting between controls, out of the keyboard and fixed buttons, until the
    /// element can be touched. It goes on while the content moves. Two drags that move nothing mean that the
    /// element cannot be reached, which is a defect of the app, and the failure tells that from a lack of time.
    @MainActor
    func scrollSheet(to element: XCUIElement, down: Bool = true, above edge: CGFloat? = nil, line: UInt = #line) {
        // The longest form, of a name of 253 letters at the largest size on the small iPhone, fits in this.
        let limit = Duration.seconds(120)
        let deadline = ContinuousClock.now + limit
        let keyboard = keyboards.firstMatch, keyboardWasOpen = keyboard.exists
        let controlTypes: [XCUIElement.ElementType] = [.button, .textField, .secureTextField, .switch, .link]

        /// Asked only of an element at rest in the window: of one on its way, the question itself fails.
        func reached() -> Bool {
            guard element.exists else { return false }
            let first = element.frame
            Thread.sleep(forTimeInterval: 0.1)
            let now = element.frame
            guard now == first, !now.isEmpty, frame.contains(CGPoint(x: now.midX, y: now.midY)),
                  edge.map({ now.maxY <= $0 }) ?? true else { return false }
            return element.isHittable
        }

        var last: [CGRect] = [], still = 0, stopped = "the time limit of \(limit) passed"
        while ContinuousClock.now < deadline {
            if reached() { return }
            let decision = descendants(matching: .any)["sample-decision-scroll"].firstMatch
            let inDecision = decision.exists
            let form = inDecision ? decision : descendants(matching: .any)["sample-preference-form"].firstMatch
            let window = frame
            guard form.exists, let shown = try? form.snapshot() else { stopped = "there is no form in front"; break }
            let parts = flattened(shown)
            // The first drag has nothing to be compared with.
            let places = parts.filter { $0.elementType == .staticText || controlTypes.contains($0.elementType) }
                .map { $0.frame.integral }
            still = places == last ? still + 1 : 0
            last = places
            if still == 2 { stopped = "two drags in a row moved nothing"; break }
            let bounds = shown.frame.intersection(window)
            guard !bounds.isEmpty else { stopped = "the form is out of the window"; break }
            let safe = buttons["removal-close"].firstMatch
            var bottom = bounds.maxY
            if keyboard.exists { bottom = min(bottom, keyboard.frame.minY) }
            if inDecision, safe.exists { bottom = min(bottom, safe.frame.minY) }
            let viewport = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: max(0, bottom - bounds.minY))
            let controls = parts.filter { controlTypes.contains($0.elementType) }.map { $0.frame }
            guard let drag = sheetDrag(in: viewport, avoiding: controls, down: down) else {
                XCTFail("No point to start a drag towards \(element): only \(viewport) of the form is free.", line: line)
                return
            }
            let screen = coordinate(withNormalizedOffset: .zero)
            func point(_ location: CGPoint) -> XCUICoordinate {
                screen.withOffset(CGVector(dx: location.x - window.minX, dy: location.y - window.minY))
            }
            point(drag.start).press(forDuration: 0.05, thenDragTo: point(drag.end), withVelocity: XCUIGestureVelocity(rawValue: 600),
                                    thenHoldForDuration: 0.1)
            if !keyboardWasOpen, keyboard.exists { stopped = "a drag opened the keyboard"; break }
        }
        if reached() && (keyboardWasOpen || !keyboard.exists) { return }
        let window = frame
        let visible = staticTexts.allElementsBoundByIndex.filter { $0.frame.intersects(window) }.prefix(12).map(\.label)
        let controls = buttons.allElementsBoundByIndex.filter { $0.frame.intersects(window) }.prefix(12).map(\.identifier)
        XCTFail("Out of reach: \(element). Stopped because \(stopped). Keyboard: \(keyboard.exists). Text: \(visible). Buttons: \(controls).",
                line: line)
    }
}

@MainActor
private func flattened(_ snapshot: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
    [snapshot] + snapshot.children.flatMap { flattened($0) }
}
