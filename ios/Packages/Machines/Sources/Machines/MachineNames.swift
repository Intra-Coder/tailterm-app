/// How to tell apart Machines whose short name is the same, in the whole list and in the open
/// Sessions. A filter never changes it, and neither does which of them is Offline.
public struct MachineNames: Sendable, Equatable {
    /// One Machine or row. Several places may show the same one.
    private struct Place: Sendable, Hashable {
        let name: String
        /// What follows the short name in the DNS. Empty for a short name typed by hand.
        let domain: [Substring]
        let id: MachineID?
    }

    private let places: [String: Set<Place>]

    init(_ rows: [Machine], sessions: [MachineID]) {
        let found = rows.map(Self.place) + sessions.map { Self.place(Machine(manual: $0)) }
        places = Dictionary(grouping: found, by: \.name).mapValues(Set.init)
    }

    private static func place(_ row: Machine) -> Place {
        let labels = (row.magicDNSName ?? row.name).split(separator: ".")
        // The digits of an address are not labels.
        let domain = row.magicDNSName == nil ? [] : Array(labels.dropFirst())
        return Place(name: row.name.lowercased(), domain: domain, id: row.id)
    }

    private func others(_ place: Place) -> Set<Place> { (places[place.name] ?? []).subtracting([place]) }

    /// Whether the short name alone would leave a doubt.
    public func isRepeated(_ row: Machine) -> Bool { !others(Self.place(row)).isEmpty }
    public func isRepeated(_ id: MachineID) -> Bool { isRepeated(Machine(manual: id)) }

    /// For a single line: the short name and, with a repetition, the first part of the DNS that no
    /// other Machine of that name has in the same position. Without one, the whole DNS.
    public func label(_ row: Machine) -> String {
        let place = Self.place(row), others = others(place)
        guard !others.isEmpty else { return row.name }
        guard let part = Self.part(place, among: others) else { return row.magicDNSName ?? row.name }
        // The part that tells this one apart may be, in another position, the one of another Machine.
        let taken = others.contains { Self.part($0, among: self.others($0))?.lowercased() == part.lowercased() }
        return taken && !place.domain.isEmpty ? row.magicDNSName ?? row.name : "\(row.name) · \(part)"
    }

    private static func part(_ place: Place, among others: Set<Place>) -> String? {
        // A row with an invalid name came from a search, whatever its name looks like.
        if place.domain.isEmpty { return place.id == nil ? nil : "Manual" }
        return place.domain.enumerated().first { index, part in
            others.allSatisfy { !$0.domain.indices.contains(index) || $0.domain[index] != part }
        }.map { String($0.element) }
    }

    public func label(_ id: MachineID) -> String { label(Machine(manual: id)) }

    /// The Machines that already have this short name, to offer before adding one more.
    public func named(_ name: String) -> [MachineID] {
        (places[name.lowercased()] ?? []).compactMap(\.id).sorted { $0.name < $1.name }
    }
}

extension MachineListState {
    /// `sessions` are the Machines with an open Session, also those that already left the list.
    public func names(sessions: [MachineID] = []) -> MachineNames { MachineNames(machines, sessions: sessions) }
}
