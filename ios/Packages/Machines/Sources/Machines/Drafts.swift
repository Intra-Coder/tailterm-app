public struct MachineOptions: Equatable, Sendable {
    public let loginUserOverride: String?
    public let autoTmux: Bool

    public init(loginUser: String = "", autoTmux: Bool = false) {
        let user = loginUser.trimmed
        self.loginUserOverride = user.isEmpty ? nil : user
        self.autoTmux = autoTmux
    }
}

/// A window retains its draft until saving succeeds or the owner confirms discard.
public struct OptionsDraft: Sendable {
    public let name: String
    public var loginUser: String
    public var autoTmux: Bool
    private let original: MachineOptions

    init(name: String, original: MachineOptions) {
        self.name = name
        self.original = original
        loginUser = original.loginUserOverride ?? ""
        autoTmux = original.autoTmux
    }

    var choice: MachineOptions { MachineOptions(loginUser: loginUser, autoTmux: autoTmux) }
    public var isDirty: Bool { choice != original }
    public mutating func discard() { self = OptionsDraft(name: name, original: original) }
}

public struct SeedDraft: Sendable {
    public enum Validation: Sendable { case empty, invalid, duplicate, valid }
    static let defaults = ["acorn", "pine", "elm"]

    public private(set) var names: [String]
    public var input = ""
    private let original: [String]

    init(names: [String]) {
        self.original = names
        self.names = names
    }

    private var candidate: String { input.trimmed.lowercased() }
    public var isDirty: Bool { names != original || !input.trimmed.isEmpty }
    public var validation: Validation {
        let name = candidate
        if name.isEmpty { return .empty }
        guard name.isMagicDNSLabel else { return .invalid }
        return names.contains(name) ? .duplicate : .valid
    }

    public mutating func add() {
        guard validation == .valid else { return }
        names.append(candidate)
        input = ""
    }

    public mutating func remove(at index: Int) {
        guard names.indices.contains(index) else { return }
        names.remove(at: index)
    }

    public mutating func move(from: Int, to: Int) {
        guard names.indices.contains(from), names.indices.contains(to) else { return }
        let name = names.remove(at: from)
        names.insert(name, at: to)
    }

    public mutating func restoreDefaults() {
        names = Self.defaults
        input = ""
    }

    public mutating func discard() {
        names = original
        input = ""
    }
}
