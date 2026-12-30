import Machines

/// The one place of this branch that says whether two Machines are the same. PR brings the rule to
/// Machines, as `MachineList.reopening`, with this interface: when the two meet, this file goes.
enum Reopening: Sendable, Equatable {
    /// As the list has it now, or as it was last known when the list cannot tell.
    case open(Machine)
    /// The list has something that may or may not be it. Only the owner can say.
    case choose
    /// Everything that forms the list was read, and nothing in it is this Machine.
    case removed
}

extension Machine {
    /// Of the row itself come the name, the user and the options: never those of a row that resembles it.
    func reopening(in list: MachineListState) -> Reopening {
        if let row = list.machines.first(where: { $0.problem == nil && isSame($0) }) { return .open(row) }
        if list.machines.contains(where: { $0.fullName != nil && resembles($0) }) { return .choose }
        let answered = (list.phase == .ready || list.phase == .empty) && list.source != nil
        guard answered, !list.manualReadFailed else { return .open(self) }
        return list.machines.contains(where: resembles) ? .choose : .removed
    }

    /// Whether this row stands for the Machine. A full name is unique. A short one repeats in another
    /// tailnet, so by itself it only stands for a row that has nothing better either.
    func isSame(_ row: Machine) -> Bool {
        if let fullName { return row.fullName == fullName }
        return row.name == name && row.fullName == nil || isAddress && row.tailnetAddresses.contains(name)
    }

    private func resembles(_ row: Machine) -> Bool {
        row.shortName == shortName || !addresses.isDisjoint(with: row.addresses)
    }

    private var fullName: String? { magicDNSName?.lowercased() ?? (name.hasSuffix(".ts.net") ? name : nil) }
    private var isAddress: Bool { name.contains(".") && name.utf8.allSatisfy { (48...57).contains($0) || $0 == 46 } }
    private var addresses: Set<String> { Set(tailnetAddresses + (isAddress ? [name] : [])) }
    private var shortName: String { isAddress ? name : String(name.prefix { $0 != "." }) }
}
