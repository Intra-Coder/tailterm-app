import Machines

/// The warning before a second Machine of the same short name, or before the address of one that a
/// search reported. Asking writes nothing, and never says that the two are the same.
struct HomonymQuestion: Equatable {
    let title: String
    let machines: [MachineID]
    var chosen: MachineID?

    /// nil when `name` leaves no doubt. `accepted` are the ones that the person already saw and did not want.
    init?(adding name: String, to state: MachineListState, accepted: [MachineID] = []) {
        // A whole name says which Machine it is.
        guard let id = MachineID(name), !id.isFullName else { return nil }
        let others: [MachineID]
        if id.isShortName {
            // An entry whose write did not finish is already a row, and is not a homonym of itself.
            others = state.names().named(id.label).filter { $0 != id }
            title = "Já existe uma máquina chamada \(others.first?.label ?? "")"
        } else {
            // Only what a search said. An address typed by hand is of another entry.
            others = state.machines.filter { $0.tailnetAddresses.contains(id.name) }.compactMap(\.id).sorted { $0.name < $1.name }
            title = "Já existe uma máquina com o endereço \(id.name)"
        }
        guard !others.isEmpty, others != accepted else { return nil }
        machines = others
        // With more than one, nothing is chosen for the person.
        chosen = others.count == 1 ? others.first : nil
    }

    var asksWhich: Bool { machines.count > 1 }

    static func line(_ id: MachineID) -> String { MachineText(id, among: nil).identity }
}
