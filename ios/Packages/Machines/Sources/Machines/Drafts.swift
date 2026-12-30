import Directory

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
    public let machine: MachineID
    public var loginUser: String
    public var autoTmux: Bool
    let original: MachineOptions
    /// Another machine may take the name while this is edited.
    let mark: IdentityMark

    init(machine: MachineID, mark: IdentityMark, original: MachineOptions) {
        self.machine = machine
        self.mark = mark
        self.original = original
        loginUser = original.loginUserOverride ?? ""
        autoTmux = original.autoTmux
    }

    var choice: MachineOptions { MachineOptions(loginUser: loginUser, autoTmux: autoTmux) }
    public var isDirty: Bool { choice != original }
    /// What is saved for a Machine that was removed: nothing.
    public var emptied: OptionsDraft { OptionsDraft(machine: machine, mark: mark, original: MachineOptions()) }
    public mutating func discard() { self = OptionsDraft(machine: machine, mark: mark, original: original) }
}

public struct SeedDraft: Sendable {
    public enum Validation: Sendable { case empty, invalid, numeric, duplicate, valid }
    static let defaults = ["acorn", "pine", "elm"]

    public private(set) var names: [String]
    public var input = ""
    let original: [String]

    init(names: [String]) {
        self.original = names
        self.names = names
    }

    /// The same normalization as everywhere. What it refuses stays as typed, and is invalid.
    private var candidate: String { (try? CanonicalName(input.trimmed))?.text ?? input.trimmed }
    /// The full name, or a short one that the tailnet completes. Never what no search could ask.
    static func accepts(_ name: String) -> Bool {
        MachineID(name).map { ($0.isFullName || $0.isShortName) && $0.name == name } ?? false
    }
    /// Digits alone were accepted once. That list still opens, for the person to take them out.
    static func reads(_ name: String) -> Bool { name.isDNSLabel || accepts(name) }
    /// Whether a search can ask this saved name.
    public static func canAsk(_ name: String) -> Bool { accepts(name) }
    public var isDirty: Bool { names != original || !input.trimmed.isEmpty }
    public var validation: Validation {
        let name = candidate
        if name.isEmpty { return .empty }
        guard Self.accepts(name) else { return Self.reads(name) ? .numeric : .invalid }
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
