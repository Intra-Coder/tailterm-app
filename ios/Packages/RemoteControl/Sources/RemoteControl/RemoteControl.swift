import RemoteScreen

protocol Redacted: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}

extension Redacted {
    public var description: String { "<redacted>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public enum ControlEvent: Sendable, Redacted {
    case resize(width: Double, height: Double)
    case frame(width: Int, height: Int)
    case down(Int, Point, pointer: Bool = false), move(Int, Point), up(Int, Point)
    case hover(Point?), tick(seconds: Double), cancel
    case scroll(Int16, at: Point? = nil)
    case scrollPoints(Double, at: Point? = nil, inertia: Bool = false), scrollEnded
    case zoom(by: Double, around: Point? = nil), pan(by: Point)
    /// Optional monotonic milliseconds for replay. Use the same time base throughout an attempt.
    case edit(Edit, at: UInt64? = nil)
    case focusLost, inactive, active, background, leave, closed
}

enum PendingEdit: Sendable {
    case insert(Unicode.Scalar), backspace
}

/// Consume in order in the originating attempt's event loop. No second queue.
public struct ControlResult: Sendable, Redacted {
    public enum End: Sendable { case background, leave }
    fileprivate let screen: RemoteScreen
    public internal(set) var end: End?
    public internal(set) var inputs: [RemoteInput] = []
    public internal(set) var unsupportedCount = 0
    var text: [(pressedAt: Int, edit: PendingEdit)] = []
    var discardedComposition = ""

    public func send() async {
        if !inputs.isEmpty {
            _ = await screen.admit(inputs, waitForSpace: end == nil)
        }
        switch end {
        case .background: await screen.background()
        case .leave: await screen.close()
        case nil: break
        }
    }

    mutating func pointer(_ p: Pixel, _ buttons: UInt8) {
        inputs.append(.pointer(x: p.x, y: p.y, buttons: buttons))
    }

    mutating func tap(_ code: UInt32, scalar: Unicode.Scalar? = nil) {
        switch code {
        case SpecialKey.enter.rawValue: text.append((inputs.count, .insert("\n")))
        case SpecialKey.backspace.rawValue: text.append((inputs.count, .backspace))
        default: if let scalar { text.append((inputs.count, .insert(scalar))) }
        }
        inputs.append(.key(keysym: code, pressed: true))
        inputs.append(.key(keysym: code, pressed: false))
    }
}

/// One instance per displayed attempt. Capture this instance in its callbacks, never rebind it.
public final class RemoteControl: Redacted {
    private let screen: RemoteScreen
    private var gestures: Gestures
    private var keyboard = Keyboard()
    private var active = true
    private var ended = false
    public var viewport: Viewport { gestures.viewport }
    var composition: String? { keyboard.composition }

    public init(screen: RemoteScreen, viewport: Viewport, touchSlop: Double = 8) {
        self.screen = screen
        gestures = Gestures(viewport: viewport, slop: touchSlop)
    }

    public func handle(_ event: ControlEvent) -> ControlResult {
        var result = ControlResult(screen: screen)
        guard !ended else { return result }
        switch event {
        case .closed, .background, .leave:
            ended = true
            result.discardedComposition = keyboard.composition ?? ""
            keyboard = Keyboard()
            // A terminal notification means the link has already gone away.
            if case .closed = event {
                gestures.reset()
            } else {
                gestures.cancel(&result)
                if case .background = event { result.end = .background } else { result.end = .leave }
            }
        case .active: active = true
        case .inactive, .focusLost:
            if case .inactive = event { active = false }
            gestures.cancel(&result)
            result.discardedComposition = keyboard.composition ?? ""
            keyboard.clearComposition()
        case .resize(let w, let h):
            gestures.layout(viewport.resized(width: w, height: h), &result)
        case .frame(let w, let h):
            if (w != viewport.frameWidth || h != viewport.frameHeight),
               let next = Viewport(frameWidth: w, frameHeight: h, width: viewport.width, height: viewport.height) {
                gestures.layout(next, &result)
            }
        case .edit(let edit, let time):
            if active { keyboard.apply(edit, at: time, to: &result) }
        default:
            if active { gestures.handle(event, &result) }
        }
        return result
    }
}
