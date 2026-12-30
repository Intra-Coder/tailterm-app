import Observation
@_spi(Control) import RemoteScreen

/// Retain in the visit across view recreation. Only admission waits for the writer.
/// All view callbacks, including lifecycle changes, update the control synchronously.
@Observable
@MainActor
public final class ControlAttempt: Redacted {
    private let screen: RemoteScreen
    private let control: RemoteControl
    private let progress = InputProgress()
    private let admit: @MainActor ([RemoteInput], InputProgress) async -> Bool
    @ObservationIgnored private var pending: [RemoteInput] = []
    private var sender: Task<Void, Never>?
    private var ended = false

    /// Includes the batch suspended in admit, until admission is confirmed.
    public var hasPendingInput: Bool { !ended && sender != nil }
    public private(set) var lastInputMayNotHaveReachedMachine = false

    public private(set) var viewport: Viewport

    public convenience init(screen: RemoteScreen, viewport: Viewport, touchSlop: Double = 8) {
        self.init(screen: screen, viewport: viewport, touchSlop: touchSlop) { batch, progress in
            await screen.admit(batch, tracking: progress)
        }
    }

    init(screen: RemoteScreen, viewport: Viewport, touchSlop: Double = 8,
         admit: @escaping @MainActor ([RemoteInput], InputProgress) async -> Bool) {
        self.admit = admit
        self.screen = screen
        self.viewport = viewport
        control = RemoteControl(screen: screen, viewport: viewport, touchSlop: touchSlop)
    }

    /// Returns the number of unmapped controls. Never replay a callback.
    @discardableResult
    public func handle(_ event: ControlEvent) -> Int {
        guard !ended else { return 0 }
        let result = control.handle(event)
        if viewport != control.viewport { viewport = control.viewport }
        switch event {
        case .closed, .background, .leave:
            if progress.hasUnwrittenTransitions { lastInputMayNotHaveReachedMachine = true }
            ended = true
            pending.removeAll()
            // Closing the screen wakes admission with the actual reason. Cancelling
            // the sender here would race that reason and turn it into .cancelled.
            if result.end != nil { Task { await result.send() } }
        default:
            if !result.inputs.isEmpty {
                progress.expectInputs(result.inputs.count)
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
            guard await admit(batch, progress) else {
                // Rejection can also mean the screen is still connecting.
                lastInputMayNotHaveReachedMachine = true
                pending.removeAll()
                return
            }
        }
    }
}
