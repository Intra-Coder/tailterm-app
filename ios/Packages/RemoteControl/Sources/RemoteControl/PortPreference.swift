/// A visit-local preference. PrivateRoute validates its own RemotePort at connection time.
public struct PortPreference: Sendable {
    public enum Change: Sendable { case invalid, unchanged, changed }
    public private(set) var value = 5900
    public init() {}

    public static func isValid(_ value: Int) -> Bool { (1...65535).contains(value) }

    /// nil cancels editing. Only a change calls for ending the old attempt.
    public mutating func apply(_ text: String?) -> Change {
        guard let text else { return .unchanged }
        guard let start = text.firstIndex(where: { !$0.isWhitespace }),
              let end = text.lastIndex(where: { !$0.isWhitespace }) else { return .invalid }
        let digits = text[start...end]
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let port = Int(digits), Self.isValid(port) else { return .invalid }
        guard port != value else { return .unchanged }
        value = port
        return .changed
    }
}
