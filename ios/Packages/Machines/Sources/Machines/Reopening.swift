/// What to do with a Machine that a window had open, when it asks for it again.
public enum Reopening: Sendable, Equatable {
    /// As the list has it now, or as it was last known when the list cannot tell.
    case open(Machine)
    /// The list has something that may or may not be it. Only the owner can say.
    case choose
    /// Everything that forms the list was read, and nothing in it is this Machine.
    case removed
}

extension MachineList {
    /// The one rule for "is it the same Machine?" and "did it leave the list?". Keep the Machine of the
    /// answer for the next question: options belong to one registration only.
    /// `trusted` says that the trust and the registrations could be read.
    public func reopening(_ last: Machine, trusted: Bool) -> Reopening {
        Self.reopening(last, in: state, trusted: trusted, options: savedOptions())
    }

    static func reopening(_ last: Machine, in list: MachineListState, trusted: Bool,
                          options: [MachineID: MachineOptions]?) -> Reopening {
        // A query that failed, or whose answer a reset discarded, leaves no proof of absence.
        let answered = (list.phase == .ready || list.phase == .empty) && list.source != nil
        let complete = trusted && answered && !list.manualReadFailed
        // A row that cannot connect is never the answer: it has no identity to compare.
        let identity = ConnectionIdentity(last)
        if last.isAddress && list.machines.contains(where: last.conflicts) { return .choose }
        if let row = list.machines.first(where: identity.matches) {
            return .open(Machine(row, keeping: last, options: options, login: row.login))
        }
        if list.machines.contains(where: last.conflicts) { return .choose }
        // Outside the list, only a shared user replaces the account that it already had.
        let login = list.login.sharedUser == nil ? last.login : list.login
        guard complete else { return .open(Machine(last, keeping: last, options: options, login: login)) }
        return list.machines.contains(where: last.resembles) ? .choose : .removed
    }
}

/// List updates can refresh a destination, never change the identity that authenticated.
public struct ConnectionIdentity {
    public let opened: Machine
    public private(set) var machine: Machine

    public init(_ machine: Machine) {
        opened = machine
        self.machine = machine
    }

    public func matches(_ row: Machine) -> Bool {
        row.id != nil && row.id == opened.id
    }

    public mutating func follow(_ rows: [Machine]) {
        guard let row = rows.first(where: matches), row.mark != nil, row.mark == opened.mark else { return }
        guard let id = row.id else { return }
        machine = Machine(row, keeping: machine, options: row.knowsOptions ? [id: row.options] : nil, login: row.login)
    }
}

extension MachineID {
    public var isAddress: Bool { !isFullName && !isShortName }
}

private extension Machine {
    var isAddress: Bool { id?.isAddress == true }

    func resembles(_ row: Machine) -> Bool {
        shortName != nil && row.shortName == shortName || !addresses.isDisjoint(with: row.addresses)
    }

    /// The resemblance is to a Machine that the list knows by another full name, or cannot connect to.
    func conflicts(_ row: Machine) -> Bool { row.magicDNSName != nil && resembles(row) }

    /// Written in one way, whoever reported them.
    private var addresses: Set<String> {
        Set(tailnetAddresses.map { MachineID($0)?.name ?? $0 } + (isAddress ? [id?.name].compactMap(\.self) : []))
    }
    private var shortName: String? { isAddress ? nil : (id?.label ?? name).lowercased() }

    /// The row as shown, without losing what only the previous one knew. `options` is nil when unreadable.
    /// The account is the one saved now, also for a Machine that the list no longer has.
    init(_ row: Machine, keeping last: Machine, options saved: [MachineID: MachineOptions]?, login current: LoginDefaults) {
        login = current
        id = row.id
        problem = row.problem
        name = row.name
        os = row.os ?? last.os
        magicDNSName = row.magicDNSName ?? last.magicDNSName
        tailnetAddresses = row.tailnetAddresses.isEmpty ? last.tailnetAddresses : row.tailnetAddresses
        status = row.status
        defaultLoginUser = row.os == nil ? last.defaultLoginUser : row.defaultLoginUser
        if let saved {
            options = row.id.flatMap { saved[$0] } ?? MachineOptions()
            knowsOptions = true
        } else if row.mark != nil && row.mark == last.mark {
            options = last.options
            knowsOptions = last.knowsOptions
        } else {
            options = MachineOptions()
            knowsOptions = false
        }
        // Never an older one: a row without a mark opens nothing, and the login refuses it.
        mark = row.mark
    }
}
