import CoreText
import Shell
import SwiftUI
import TerminalInput
import UIKit

/// Draws one Session and gives it what the owner types and points at. It holds no output, and it can
/// come and go. The emulator has no way to the clipboard from here.
struct TerminalSurface: UIViewRepresentable {
    let live: LiveSession
    let window: SceneID
    /// 12 points in the text size of the system.
    let letter: Double
    /// What a banner takes from the terminal for a while.
    let covered: CGFloat
    var openFiles: (() -> Void)? = nil

    func makeUIView(context: Context) -> TerminalCanvas { TerminalCanvas(live, window: window) }
    func updateUIView(_ canvas: TerminalCanvas, context: Context) {
        canvas.covered = covered
        canvas.openFiles = openFiles
        canvas.follow(letter: letter)
    }
    static func dismantleUIView(_ canvas: TerminalCanvas, coordinator: ()) { canvas.stop() }
}

final class TerminalCanvas: UIView {
    let live: LiveSession
    let place: SceneID
    var input: TerminalInput { live.input }
    weak var inputDelegate: (any UITextInputDelegate)?
    lazy var tokenizer: any UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    var markedTextStyle: [NSAttributedString.Key: Any]?
    /// Who composed the provisional text. A keyboard, for sure, if it came between a recording and its result.
    enum Marker { case unknown, dictation, keyboard }
    var marker = Marker.unknown
    /// The recording ended, and its result is on the way.
    var recorded = false {
        didSet {
            expecting?.cancel()
            expecting = !recorded ? nil : Task { [weak self, patience] in
                try? await Task.sleep(for: patience)
                if Task.isCancelled { return }
                self?.expecting = nil
                self?.fitKeyboard()
            }
            leftDictation = !isDictating()
            if !recorded {
                provisional = nil
                fitKeyboard()
            }
        }
    }
    /// The mode was something else since the recording ended: a dictation after that is another one.
    private(set) var leftDictation = false
    /// What a dictation showed when its recording ended. If it went out meanwhile, its result is not sent again.
    var provisional: String?
    /// The system does not always say that no result comes. The keyboard waits for one only so long.
    var patience = Duration.seconds(10)
    private var expecting: Task<Void, Never>?
    /// Only a test puts something else here.
    lazy var hasHardwareKeyboard: @MainActor () -> Bool = { HardwareKeyboard.shared.isConnected }
    /// What the system says of the keyboard. Only a test puts something else here.
    lazy var isDictating: @MainActor () -> Bool = { [weak self] in self?.textInputMode?.primaryLanguage == "dictation" }
    /// While the system changes the provisional text by itself.
    var isFromSystem = false
    private var lastMarked: String?

    private var font = CellFont(size: 12)
    private var measured: Shell.Grid?
    private var settling: Task<Void, Never>?
    private var gliding: Task<Void, Never>?
    private var selectionScrolling: Task<Void, Never>?
    private var selectionTravel: (target: CGPoint, edge: Int)?
    var openFiles: (() -> Void)?
    private var repeating: (key: UIKeyboardHIDUsage, task: Task<Void, Never>)?
    private var held: Set<UIKeyboardHIDUsage> = []
    private var rightOption = false
    private var shifts: Set<UIKeyboardHIDUsage> = []
    private var selectingDrag = false
    private var opened = false, focusing = false
    /// The last row with text, as last drawn. Only without a cursor.
    private var lastText = 0
    /// Not part of the size that the Machine knows: the rows stay, and move up under a banner.
    var covered = CGFloat(0)
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)
    private var reopenMenuAt: CGPoint?
    private let handles = [SelectionHandle(.start), SelectionHandle(.end)]
    /// Where the pointer went down. A drag begins only some points later.
    private var pressedAt = CGPoint.zero
    /// From the finger to the letter that its handle holds.
    private var grip = CGVector.zero
    private struct Shape: Equatable { let size: CGSize, orientation: UIInterfaceOrientation? }
    private var shape: Shape?
    /// The window turned, and nobody has asked for the keyboard since.
    private var turned = false
    private(set) var fitting: Task<Void, Never>?
    /// Only a test puts something else here.
    lazy var askKeyboard: @MainActor () -> Void = { [weak self] in self?.reloadInputViews() }
    /// The keyboard went away and left the focus here.
    private var keyboardLeft = false
    /// Once somebody puts the keyboard of an iPad away with its own key, only a touch that the system's own text
    /// interaction receives brings it back, not a request of the app. It is here only for that while.
    private(set) var systemTouch: UITextInteraction?
    static let inset = CGFloat(8)

    init(_ live: LiveSession, window: SceneID) {
        self.live = live
        place = window
        super.init(frame: .zero)
        backgroundColor = SessionScheme.background
        isOpaque = true
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityIdentifier = "session-terminal"
        accessibilityLabel = "Terminal de \(live.machine.name)"
        // Text only. A link is not text, and nothing here opens one.
        pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: ["public.plain-text"])
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        addInteraction(editMenu)
        addGestures()
        live.canvas = self
        for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(sceneChanged), name: name, object: nil)
        }
        for (name, action) in [(UIResponder.keyboardDidShowNotification, #selector(keyboardCame)),
                               (UIResponder.keyboardDidHideNotification, #selector(keyboardWent)),
                               (UITextInputMode.currentInputModeDidChangeNotification, #selector(modeChanged))] {
            NotificationCenter.default.addObserver(self, selector: action, name: name, object: nil)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func stop() {
        if live.canvas === self {
            live.canvas = nil
            live.setVisible(false)
        }
        settling?.cancel()
        stopSelectionTravel()
        gliding?.cancel()
        fitting?.cancel()
        stopRepeating()
    }

    /// Something that the terminal shows has changed.
    func refresh() {
        if font.size != input.font.size { setNeedsLayout() }
        setNeedsDisplay()
        placeHandles()
        if input.selection == nil { stopSelectionTravel() }
        guard input.markedText != lastMarked else { return }
        lastMarked = input.markedText
        if lastMarked == nil { fitKeyboard() }
        if isFromSystem { return }
        // A key of the app or another window ended the composition. The keyboard would still send all of it.
        tellKeyboard()
    }

    func tellKeyboard() {
        inputDelegate?.textWillChange(self)
        inputDelegate?.textDidChange(self)
    }

    /// Something that the page shows has changed.
    func follow(letter: Double? = nil) {
        if let letter {
            var font = input.font
            font.follow(letter)
            if font != input.font { input.font = font }
        }
        setNeedsLayout()
        setNeedsDisplay()
        show()
        settleFocus()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopSelectionTravel()
            if live.canvas === self { live.setVisible(false) }
        }
        show()
        settleFocus()
    }

    private func show() {
        guard live.canvas === self, live.holder == place, let scene = window?.windowScene else { return }
        live.scene = scene
        live.setVisible(scene.activationState == .foregroundActive)
    }

    private var mustClose: Bool { isFirstResponder && !canBecomeFirstResponder }
    /// The keyboard opens by itself once, when this window has the Session.
    private var mustOpen: Bool {
        !opened && live.canvas === self && live.holder == place && window != nil && live.status.canWrite && !live.isCovered
    }

    /// Somebody writes in another field of this window, such as the search of the list. The rest of the word is not
    /// for the Machine. A sheet is not under the root, and its field may keep the focus while it closes.
    private var isFieldInUse: Bool {
        func has(_ view: UIView) -> Bool {
            (view.isFirstResponder && view is any UITextInput && !(view is TerminalCanvas)) || view.subviews.contains(where: has)
        }
        return (window?.rootViewController?.view).map(has) ?? false
    }

    /// Never inside an update of the page. There UIKit asks SwiftUI who may have the focus, SwiftUI
    /// needs the update that is still running to answer, and the app never comes back.
    func settleFocus() {
        guard !focusing, mustClose || mustOpen else { return }
        focusing = true
        Task {
            focusing = false
            if mustClose { _ = resignFirstResponder() } else if mustOpen {
                // Then it opens with a tap, and not by itself when that field is done.
                opened = isFieldInUse || becomeFirstResponder()
            }
        }
    }

    @objc private func sceneChanged(_ note: Notification) {
        guard live.canvas === self, live.holder == place, let scene = window?.windowScene, note.object as? UIScene === scene else { return }
        live.setVisible(note.name == UIScene.didActivateNotification)
    }

    // MARK: Size

    @objc private func keyboardCame() {
        keyboardLeft = false
        dropSystemTouch()
        fitKeyboard()
    }

    @objc private func keyboardWent() {
        keyboardLeft = isFirstResponder
        guard keyboardLeft, systemTouch == nil, !hasHardwareKeyboard() else { return }
        let touch = UITextInteraction(for: .editable)
        touch.textInput = self
        touch.delegate = self
        addInteraction(touch)
        systemTouch = touch
    }

    private func dropSystemTouch() {
        if let systemTouch { removeInteraction(systemTouch) }
        systemTouch = nil
    }

    @objc private func modeChanged() {
        if !isDictating() { leftDictation = true }
        // Another dictation begins, and the one before it gave nothing.
        if isDictating(), recorded, leftDictation { recorded = false } else { fitKeyboard() }
    }

    /// After an iPad turns, the system says that the keyboard is 17 points lower than where it draws it, until
    /// somebody asks for the keyboard again. That neither closes it nor takes the focus, but it would end what is
    /// being composed or dictated.
    private func fitKeyboard(after settled: Duration = .milliseconds(300)) {
        noteTurn()
        guard turned, isFirstResponder, traitCollection.userInterfaceIdiom == .pad else { return }
        fitting?.cancel()
        fitting = Task { [weak self] in
            // The keyboard comes back a moment before the turn is over.
            try? await Task.sleep(for: settled)
            guard !Task.isCancelled, let self, self.isFirstResponder, self.input.markedText == nil, !self.isDictating(), self.expecting == nil else { return }
            self.turned = false
            self.askKeyboard()
        }
    }

    /// Two turns count too, although they end where they began.
    @discardableResult
    private func noteTurn() -> Bool {
        guard let window else { return false }
        let now = Shape(size: window.bounds.size, orientation: window.windowScene?.effectiveGeometry.interfaceOrientation)
        defer { shape = now }
        guard let shape, shape != now else { return false }
        turned = true
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The keyboard may have come before the new size. If it comes after it, it is the one that counts.
        if noteTurn() { fitKeyboard(after: .seconds(1)) }
        if font.size != input.font.size { font = CellFont(size: input.font.size) }
        placeHandles()
        let columns = max(2, Int((bounds.width - 2 * Self.inset) / font.width))
        let rows = max(1, Int((bounds.height + covered) / font.height))
        guard bounds.width > 40, bounds.height > font.height else { return }
        let grid = Shell.Grid(columns: columns, rows: rows, widthPixels: Int(font.width * CGFloat(columns) * traitCollection.displayScale),
                              heightPixels: Int(font.height * CGFloat(rows) * traitCollection.displayScale))
        guard grid != measured else { return }
        settling?.cancel()
        // The first size goes at once. Then a keyboard that slides or a window being dragged settles first.
        let first = measured == nil
        measured = grid
        if first { return live.resize(grid) }
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { self?.live.resize(grid) }
        }
    }

    /// How far the rows are up while they do not fit. The cursor stays in sight, or else the last text:
    /// there is no cursor after the end, and the rows under the last output are empty.
    private var offset: CGFloat {
        let spare = CGFloat(input.rows) * font.height - bounds.height
        guard spare > 0 else { return 0 }
        let bottom = CGFloat((input.cursor?.row ?? lastText) + 1) * font.height
        return min(spare, max(0, bottom - bounds.height))
    }

    func cell(at point: CGPoint) -> Cell {
        Cell(max(0, min(input.columns - 1, Int((point.x - Self.inset) / font.width))),
             max(0, min(input.rows - 1, Int((point.y + offset) / font.height))))
    }

    func frame(of cell: Cell, width: Int = 1) -> CGRect {
        CGRect(x: Self.inset + CGFloat(cell.column) * font.width, y: CGFloat(cell.row) * font.height - offset,
               width: CGFloat(width) * font.width, height: font.height)
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if input.cursor == nil {
            lastText = (0..<input.rows).last { input.visibleLine($0)?.text.contains { $0 != " " } == true } ?? 0
        }
        context.setFillColor(SessionScheme.background.cgColor)
        context.fill(rect)
        let top = input.firstVisibleRow
        let selected = input.selection?.range
        for (row, runs) in input.visibleRuns().enumerated() {
            for run in runs { drawBackground(run, row, context) }
            if let selected, (selected.lowerBound.row...selected.upperBound.row).contains(top + row) {
                let from = top + row == selected.lowerBound.row ? selected.lowerBound.column : 0
                let to = top + row == selected.upperBound.row ? selected.upperBound.column : input.columns - 1
                context.setFillColor(SessionScheme.accent.withAlphaComponent(0.35).cgColor)
                context.fill(frame(of: Cell(from, row), width: max(1, to - from + 1)))
            }
            for run in runs where !run.style.contains(.hidden) { drawText(run, row, context) }
        }
        drawCursor(context)
    }

    private func colours(_ run: TextRun) -> (text: UIColor, background: UIColor) {
        let text = SessionScheme.color(run.foreground, standard: SessionScheme.foreground)
        let background = SessionScheme.color(run.background, standard: SessionScheme.background)
        return run.style.contains(.inverse) ? (background, text) : (text, background)
    }

    private func drawBackground(_ run: TextRun, _ row: Int, _ context: CGContext) {
        guard run.background != .standard || run.style.contains(.inverse) else { return }
        context.setFillColor(colours(run).background.cgColor)
        context.fill(frame(of: Cell(run.column, row), width: run.width).integral)
    }

    private func drawText(_ run: TextRun, _ row: Int, _ context: CGContext) {
        let area = frame(of: Cell(run.column, row), width: run.width)
        var colour = colours(run).text
        if run.style.contains(.dim) { colour = colour.withAlphaComponent(0.6) }
        if run.text.contains(where: { $0 != " " }) {
            font.draw(run.text, at: CGPoint(x: area.minX, y: area.minY + font.ascent), colour,
                      bold: run.style.contains(.bold), italic: run.style.contains(.italic), in: context)
        }
        context.setFillColor(colour.cgColor)
        if run.style.contains(.underline) {
            context.fill(CGRect(x: area.minX, y: area.minY + font.ascent + 1.5, width: area.width, height: 1))
        }
        if run.style.contains(.struck) {
            context.fill(CGRect(x: area.minX, y: area.midY, width: area.width, height: 1))
        }
    }

    private func drawCursor(_ context: CGContext) {
        guard let cursor = input.cursor else { return }
        let area = frame(of: cursor)
        if let marked = input.markedText, !marked.isEmpty {
            // Provisional text is only here. The Machine gets it when the composition ends.
            let columns = marked.reduce(0) { $0 + ($1.unicodeScalars.first.map { $0.value >= 0x1100 } == true ? 2 : 1) }
            let whole = frame(of: cursor, width: columns)
            context.setFillColor(SessionScheme.key.cgColor)
            context.fill(whole)
            font.draw(marked, at: CGPoint(x: whole.minX, y: whole.minY + font.ascent), SessionScheme.barText,
                      bold: false, italic: false, in: context)
            context.setFillColor(SessionScheme.accent.cgColor)
            context.fill(CGRect(x: whole.minX, y: whole.maxY - 1.5, width: whole.width, height: 1.5))
        } else if isFirstResponder {
            context.setFillColor(SessionScheme.foreground.withAlphaComponent(0.6).cgColor)
            context.fill(area)
        } else {
            context.setStrokeColor(SessionScheme.foreground.cgColor)
            context.stroke(area.insetBy(dx: 0.5, dy: 0.5), width: 1)
        }
    }

    // MARK: Focus and physical keyboard

    /// The keyboard stays through a visit to the background, and closes at the end.
    override var canBecomeFirstResponder: Bool { live.holder == place && !live.hasEnded }

    /// Only a change goes to the page, which would otherwise be updated for nothing.
    private func noteKeyboard() {
        if live.showsKeyboard != isFirstResponder { live.showsKeyboard = isFirstResponder }
    }

    override func becomeFirstResponder() -> Bool {
        let done = super.becomeFirstResponder()
        noteKeyboard()
        if done { fitKeyboard() }
        setNeedsDisplay()
        return done
    }

    override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        if done { dropSystemTouch() }
        noteKeyboard()
        stopRepeating()
        rightOption = false
        shifts.removeAll()
        // The question about a paste takes the focus too, and must stay open. What was being composed comes after it.
        if done, input.canWrite { live.send(input.pending == nil ? .lostFocus : .unmark, in: place) }
        setNeedsDisplay()
        return done
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { press in
            guard let key = press.key else { return true }
            if key.keyCode == .keyboardRightAlt { rightOption = true }
            if key.keyCode == .keyboardLeftShift || key.keyCode == .keyboardRightShift { shifts.insert(key.keyCode) }
            guard handle(key) else { return true }
            held.insert(key.keyCode)
            return false
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = released(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = released(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }

    private func released(_ presses: Set<UIPress>) -> Set<UIPress> {
        presses.filter { press in
            guard let key = press.key else { return true }
            if key.keyCode == .keyboardRightAlt { rightOption = false }
            shifts.remove(key.keyCode)
            if repeating?.key == key.keyCode { stopRepeating() }
            return held.remove(key.keyCode) == nil
        }
    }

    /// Text without Ctrl or Alt goes to the system, which knows the layout and its dead keys. The
    /// right Option is AltGr there too.
    private func handle(_ key: UIKey) -> Bool {
        guard !key.modifierFlags.contains(.command), input.markedText == nil else { return false }
        var modifiers: KeyStroke.Modifiers = []
        if key.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if key.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if key.modifierFlags.contains(.alternate), !rightOption { modifiers.insert(.alt) }
        let event: InputEvent
        if let special = Self.keys[key.keyCode] {
            event = .key(special, modifiers)
        } else if key.keyCode == .keyboardDeleteOrBackspace, !modifiers.isDisjoint(with: [.control, .alt]) {
            event = .key(.backspace, modifiers)
        } else if !modifiers.isDisjoint(with: [.control, .alt]), !key.charactersIgnoringModifiers.isEmpty,
                  !key.charactersIgnoringModifiers.hasPrefix("UIKeyInput") {
            event = .text(key.charactersIgnoringModifiers, modifiers)
        } else { return false }
        let purpose = live.purpose(of: event)
        live.send(event, in: place)
        repeatKey(key.keyCode, event, purpose)
        return true
    }

    private func repeatKey(_ key: UIKeyboardHIDUsage, _ event: InputEvent, _ purpose: LiveSession.Purpose) {
        stopRepeating()
        repeating = (key, Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            while !Task.isCancelled {
                // A composition that began meanwhile is not what an Esc was pressed for.
                guard let self, self.input.markedText == nil, self.live.purpose(of: event) == purpose else { return }
                self.live.send(event, in: self.place)
                try? await Task.sleep(for: .milliseconds(50))
            }
        })
    }

    func stopRepeating() {
        repeating?.task.cancel()
        repeating = nil
    }

    private static let keys: [UIKeyboardHIDUsage: KeyStroke.Key] = [
        .keyboardReturnOrEnter: .enter, .keyboardTab: .tab, .keyboardEscape: .escape,
        .keyboardUpArrow: .up, .keyboardDownArrow: .down, .keyboardLeftArrow: .left, .keyboardRightArrow: .right,
        .keyboardHome: .home, .keyboardEnd: .end, .keyboardPageUp: .pageUp, .keyboardPageDown: .pageDown,
        .keyboardInsert: .insert, .keyboardDeleteForward: .delete,
        .keyboardF1: .f1, .keyboardF2: .f2, .keyboardF3: .f3, .keyboardF4: .f4, .keyboardF5: .f5, .keyboardF6: .f6,
        .keyboardF7: .f7, .keyboardF8: .f8, .keyboardF9: .f9, .keyboardF10: .f10, .keyboardF11: .f11, .keyboardF12: .f12,
        .keypad0: .pad(.zero), .keypad1: .pad(.one), .keypad2: .pad(.two), .keypad3: .pad(.three), .keypad4: .pad(.four),
        .keypad5: .pad(.five), .keypad6: .pad(.six), .keypad7: .pad(.seven), .keypad8: .pad(.eight), .keypad9: .pad(.nine),
        .keypadAsterisk: .pad(.multiply), .keypadPlus: .pad(.add), .keypadComma: .pad(.comma), .keypadHyphen: .pad(.subtract),
        .keypadPeriod: .pad(.decimal), .keypadSlash: .pad(.divide), .keypadEnter: .pad(.enter), .keypadEqualSign: .pad(.equal),
    ]

    override var keyCommands: [UIKeyCommand]? {
        [command("Aumentar fonte", "+", #selector(growFont)), command("Aumentar fonte", "=", #selector(growFont)),
         command("Diminuir fonte", "-", #selector(shrinkFont)), command("Fonte original", "0", #selector(resetFont)),
         command("Esc", ".", #selector(sendEscape)),
         command("Ir para o fim", UIKeyCommand.inputDownArrow, #selector(goToEnd))]
    }

    private func command(_ title: String, _ key: String, _ action: Selector) -> UIKeyCommand {
        let command = UIKeyCommand(title: title, action: action, input: key, modifierFlags: .command)
        command.wantsPriorityOverSystemBehavior = true
        return command
    }

    @objc private func growFont() { live.resizeFont { $0.larger() } }
    @objc private func shrinkFont() { live.resizeFont { $0.smaller() } }
    @objc private func resetFont() { live.resizeFont { $0.reset() } }
    @objc private func sendEscape() { live.send(.key(.escape), in: place) }
    @objc private func goToEnd() { input.toEnd() }

    // MARK: Copy and paste. Both only by a gesture of the owner.

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(copy(_:)): input.selection != nil
        case #selector(paste(_:)): live.status.canWrite && UIPasteboard.general.hasStrings
        case #selector(selectAll(_:)), #selector(resetFont): true
        case #selector(sendEscape): live.status.canWrite
        case #selector(growFont): live.status.canGrow
        case #selector(shrinkFont): live.status.canShrink
        case #selector(goToEnd): live.status.reading
        default: false
        }
    }

    override func copy(_ sender: Any?) { live.copyVisible() }
    override func selectAll(_ sender: Any?) { input.select(.all) }

    /// The first item that has text. A link alone has none.
    override func paste(_ sender: Any?) {
        live.paste(UIPasteboard.general.strings?.first, from: sender is UIKeyCommand ? .commandV : .view, in: place)
    }

    /// Text dropped here, for this window and before the next key, however long it takes to load.
    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first(where: { $0.hasItemConformingToTypeIdentifier("public.plain-text") }),
              let expected = live.drop(in: place) else { return }
        _ = provider.loadObject(ofClass: NSString.self) { value, _ in
            let text = value as? String
            Task { @MainActor in expected.arrive(text) }
        }
    }

    // MARK: Gestures

    private func addGestures() {
        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        drag.maximumNumberOfTouches = 1
        drag.allowedTouchTypes = [UITouch.TouchType.direct, .pencil].map { NSNumber(value: $0.rawValue) }
        drag.allowedScrollTypesMask = .all
        let point = UIPanGestureRecognizer(target: self, action: #selector(pointed))
        point.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
        tap.require(toFail: twice)
        twice.numberOfTapsRequired = 2
        let secondary = UITapGestureRecognizer(target: self, action: #selector(clicked))
        secondary.buttonMaskRequired = .secondary
        for gesture in [drag, point, twice, secondary, tap,
                        UILongPressGestureRecognizer(target: self, action: #selector(pressed)),
                        UIPinchGestureRecognizer(target: self, action: #selector(pinched))] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
        for handle in handles {
            let drag = UIPanGestureRecognizer(target: self, action: #selector(movedHandle))
            drag.delegate = self
            handle.addGestureRecognizer(drag)
            addSubview(handle)
        }
    }

    // MARK: Handles of the selection

    /// The part of an end that is in sight.
    private func area(of end: Cell) -> CGRect? {
        let row = end.row - input.firstVisibleRow
        guard (0..<input.rows).contains(row) else { return nil }
        let area = frame(of: Cell(end.column, row))
        return area.maxY > 0 && area.minY < bounds.height ? area : nil
    }

    private func placeHandles() {
        let range = input.selection?.range
        for handle in handles {
            handle.place(range.flatMap { area(of: handle.end == .start ? $0.lowerBound : $0.upperBound) }, in: bounds)
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        let end = SelectionHandles.hit(point, start: handles[0].knob, end: handles[1].knob, in: bounds)
        return handles.first { $0.end == end } ?? hit
    }

    @objc private func movedHandle(_ gesture: UIPanGestureRecognizer) {
        guard let handle = gesture.view as? SelectionHandle else { return }
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            gliding?.cancel()
            editMenu.dismissMenu()
            grip = CGVector(dx: handle.letter.midX - handle.pressedAt.x, dy: handle.letter.midY - handle.pressedAt.y)
            input.grab(handle.end)
        case .changed, .ended: break
        default: return stopSelectionTravel()
        }
        let target = CGPoint(x: point.x + grip.dx, y: point.y + grip.dy)
        moveSelection(toward: target, at: point)
        finishSelectionGesture(gesture, at: point)
    }

    @objc private func tapped() {
        gliding?.cancel()
        editMenu.dismissMenu()
        if input.selection != nil { input.clearSelection() } else { _ = openKeyboard() }
    }

    /// Somebody asks for the keyboard. The focus may be here already with the keyboard closed, and right after a menu
    /// the system may refuse it, so it is asked for once more. Never later than that: nobody expects it then.
    private func openKeyboard() -> Bool {
        if isFirstResponder {
            if keyboardLeft, input.markedText == nil, !isDictating(), expecting == nil {
                keyboardLeft = false
                askKeyboard()
            }
            return true
        }
        if becomeFirstResponder() { return true }
        Task { if !live.isCovered, !isFieldInUse { _ = becomeFirstResponder() } }
        return false
    }

    @objc private func tappedTwice(_ gesture: UITapGestureRecognizer) {
        input.select(.word, at: cell(at: gesture.location(in: self)))
        showMenu(gesture.location(in: self))
    }

    @objc private func clicked(_ gesture: UITapGestureRecognizer) { showMenu(gesture.location(in: self)) }

    @objc private func pressed(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            gliding?.cancel()
            input.drag(.longPress, grid: cells)
            input.select(.word, at: cell(at: point))
            UISelectionFeedbackGenerator().selectionChanged()
        // The first word stays where its text goes, whatever the Machine sends meanwhile.
        case .changed, .ended:
            moveSelection(toward: point, at: point)
            finishSelectionGesture(gesture, at: point)
        default: stopSelectionTravel()
        }
    }

    /// A mouse or trackpad drags a selection, as on a desktop.
    @objc private func pointed(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            gliding?.cancel()
            editMenu.dismissMenu()
            input.select(.character, at: cell(at: pressedAt), through: cell(at: point))
            moveSelection(toward: point, at: point)
        case .changed, .ended:
            moveSelection(toward: point, at: point)
            finishSelectionGesture(gesture, at: point)
        default: stopSelectionTravel()
        }
    }

    private func finishSelectionGesture(_ gesture: UIGestureRecognizer, at point: CGPoint) {
        guard gesture.state == .ended else { return }
        stopSelectionTravel()
        if input.selection != nil { showMenu(point) }
    }

    private func moveSelection(toward target: CGPoint, at finger: CGPoint) {
        let margin = min(22, bounds.height / 4)
        let edge = finger.y <= margin ? 1 : finger.y >= bounds.height - margin ? -1 : 0
        input.extendSelection(to: cell(at: target))
        guard edge != 0 else { return stopSelectionTravel() }
        selectionTravel = (target, edge)
        guard selectionScrolling == nil else { return }
        selectionScrolling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, let self else { return }
                guard self.live.holder == self.place, self.window != nil, self.input.selection != nil,
                      let travel = self.selectionTravel else { return self.stopSelectionTravel() }
                self.input.extendSelection(to: self.cell(at: travel.target), scrolling: travel.edge)
            }
        }
    }

    private func stopSelectionTravel() {
        selectionScrolling?.cancel()
        selectionScrolling = nil
        selectionTravel = nil
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        if gesture.state == .began {
            stopSelectionTravel()
            input.drag(.pinch, grid: cells)
        }
        guard gesture.state == .changed || gesture.state == .ended else { return }
        input.font.pinch(gesture.scale)
        gesture.scale = 1
        setNeedsLayout()
    }

    private var cells: Shell.Grid {
        Shell.Grid(columns: input.columns, rows: input.rows, widthPixels: max(1, Int(font.width * CGFloat(input.columns))),
                   heightPixels: max(1, Int(font.height * CGFloat(input.rows))))
    }

    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        let moved = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        // The wheel of a program is input too.
        guard live.holder == place else { return }
        if gesture.state == .began {
            selectingDrag = gesture.numberOfTouches > 0 && !shifts.isEmpty
            if selectingDrag {
                gliding?.cancel()
                editMenu.dismissMenu()
                let start = CGPoint(x: point.x - moved.x, y: point.y - moved.y)
                input.select(.character, at: cell(at: start))
            }
        }
        if selectingDrag {
            switch gesture.state {
            case .began, .changed, .ended:
                moveSelection(toward: point, at: point)
                finishSelectionGesture(gesture, at: point)
            default: stopSelectionTravel()
            }
            return
        }
        func move(_ dx: CGFloat, _ dy: CGFloat) {
            input.drag(.move(x: point.x - Self.inset, y: point.y + offset, dx: dx, dy: dy), grid: cells)
        }
        switch gesture.state {
        case .began:
            gliding?.cancel()
            input.drag(.begin, grid: cells)
            move(moved.x, moved.y)
        case .changed: move(moved.x, moved.y)
        case .ended:
            let speed = gesture.velocity(in: self).y
            // Only over the history here. A program would get keys after the finger left.
            guard input.scrollsLocally, input.selection == nil, abs(speed) > 200, !UIAccessibility.isReduceMotionEnabled else {
                return input.drag(.end, grid: cells)
            }
            glide(speed, point)
        default: input.drag(.end, grid: cells)
        }
    }

    private func glide(_ speed: CGFloat, _ point: CGPoint) {
        gliding?.cancel()
        gliding = Task { [weak self] in
            var speed = Double(speed)
            while abs(speed) > 40 {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, let self, self.input.scrollsLocally, self.live.holder == self.place else { break }
                self.input.drag(.move(x: point.x, y: point.y, dx: 0, dy: speed * 0.016), grid: self.cells)
                speed *= 0.95
            }
            if let self, !Task.isCancelled { self.input.drag(.end, grid: self.cells) }
        }
    }

    func shareSelection() {
        guard let text = input.selectedText()?.text, let presenter = window?.rootViewController else { return }
        opened = true
        if isFirstResponder { _ = resignFirstResponder() }
        var front = presenter
        while let presented = front.presentedViewController { front = presented }
        let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = self
        let selection = selectionMenuArea
        sheet.popoverPresentationController?.sourceRect = selection.isNull ? bounds : selection
        front.present(sheet, animated: true)
    }

    private var selectionMenuArea: CGRect {
        let areas = handles.filter { $0.knob != nil }.map(\.letter)
        guard let first = areas.first, let last = areas.last else { return .null }
        if first.minY == last.minY { return first.union(last) }
        return CGRect(x: 0, y: first.minY, width: bounds.width, height: last.maxY - first.minY)
    }

    private func showMenu(_ point: CGPoint) {
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    // MARK: Accessibility

    private func line(_ row: Int) -> String {
        var text = input.visibleLine(row)?.text ?? ""
        while text.last == " " { text.removeLast() }
        return text
    }

    override var accessibilityValue: String? {
        get {
            var lines = (0..<input.rows).map(line)
            while lines.last?.isEmpty == true { lines.removeLast() }
            return lines.joined(separator: "\n")
        }
        set {}
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            var actions = [UIAccessibilityCustomAction(name: live.status.selecting ? "Copiar seleção" : "Copiar tela") { [weak live] _ in
                live?.copyVisible()
                return true
            }]
            if input.selectedText()?.text != nil {
                actions.append(UIAccessibilityCustomAction(name: "Compartilhar seleção") { [weak self] _ in
                    self?.shareSelection()
                    return true
                })
            }
            if live.status.reading {
                actions.append(UIAccessibilityCustomAction(name: "Ir para o fim") { [weak live] _ in
                    live?.input.toEnd()
                    return true
                })
            }
            return actions
        }
        set {}
    }

    override var accessibilityHint: String? {
        get {
            guard let selection = input.selection else { return nil }
            return selection.finished ? "Seleção finalizada" : "Seleção ativa"
        }
        set {}
    }

    override func accessibilityActivate() -> Bool { openKeyboard() }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let page = input.rows - 1
        guard direction == .up || direction == .down,
              live.scroll(rows: direction == .up ? -page : page, in: place) else { return false }
        UIAccessibility.post(notification: .pageScrolled, argument: line(0))
        return true
    }
}

extension TerminalCanvas: UITextInteractionDelegate {
    /// With a selection, the tap only puts it away. The one after it brings the keyboard.
    func interactionShouldBegin(_ interaction: UITextInteraction, at point: CGPoint) -> Bool { input.selection == nil }
}

extension TerminalCanvas: UIGestureRecognizerDelegate, @preconcurrency UIEditMenuInteractionDelegate {
    /// A touch on a handle moves only that end.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let handle = touch.view as? SelectionHandle {
            guard gesture.view === handle else { return false }
            handle.pressedAt = touch.location(in: self)
        } else if touch.type == .indirectPointer { pressedAt = touch.location(in: self) }
        return true
    }

    /// The system's touch, while it is here, answers together with those of the terminal. Those of the terminal stay
    /// one at a time among themselves, or a tap would undo what a press has just chosen.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        systemTouch != nil && other.name?.hasPrefix("UITextInteractionName") == true
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        let point = configuration.sourcePoint
        let paste = UIAction(title: "Colar", attributes: UIPasteboard.general.hasStrings ? [] : .disabled) { [weak self] _ in
            self?.paste(nil)
        }
        guard input.selection != nil else {
            var actions: [UIMenuElement] = [UIAction(title: "Copiar", attributes: .disabled) { _ in }]
            if live.status.canWrite { actions.append(paste) }
            actions.append(UIAction(title: "Copiar tela") { [weak self] _ in self?.live.copyVisible() })
            if let openFiles { actions.append(UIAction(title: "Arquivos") { _ in openFiles() }) }
            return UIMenu(children: actions)
        }
        let modes: [(String, SelectionMode)] = [
            ("Palavra", .word), ("Linha", .line), ("Só o visível", .visible), ("Tudo", .all),
        ]
        let selection = modes.map { title, mode in
            UIAction(title: title) { [weak self] _ in
                guard let self else { return }
                self.input.select(mode, around: self.cell(at: point))
                self.reopenMenuAt = point
            }
        }
        var actions: [UIMenuElement] = [UIAction(title: "Copiar") { [weak self] _ in self?.copy(nil) }]
        if live.status.canWrite { actions.append(paste) }
        actions.append(UIMenu(title: "Selecionar", children: selection))
        if input.selectedText()?.text != nil {
            actions.append(UIAction(title: "Compartilhar…") { [weak self] _ in self?.shareSelection() })
        }
        return UIMenu(children: actions)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
                             animator: any UIEditMenuInteractionAnimating) {
        animator.addCompletion { [weak self] in
            guard let self, let point = self.reopenMenuAt else { return }
            self.reopenMenuAt = nil
            if self.window != nil, self.input.selection != nil { self.showMenu(point) }
        }
    }

    /// The menu stays off the text that it is about, and off its handles.
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        selectionMenuArea.insetBy(dx: 0, dy: -SelectionHandle.radius * 2).intersection(bounds)
    }
}

/// One end of the selection. It draws a knob and a stem, and answers the finger in the whole of its frame.
private final class SelectionHandle: UIView {
    static let radius = CGFloat(5)
    let end: SelectionEnd
    /// The letter at this end and the middle of the knob, both in the terminal. No knob when out of sight.
    private(set) var letter = CGRect.zero
    private(set) var knob: CGPoint?
    /// Where the finger went down, in the terminal. The drag begins only some points later.
    var pressedAt = CGPoint.zero
    private let stem = UIView(), ball = UIView()

    init(_ end: SelectionEnd) {
        self.end = end
        super.init(frame: .zero)
        isHidden = true
        for part in [stem, ball] {
            part.backgroundColor = SessionScheme.accent
            part.isUserInteractionEnabled = false
            addSubview(part)
        }
        ball.layer.cornerRadius = Self.radius
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func place(_ letter: CGRect?, in bounds: CGRect) {
        isHidden = letter == nil
        guard let letter else { knob = nil; return }
        let radius = Self.radius
        let edge = end == .start ? letter.minX : letter.maxX
        // Whole in the first and in the last row too.
        let middle = CGPoint(x: min(max(edge, radius), bounds.width - radius),
                             y: min(max(end == .start ? letter.minY - radius : letter.maxY + radius, radius), bounds.height - radius))
        self.letter = letter
        knob = middle
        frame = SelectionHandles.target(middle, in: bounds)
        ball.frame = CGRect(x: middle.x - radius, y: middle.y - radius, width: 2 * radius, height: 2 * radius)
            .offsetBy(dx: -frame.minX, dy: -frame.minY)
        stem.frame = CGRect(x: edge - 1, y: letter.minY, width: 2, height: letter.height).offsetBy(dx: -frame.minX, dy: -frame.minY)
    }
}

extension TerminalCanvas: UIAccessibilityReadingContent {
    func accessibilityLineNumber(for point: CGPoint) -> Int { cell(at: point).row }
    func accessibilityContent(forLineNumber lineNumber: Int) -> String? { line(lineNumber) }
    func accessibilityFrame(forLineNumber lineNumber: Int) -> CGRect {
        UIAccessibility.convertToScreenCoordinates(frame(of: Cell(0, lineNumber), width: input.columns), in: self)
    }
    func accessibilityPageContent() -> String? { accessibilityValue }
}

/// One size of the bundled font. Each character is drawn in its own cell and never joins another.
@MainActor
private struct CellFont {
    let size: Double
    let width, height, ascent: CGFloat
    private let font: CTFont
    private let glyphs: [CGGlyph]

    init(size: Double) {
        self.size = size
        font = TerminalStyle.font.withSize(size) as CTFont
        ascent = CTFontGetAscent(font).rounded(.up)
        height = ascent + CTFontGetDescent(font).rounded(.up)
        var characters = (0..<UniChar(128)).map { $0 }
        var glyphs = [CGGlyph](repeating: 0, count: 128)
        CTFontGetGlyphsForCharacters(font, &characters, &glyphs, 128)
        self.glyphs = glyphs
        width = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs[48], nil, 1)
    }

    func draw(_ text: String, at origin: CGPoint, _ colour: UIColor, bold: Bool, italic: Bool, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: origin.x, y: origin.y)
        context.textMatrix = CGAffineTransform(a: 1, b: 0, c: italic ? 0.2 : 0, d: -1, tx: 0, ty: 0)
        context.setFillColor(colour.cgColor)
        if bold {
            context.setTextDrawingMode(.fillStroke)
            context.setStrokeColor(colour.cgColor)
            context.setLineWidth(size / 24)
        }
        if text.utf8.allSatisfy({ $0 < 128 }) {
            let row = text.utf8.map { glyphs[Int($0)] }
            let positions = row.indices.map { CGPoint(x: CGFloat($0) * width, y: 0) }
            CTFontDrawGlyphs(font, row, positions, row.count, context)
        } else {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour.cgColor,
            ]))
            CTLineDraw(line, context)
        }
    }
}
