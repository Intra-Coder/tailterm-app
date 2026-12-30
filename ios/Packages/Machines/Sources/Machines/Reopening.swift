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
    /// answer for the next question: it never knows less than the one before, except the mark.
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
        let rows = list.machines.filter { $0.id != nil }
        if let row = rows.first(where: { $0.id == last.id }) {
            return .open(Machine(row, keeping: last, options: options))
        }
        let claims = last.addressClaimants(in: list.machines)
        if claims.count > 1 { return .choose }
        if let row = claims.first, row.id != nil { return .open(Machine(row, keeping: last, options: options)) }
        if list.machines.contains(where: last.conflicts) { return .choose }
        guard complete else { return .open(Machine(last, keeping: last, options: options)) }
        return list.machines.contains(where: last.resembles) ? .choose : .removed
    }
}

/// The exact name used for login and, for an address, the first unambiguous full name seen later.
public struct ConnectionIdentity {
    public let opened: Machine
    public private(set) var discovered: Machine?

    public init(_ machine: Machine) { opened = machine }

    public var machine: Machine { discovered ?? opened }

    public func matches(_ row: Machine) -> Bool {
        guard let id = row.id else { return false }
        return opened.id == id || discovered?.id == id
    }

    public mutating func follow(_ rows: [Machine]) {
        guard discovered == nil else { return }
        let claims = opened.addressClaimants(in: rows)
        guard claims.count == 1, let row = claims.first, row.id?.isFullName == true, row.mark != nil else { return }
        discovered = row
    }
}

private extension Machine {
    /// A repeated row is evidence of ambiguity, but its missing ID prevents a login.
    func addressClaimants(in rows: [Machine]) -> [Machine] {
        guard isAddress, let id else { return [] }
        return rows.filter { $0.magicDNSName != nil && $0.addresses.contains(id.name) }
    }

    func resembles(_ row: Machine) -> Bool {
        shortName != nil && row.shortName == shortName || !addresses.isDisjoint(with: row.addresses)
    }

    /// The resemblance is to a Machine that the list knows by another full name, or cannot connect to.
    func conflicts(_ row: Machine) -> Bool { row.magicDNSName != nil && resembles(row) }

    private var isAddress: Bool { id.map { !$0.isFullName && !$0.isShortName } ?? false }
    /// Written in one way, whoever reported them.
    private var addresses: Set<String> {
        Set(tailnetAddresses.map { MachineID($0)?.name ?? $0 } + (isAddress ? [id?.name].compactMap(\.self) : []))
    }
    private var shortName: String? { isAddress ? nil : (id?.label ?? name).lowercased() }

    /// The row as shown, without losing what only the previous one knew. `options` is nil when unreadable.
    init(_ row: Machine, keeping last: Machine, options saved: [MachineID: MachineOptions]?) {
        id = row.id
        problem = row.problem
        name = row.name
        os = row.os ?? last.os
        magicDNSName = row.magicDNSName ?? last.magicDNSName
        tailnetAddresses = row.tailnetAddresses.isEmpty ? last.tailnetAddresses : row.tailnetAddresses
        status = row.status
        defaultLoginUser = row.os == nil ? last.defaultLoginUser : row.defaultLoginUser
        options = saved.map { saved in
            [row.id, last.id].lazy.compactMap { $0.flatMap { saved[$0] } }.first ?? MachineOptions()
        } ?? last.options
        knowsOptions = saved != nil || last.knowsOptions
        // Never an older one: a row without a mark opens nothing, and the login refuses it.
        mark = row.mark
    }
}
