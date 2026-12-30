import CoreFoundation
import RemoteControl
import RemoteScreen
import SwiftUI
import UIKit

struct RemoteScreenCanvas: UIViewRepresentable {
    let frame: ScreenFrame
    let viewport: Viewport
    let input: ControlAttempt
    let keyboard: Bool
    let compositionRevision: UInt64
    let keyboardHidden: () -> Void

    func makeUIView(context: Context) -> Surface {
        Surface(input)
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.keyboardHidden = keyboardHidden
        view.syncComposition(input.composition)
        view.show(frame, in: viewport)
        view.focus(keyboard)
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        view.detach()
    }
}

final class Surface: UIView, UITextInput {
    private let input: ControlAttempt
    private var contacts: [ObjectIdentifier: Int] = [:]
    private var serial = 0
    private var image: CGImage?
    private weak var screenFrame: ScreenFrame?
    private var viewport: Viewport?
    private var ticker: CADisplayLink?
    private var lastTick: CFTimeInterval?
    private var hoverPoint: Point?
    private var hasPointerContact = false
    private var keyboardWanted = false
    var keyboardHidden: (() -> Void)?

    init(_ input: ControlAttempt) {
        self.input = input
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        isOpaque = true
        backgroundColor = .black
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityLabel = "Imagem da Tela remota"
        accessibilityIdentifier = "remote-frame"
        accessibilityTraits = [.image, .allowsDirectInteraction]
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Clicar no centro", target: self,
                                                                    selector: #selector(clickCentre))]
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered)))
        for type in [UIScrollTypeMask.continuous, .discrete] {
            let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
            scroll.allowedScrollTypesMask = type
            scroll.allowedTouchTypes = []
            scroll.cancelsTouchesInView = false
            addGestureRecognizer(scroll)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ snapshot: ScreenFrame, in viewport: Viewport) {
        if screenFrame !== snapshot {
            screenFrame = snapshot
            image = nil
            image = Self.image(snapshot)
        }
        self.viewport = viewport
        setNeedsDisplay()
    }

    private static func image(_ frame: ScreenFrame) -> CGImage? {
        guard let pixels = frame.pixels else { return nil }
        let bytes = pixels.withUnsafeBufferPointer {
            CFDataCreate(nil, UnsafeRawPointer($0.baseAddress)?.assumingMemoryBound(to: UInt8.self), $0.count * 4)
        }
        guard let bytes, let provider = CGDataProvider(data: bytes) else { return nil }
        return CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: frame.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    override func draw(_ rect: CGRect) {
        guard let image, let viewport, screenFrame?.pixels != nil else { return }
        let target = CGRect(x: viewport.offset.x, y: viewport.offset.y,
                            width: Double(image.width) * viewport.scale, height: Double(image.height) * viewport.scale)
        UIImage(cgImage: image).draw(in: target)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // UIKit layout may run while SwiftUI is applying an update.
        let size = bounds.size
        Task { [weak self] in
            guard let self, self.bounds.size == size, self.window != nil else { return }
            self.input.handle(.resize(width: size.width, height: size.height))
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopTicker() }
        else { applyFocus() }
    }

    func detach() {
        stopTicker()
        image = nil
        screenFrame = nil
        keyboardHidden = nil
        Task { [input] in input.handle(.cancel) }
        if isFirstResponder { _ = resignFirstResponder() }
    }

    override func accessibilityActivate() -> Bool { clickCentre() }

    @objc private func clickCentre() -> Bool {
        let centre = Point(input.viewport.width / 2, input.viewport.height / 2)
        guard input.viewport.pixel(at: centre) != nil else { return false }
        serial += 1
        input.handle(.down(serial, centre))
        input.handle(.up(serial, centre))
        return true
    }

    private func point(_ position: CGPoint) -> Point { Point(position.x, position.y) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let pointer = touch.type == .indirectPointer
            if pointer && event?.buttonMask.contains(.secondary) == true { continue }
            serial += 1
            contacts[ObjectIdentifier(touch)] = serial
            input.handle(.down(serial, point(touch.location(in: self)), pointer: pointer))
            if pointer {
                hasPointerContact = true
                startTicker()
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let id = contacts[ObjectIdentifier(touch)] else { continue }
            input.handle(.move(id, point(touch.location(in: self))))
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let id = contacts.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            input.handle(.up(id, point(touch.location(in: self))))
            if touch.type == .indirectPointer { hasPointerContact = false }
        }
        if !hasPointerContact {
            if let hoverPoint { input.handle(.hover(hoverPoint)) }
            else { stopTicker() }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        contacts.removeAll()
        input.handle(.cancel)
        hasPointerContact = false
        if hoverPoint == nil { stopTicker() }
    }

    @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            hoverPoint = point(gesture.location(in: self))
            input.handle(.hover(hoverPoint))
            startTicker()
        default:
            hoverPoint = nil
            input.handle(.hover(nil))
            if !hasPointerContact { stopTicker() }
        }
    }

    @objc private func scrolled(_ gesture: UIPanGestureRecognizer) {
        let position = hoverPoint ?? point(gesture.location(in: self))
        switch gesture.state {
        case .began, .changed, .ended:
            let delta = gesture.translation(in: self).y
            gesture.setTranslation(.zero, in: self)
            if gesture.allowedScrollTypesMask == .discrete {
                if delta != 0 { input.handle(.scroll(delta < 0 ? 1 : -1, at: position)) }
            } else {
                input.handle(.scrollPoints(-delta, at: position))
            }
        default: break
        }
        if gesture.state == .ended || gesture.state == .failed || gesture.state == .cancelled {
            input.handle(.scrollEnded)
        }
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let ticker = CADisplayLink(target: self, selector: #selector(tick))
        ticker.add(to: .main, forMode: .common)
        self.ticker = ticker
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
        lastTick = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let previous = lastTick ?? (link.timestamp - link.duration)
        lastTick = link.timestamp
        input.handle(.tick(seconds: link.timestamp - previous))
    }

    // MARK: Keyboard

    private final class Position: UITextPosition {
        let index: Int
        init(_ index: Int) { self.index = index }
    }

    private final class Span: UITextRange {
        let range: NSRange

        init(_ range: NSRange) { self.range = range }
        override var start: UITextPosition { Position(range.location) }
        override var end: UITextPosition { Position(NSMaxRange(range)) }
        override var isEmpty: Bool { range.length == 0 }
    }

    private var composition = ""
    private var contents: NSString { composition as NSString }
    private var selection = NSRange(location: 0, length: 0)
    weak var inputDelegate: (any UITextInputDelegate)?
    lazy var tokenizer: any UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    var markedTextStyle: [NSAttributedString.Key: Any]?
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }

    func focus(_ wanted: Bool) {
        guard keyboardWanted != wanted else { return }
        keyboardWanted = wanted
        Task { [weak self] in self?.applyFocus() }
    }

    private func applyFocus() {
        guard window != nil else { return }
        if keyboardWanted {
            if !isFirstResponder { _ = becomeFirstResponder() }
        } else if isFirstResponder {
            _ = resignFirstResponder()
        }
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        input.handle(.focusLost)
        resetComposition()
        keyboardWanted = false
        Task { [weak self] in
            guard let self, !self.isFirstResponder else { return }
            self.keyboardHidden?()
        }
        return true
    }

    func syncComposition(_ text: String?) {
        if composition != (text ?? "") {
            composition = text ?? ""
            selection = clamp(selection)
        }
    }

    private func resetComposition() {
        composition = ""
        selection = NSRange(location: 0, length: 0)
    }

    func insertText(_ text: String) {
        guard isFirstResponder else { return }
        input.handle(.edit(.commit(text)))
        resetComposition()
    }

    func deleteBackward() {
        guard isFirstResponder else { return }
        if !composition.isEmpty {
            let span = selection.length == 0 && selection.location > 0
                ? contents.rangeOfComposedCharacterSequence(at: selection.location - 1) : selection
            composition = contents.replacingCharacters(in: span, with: "")
            selection = NSRange(location: span.location, length: 0)
            input.handle(.edit(.compose(composition)))
        } else {
            input.handle(.edit(.delete(before: 1, after: 0, unit: .scalar)))
        }
    }

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        guard isFirstResponder else { return }
        composition = markedText ?? ""
        selection = clamp(selectedRange)
        input.handle(.edit(.compose(composition)))
    }

    func unmarkText() {
        guard isFirstResponder, !composition.isEmpty else { return }
        input.handle(.edit(.finish))
        resetComposition()
    }

    func insertDictationResult(_ result: [UIDictationPhrase]) { insertText(result.map(\.text).joined()) }

    func replace(_ range: UITextRange, withText text: String) {
        guard isFirstResponder else { return }
        insertText(contents.replacingCharacters(in: bounds(of: range), with: text))
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for press in presses {
            guard let key = press.key, key.modifierFlags.intersection([.command, .control, .alternate]).isEmpty,
                  let special = Self.special(key.keyCode) else { rest.insert(press); continue }
            if special == .backspace && !composition.isEmpty { deleteBackward() }
            else {
                input.handle(.edit(.keyDown(special)))
                if special == .enter { resetComposition() }
            }
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    private static func special(_ code: UIKeyboardHIDUsage) -> SpecialKey? {
        switch code {
        case .keyboardReturnOrEnter, .keypadEnter: .enter
        case .keyboardDeleteOrBackspace: .backspace
        case .keyboardDeleteForward: .delete
        case .keyboardEscape: .escape
        case .keyboardTab: .tab
        case .keyboardLeftArrow: .left
        case .keyboardRightArrow: .right
        case .keyboardUpArrow: .up
        case .keyboardDownArrow: .down
        default: nil
        }
    }

    // UIKit can select and replace the provisional text. The Machine owns the rest.
    private func clamp(_ range: NSRange) -> NSRange {
        let start = min(contents.length, max(0, range.location))
        return NSRange(location: start, length: min(contents.length - start, max(0, range.length)))
    }

    private func index(_ position: UITextPosition) -> Int {
        min(contents.length, max(0, (position as? Position)?.index ?? 0))
    }

    private func bounds(of range: UITextRange) -> NSRange {
        let start = index(range.start), end = index(range.end)
        return NSRange(location: min(start, end), length: abs(end - start))
    }

    var selectedTextRange: UITextRange? {
        get { Span(selection) }
        set { if let newValue { selection = bounds(of: newValue) } }
    }
    var markedTextRange: UITextRange? {
        contents.length == 0 ? nil : Span(NSRange(location: 0, length: contents.length))
    }
    var beginningOfDocument: UITextPosition { Position(0) }
    var endOfDocument: UITextPosition { Position(contents.length) }

    func text(in range: UITextRange) -> String? { contents.substring(with: bounds(of: range)) }
    func textRange(from: UITextPosition, to: UITextPosition) -> UITextRange? {
        let start = index(from), end = index(to)
        return Span(NSRange(location: min(start, end), length: abs(end - start)))
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        let (target, invalid) = index(position).addingReportingOverflow(offset)
        return !invalid && (0...contents.length).contains(target) ? Position(target) : nil
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        let distance = direction == .left || direction == .up ? 0.subtractingReportingOverflow(offset) : (offset, false)
        return distance.1 ? nil : self.position(from: position, offset: distance.0)
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let start = index(position), end = index(other)
        return start < end ? .orderedAscending : start > end ? .orderedDescending : .orderedSame
    }

    func offset(from: UITextPosition, to: UITextPosition) -> Int { index(to) - index(from) }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        direction == .left || direction == .up ? range.start : range.end
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        let start = index(position)
        let end = direction == .left || direction == .up ? 0 : contents.length
        return textRange(from: position, to: Position(start == end ? start : start + (end < start ? -1 : 1)))
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .natural }
    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}
    func firstRect(for range: UITextRange) -> CGRect { caretRect(for: range.start) }
    func caretRect(for position: UITextPosition) -> CGRect { CGRect(x: 12, y: bounds.maxY - 24, width: 2, height: 24) }
    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
    func closestPosition(to point: CGPoint) -> UITextPosition? { endOfDocument }
    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }
    func characterRange(at point: CGPoint) -> UITextRange? { markedTextRange }
}
