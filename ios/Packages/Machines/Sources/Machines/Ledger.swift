import Foundation

/// The private content of the epoch file. Decoding refuses anything it does not know: reading a
/// foreign format as an empty ledger would give new epochs to every Machine.
struct Ledger: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let epoch: UUID
        var node: NodeWitness?
        /// Two nodes were reported for one identity. Neither is evidence until the next epoch.
        var disputed = false
        /// A query named this Machine at least once.
        var reported = false

        mutating func saw(_ other: NodeWitness) {
            guard !disputed, node != other else { return }
            disputed = node != nil
            node = disputed ? nil : other
        }
    }

    private enum CodingKeys: CodingKey, CaseIterable { case machines, removed, removals }
    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    var machines: [String: Entry] = [:]
    /// Names removed for good. A key from a Seed that nobody confirmed needs a touch there.
    var removed: Set<String> = []
    /// The last removal of each name. Unlike `removed`, accepting a key does not clear it: a recent
    /// written before that removal stays out. nil until the first one, and then left out of the file.
    var removals: [String: UUID]?

    init() {}

    init(from decoder: any Decoder) throws {
        let known = CodingKeys.allCases.map(\.stringValue)
        guard try decoder.container(keyedBy: AnyKey.self).allKeys.allSatisfy({ known.contains($0.stringValue) }) else {
            throw StorageFailure.load
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        machines = try values.decodeIfPresent([String: Entry].self, forKey: .machines) ?? [:]
        removed = try values.decodeIfPresent(Set<String>.self, forKey: .removed) ?? []
        removals = try values.decodeIfPresent([String: UUID].self, forKey: .removals)
    }

    var valid: Bool {
        Set(machines.values.map(\.epoch)).count == machines.count
            && machines.values.allSatisfy { !$0.disputed || $0.node == nil }
            && (Array(machines.keys) + removed + (removals ?? [:]).keys).allSatisfy { MachineID($0)?.name == $0 }
    }

    /// Written after the last removal of its name, or the name was never removed.
    func keeps(_ recent: RecentMachine) -> Bool {
        removals?[recent.id.name].map { $0 == recent.removal } ?? true
    }

    func epoch(of id: MachineID) -> MachineEpoch? {
        machines[id.name].map { MachineEpoch(persistentID: $0.epoch) }
    }

    var epochs: [MachineID: MachineEpoch] {
        Dictionary(uniqueKeysWithValues: machines.compactMap { name, entry in
            MachineID(name).map { ($0, MachineEpoch(persistentID: entry.epoch)) }
        })
    }

    /// The keys that came with these nodes are about to go. The next key may be of another machine.
    mutating func forgetNodes(_ names: [String]) {
        for name in names { machines[name]?.node = nil }
    }

    mutating func register(_ ids: [MachineID]) {
        for id in ids where machines[id.name] == nil { machines[id.name] = Entry(epoch: UUID()) }
    }
}

/// A confirmed replacement by another machine. It is written with the new keys, in the same
/// record, and what follows from it is finished by whoever reads next.
struct Succession: Codable, Equatable, Sendable {
    let from: UUID
    let to: UUID
    let node: NodeWitness?
}
