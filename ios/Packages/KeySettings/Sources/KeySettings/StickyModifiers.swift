/// Transient state belongs to one Session, independent of the shared key layout.
public struct StickyModifiers: Equatable, Sendable {
    public enum Intent: Equatable, Sendable {
        case send(KeyCap, StickyModifiers)
        case paste
    }

    public private(set) var ctrl = false
    public private(set) var alt = false

    public init() {}

    /// Also used by the terminal keyboard for keys outside the extra row.
    public mutating func take() -> Self {
        defer { self = Self() }
        return self
    }

    /// A modifier changes the latch without sending a key.
    public mutating func press(_ cap: KeyCap) -> Intent? {
        switch cap {
        case .ctrl:
            ctrl.toggle()
            return nil
        case .alt:
            alt.toggle()
            return nil
        case .paste:
            self = Self()
            return .paste
        default:
            return .send(cap, take())
        }
    }
}
