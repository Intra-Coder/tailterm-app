public struct KeyEditor: Sendable {
    public enum Direction: Int, CaseIterable, Sendable { case up = -1, down = 1 }

    public enum Action: Sendable {
        /// Final index in the full settings list, including hidden choices.
        case move(ExtraKey, to: Int)
        case step(ExtraKey, Direction)
        case toggle(ExtraKey), restoreDefaults
    }

    public enum Refusal: Sendable { case lastVisibleKey, saving }
    public enum State: Sendable { case idle, saving, saveFailed }
    public enum Leave: Sendable { case allowed, confirmDiscard, blocked }
    public enum SaveResult: Sendable { case success, failure }

    public private(set) var saved: KeyLayout
    public private(set) var draft: KeyLayout
    public private(set) var state: State = .idle

    public init(saved: KeyLayout = KeyLayout()) {
        self.saved = saved
        draft = saved
    }

    public var hasChanges: Bool { draft != saved }

    public var leave: Leave {
        if state == .saving { return .blocked }
        return hasChanges ? .confirmDiscard : .allowed
    }

    /// The caller writes this value and reports the result once. The draft stays frozen meanwhile.
    public mutating func beginSave() -> String? {
        guard state != .saving else { return nil }
        state = .saving
        return draft.encoded
    }

    public mutating func finishSave(_ result: SaveResult) {
        guard state == .saving else { return }
        switch result {
        case .success:
            saved = draft
            state = .idle
        case .failure:
            state = .saveFailed
        }
    }

    public mutating func discard() {
        guard state != .saving else { return }
        draft = saved
        state = .idle
    }

    public func moves(for key: ExtraKey) -> [Direction] {
        guard state != .saving, let index = draft.order.firstIndex(of: key) else { return [] }
        return Direction.allCases.filter { draft.order.indices.contains(index + $0.rawValue) }
    }

    @discardableResult
    public mutating func edit(_ action: Action) -> Refusal? {
        guard state != .saving else { return .saving }
        switch action {
        case let .move(key, index): draft.move(key, to: index)
        case let .step(key, direction):
            if let index = draft.order.firstIndex(of: key) {
                draft.move(key, to: index + direction.rawValue)
            }
        case let .toggle(key):
            guard draft.toggle(key) else { return .lastVisibleKey }
        case .restoreDefaults: draft = KeyLayout()
        }
        return nil
    }
}
