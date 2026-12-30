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

/// The account of a Machine that has none of its own.
public struct LoginDefaults: Equatable, Sendable {
    public let sharedUser: String?
    /// A list saved before there was a shared user keeps the accounts that each system had.
    public let legacy: Bool

    public init(sharedUser: String? = nil, legacy: Bool = false) {
        self.sharedUser = sharedUser
        self.legacy = legacy
    }

    /// Empty when there is none, and then somebody has to say which.
    func user(else systemUser: String) -> String { sharedUser ?? (legacy ? systemUser : "") }
    /// The Seeds run Linux.
    var seedUser: String { user(else: Directory.Machine.OS.linux.loginUser) }
}

/// What is saved about the Seeds: their order, and the account that outlives changes to it.
public struct SeedSettings: Equatable, Sendable {
    public let names: [String]
    public let loginUser: String?
    /// Only an emptied list needs it: a list with names and no user already says so.
    public let retainsLegacyLogin: Bool

    public init(names: [String], loginUser: String? = nil, retainsLegacyLogin: Bool = false) {
        self.names = names
        self.loginUser = loginUser
        self.retainsLegacyLogin = retainsLegacyLogin && names.isEmpty && loginUser == nil
    }

    public var login: LoginDefaults {
        LoginDefaults(sharedUser: loginUser, legacy: loginUser == nil && (retainsLegacyLogin || !names.isEmpty))
    }

    /// An empty user keeps the one that was there. Emptying the list takes no account away.
    func saving(_ names: [String], user typed: String) -> SeedSettings {
        let user = typed.trimmed.isEmpty ? loginUser : typed.trimmed
        return SeedSettings(names: names, loginUser: user, retainsLegacyLogin: user == nil && login.legacy)
    }
}

public struct SeedDraft: Sendable {
    public enum Validation: Sendable { case empty, invalid, numeric, duplicate, valid }
    /// What has to be typed before the draft can be saved.
    public enum Missing: Sendable { case name, loginUser }

    public private(set) var names: [String]
    public var input = ""
    public var loginUser: String
    let original: SeedSettings

    init(_ saved: SeedSettings) {
        original = saved
        names = saved.names
        loginUser = saved.loginUser ?? ""
    }

    init(names: [String]) { self.init(SeedSettings(names: names)) }

    /// What saving this draft writes.
    var settings: SeedSettings { original.saving(names, user: loginUser) }

    /// A new Seed needs a user to be asked as, and a user without any Seed would be asked of nobody.
    public var missing: Missing? {
        let next = validation == .valid ? names + [candidate] : names
        let typed = loginUser.trimmed, saved = original.loginUser ?? ""
        if next.isEmpty { return typed.isEmpty || typed == saved ? nil : .name }
        let adds = next.contains { !original.names.contains($0) }
        return typed.isEmpty && (adds || !saved.isEmpty) ? .loginUser : nil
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
    public var isDirty: Bool {
        names != original.names || !input.trimmed.isEmpty || loginUser != original.loginUser ?? ""
    }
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

    public mutating func discard() {
        names = original.names
        loginUser = original.loginUser ?? ""
        input = ""
    }
}
