import Observation
@_spi(Control) import RemoteScreen

/// Retain in the visit across view recreation. Only admission waits for the writer.
/// All view callbacks, including lifecycle changes, update the control synchronously.
@Observable
@MainActor
public final class ControlAttempt: Redacted {
    private let screen: RemoteScreen
    private let control: RemoteControl
    @ObservationIgnored private var progress: InputProgress?
    private let admit: @MainActor ([RemoteInput], InputProgress) async -> Bool
    private struct Batch {
        let inputs: [RemoteInput]
        let progress: InputProgress
    }

    private struct TextBatch {
        let count: Int
        let progress: InputProgress
        let text: [(pressedAt: Int, edit: PendingEdit)]

        func appendUnwritten(to text: inout String) {
            // A completed press can already have inserted the character.
            let written = count - progress.remaining
            for entry in self.text where entry.pressedAt >= written {
                switch entry.edit {
                case .insert(let scalar): text.unicodeScalars.append(scalar)
                case .backspace: text.removeLastIfPresent()
                }
            }
        }
    }

    private enum Recovery {
        case batch(TextBatch)
        case rejected(TextBatch)
        case composition(String)
    }

    public enum Notice: Equatable, Sendable {
        case discardedComposition, omittedText
    }

    @ObservationIgnored private var pending: ArraySlice<Batch> = []
    @ObservationIgnored private var recovery: [Recovery] = []
    @ObservationIgnored private var recovered = ""
    public private(set) var notice: Notice?
    public private(set) var composition: String?
    public private(set) var compositionRevision: UInt64 = 0
    public var hasComposition: Bool { composition?.isEmpty == false }
    public private(set) var hasPendingText = false
    public private(set) var hasPendingTransitions = false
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
        if composition != control.composition {
            composition = control.composition
            compositionRevision &+= 1
        }
        switch event {
        case .edit(.clear, _), .edit(.finish, _), .edit(.keyUp, _): break
        case .edit: notice = nil
        default: break
        }
        if !result.discardedComposition.isEmpty {
            recovery.append(.composition(result.discardedComposition))
            if notice != .omittedText { notice = .discardedComposition }
        }
        if result.unsupportedCount != 0 { notice = .omittedText }
        forgetWrittenText()
        if viewport != control.viewport { viewport = control.viewport }
        switch event {
        case .closed, .background, .leave:
            if progress?.hasUnwrittenTransitions == true || hasPendingText {
                lastInputMayNotHaveReachedMachine = true
            }
            recovered = recoverableText()
            recovery.removeAll()
            hasPendingText = false
            hasPendingTransitions = false
            ended = true
            pending.removeAll()
            // Closing the screen wakes admission with the actual reason. Cancelling
            // the sender here would race that reason and turn it into .cancelled.
            if result.end != nil { Task { await result.send() } }
        default:
            if !result.inputs.isEmpty {
                let batchProgress: InputProgress
                if result.text.isEmpty {
                    batchProgress = transitionProgress()
                } else {
                    batchProgress = InputProgress { [weak self] in
                        Task { @MainActor in self?.forgetWrittenText() }
                    }
                }
                batchProgress.expectInputs(result.inputs.count)
                if !result.text.isEmpty {
                    recovery.append(.batch(TextBatch(count: result.inputs.count, progress: batchProgress, text: result.text)))
                    hasPendingText = true
                } else {
                    hasPendingTransitions = true
                }
                pending.append(Batch(inputs: result.inputs, progress: batchProgress))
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

    /// Read only for an explicit local copy. Drawing and accessibility use status alone.
    public func recoverableText() -> String {
        if ended { return recovered }
        var result = ""
        var pendingText = ""
        for part in recovery {
            switch part {
            case .batch(let batch), .rejected(let batch):
                batch.appendUnwritten(to: &pendingText)
            case .composition(let text):
                result += pendingText + Self.copyableComposition(text)
                pendingText = ""
            }
        }
        return result + pendingText + Self.copyableComposition(composition ?? "")
    }

    public func takeRecoveredText() -> String {
        defer { recovered = "" }
        return recovered
    }

    private static func copyableComposition(_ text: String) -> String {
        var kept = ""
        var previousCR = false
        for scalar in text.unicodeScalars {
            defer { previousCR = scalar.value == 13 }
            switch scalar.value {
            case 8: kept.removeLastIfPresent()
            case 13: kept.append("\n")
            case 10: if !previousCR { kept.append("\n") }
            case 0...31, 127...159: break
            default: kept.unicodeScalars.append(scalar)
            }
        }
        return kept
    }

    private func forgetWrittenText() {
        var pending = false
        recovery.removeAll {
            switch $0 {
            case .batch(let batch):
                if batch.progress.hasUnwrittenTransitions {
                    pending = true
                    return false
                }
                return true
            case .rejected(let batch): return !batch.progress.hasUnwrittenTransitions
            case .composition: return false
            }
        }
        hasPendingText = pending
    }

    private func transitionProgress() -> InputProgress {
        if let progress { return progress }
        let tracking = InputProgress { [weak self] in
            Task { @MainActor in
                guard let self, !self.ended else { return }
                self.hasPendingTransitions = self.progress?.hasUnwrittenTransitions == true
            }
        }
        progress = tracking
        return tracking
    }

    private func drain() async {
        defer { sender = nil }
        while !ended, let batch = pending.popFirst() {
            if pending.isEmpty { pending = [] }
            guard await admit(batch.inputs, batch.progress) else {
                // Rejection can also mean the screen is still connecting.
                lastInputMayNotHaveReachedMachine = true
                rejectPendingInput()
                pending.removeAll()
                return
            }
            forgetWrittenText()
        }
    }

    private func rejectPendingInput() {
        guard !ended else { return }
        notice = .omittedText
        for index in recovery.indices {
            if case .batch(let batch) = recovery[index] { recovery[index] = .rejected(batch) }
        }
        hasPendingText = false
        hasPendingTransitions = false
        progress = nil
    }
}


private extension String {
    mutating func removeLastIfPresent() {
        if !isEmpty { removeLast() }
    }
}
