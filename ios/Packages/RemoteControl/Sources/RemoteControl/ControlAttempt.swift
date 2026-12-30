import RemoteScreen

/// Retain in the visit across view recreation. Only admission waits for the writer.
/// All view callbacks, including lifecycle changes, update the control synchronously.
@MainActor
public final class ControlAttempt: Redacted {
    private let screen: RemoteScreen
    private let control: RemoteControl
    private var pending: [RemoteInput] = []
    private var sender: Task<Void, Never>?
    private var ended = false

    public var viewport: Viewport { control.viewport }

    public init(screen: RemoteScreen, viewport: Viewport, touchSlop: Double = 8) {
        self.screen = screen
        control = RemoteControl(screen: screen, viewport: viewport, touchSlop: touchSlop)
    }

    /// Returns the number of unmapped controls. Never replay a callback.
    @discardableResult
    public func handle(_ event: ControlEvent) -> Int {
        guard !ended else { return 0 }
        let result = control.handle(event)
        switch event {
        case .closed, .background, .leave:
            ended = true
            pending.removeAll()
            // Closing the screen wakes admission with the actual reason. Cancelling
            // the sender here would race that reason and turn it into .cancelled.
            if result.end != nil { Task { await result.send() } }
        default:
            if !result.inputs.isEmpty {
                pending.append(contentsOf: result.inputs)
                if sender == nil { sender = Task { await drain() } }
            }
        }
        return result.unsupportedCount
    }

    /// Explicit cancellation of the attempt, never a view's disappearance.
    public func cancelSending() {
        guard !ended else { return }
        handle(.closed)
        sender?.cancel()
        Task { await screen.cancel() }
    }

    private func drain() async {
        defer { sender = nil }
        while !ended && !pending.isEmpty {
            let batch = pending
            pending = []
            guard await screen.admit(batch) else {
                handle(.closed)
                return
            }
        }
    }
}
