import Foundation
import Machines

/// Why an uncertain save, perhaps made under another name, concerns the visited Machine.
public enum SaveRecognition: Sendable { case name, node, key }

/// A save that may have happened and stops another one in the file of a visit.
public struct BlockingSave: Sendable, PrivateValue {
    public let reference: DraftCopyRef
    /// The name it was sent under.
    public let machine: MachineID
    public let recognition: SaveRecognition
    public let path: Data
    public let destination: Data
    public let temporary: Data
    /// Whether verifying in this visit can settle it. Otherwise the person sees the file and chooses.
    public let concludes: Bool
    /// Where the person already chose a version, which counts only there.
    public let chosenIn: [MachineID]
    let attempt: UUID
}

/// A save that may have happened, for the sheet that removes a Machine.
public struct UncertainSave: Sendable, PrivateValue {
    public let reference: DraftCopyRef
    public let machine: MachineID
    public let path: Data
    public let destination: Data
    /// The copy that may still be on the Machine. It outlives the text.
    public let temporary: Data
    /// The Machines of now where a version was already chosen, and the ones still stopped by this.
    public let chosenIn: [MachineID]
    public let blockedIn: [MachineID]
    let attempt: UUID
}

/// The current drafts of a Machine, as its removal states them.
public struct DraftInventory: Sendable, PrivateValue {
    let machine: MachineID
    let scope: DraftScope?
    let records: Set<DraftCopyRef>
    public let texts: Int
    /// Every one sent under this name, also by an earlier identity. They all stay.
    public let uncertain: [UncertainSave]
    public let unreadable: Int
    /// Unreadable without a known Machine. The removal does not touch them.
    public let unattributed: Int
    /// One opaque value for each record as it was written. Writing it again gives another.
    public var marks: Set<Data> { Set(records.map(\.fingerprint)) }
}

extension Inventory {
    func unattributed(besides owned: [Entry]) -> Int {
        let known = Set(owned.map(\.id))
        return entries.filter { $0.identity == nil && !known.contains($0.id) }.count
    }
}

/// What a removal left on the device.
public struct RemovalRemainder: Sendable, Equatable, PrivateValue {
    /// Saves that may have happened, now without text.
    public let uncertain: Int
    /// Of this Machine, unreadable, and possibly one of those or from a later version of the app.
    public let unreadable: Int
    /// Unreadable without a known Machine. It may be from an earlier identity of this one.
    public let unattributed: Int
    /// Texts of an earlier identity under this name. They are not erased.
    public let otherEpochs: Int
}

extension Identity {
    func belongs(to visitor: MachineStanding) -> Bool {
        machine == visitor.machine.name && epoch == visitor.epoch.persistentID
    }

    func recognition(of attempt: Attempt, by visitor: MachineStanding) -> SaveRecognition? {
        if machine == visitor.machine.name { return .name }
        if let sent = attempt.node, let node = visitor.node { return sent == node ? .node : nil }
        return visitor.keys.contains { Data($0.bytes) == attempt.host } ? .key : nil
    }

    /// The same identity, and nothing says that the machine behind it changed meanwhile.
    func concludes(_ attempt: Attempt, by visitor: MachineStanding) -> Bool {
        guard belongs(to: visitor), !visitor.isDisputed else { return false }
        if let sent = attempt.node, let node = visitor.node { return sent == node }
        return visitor.keys.contains { Data($0.bytes) == attempt.host }
    }
}

extension Inventory {
    struct Uncertain: PrivateValue {
        let entry: Entry
        let source: Identity
        let attempt: Attempt
        let recognition: SaveRecognition
        let concludes: Bool
        let choices: Set<Attempt.Choice>

        var shown: BlockingSave? {
            MachineID(source.machine).map {
                BlockingSave(reference: entry.reference, machine: $0, recognition: recognition, path: source.path,
                             destination: attempt.destination, temporary: attempt.temporary, concludes: concludes,
                             chosenIn: Set(choices.compactMap { MachineID($0.machine) }).sorted { $0.name < $1.name },
                             attempt: attempt.id)
            }
        }
    }

    func owned(by scope: DraftScope) throws(DraftError) -> [Entry] {
        do { return try entries.filter { try $0.header.map { try codec.belongs($0, to: scope) } ?? false } }
        catch { throw .storage }
    }

    /// A choice in any copy of the attempt counts for all of them.
    func choices(for attempt: UUID) -> Set<Attempt.Choice> {
        Set(entries.compactMap { $0.payload?.pending }.filter { $0.id == attempt }.flatMap { $0.choices ?? [] })
    }

    private func current(_ attempt: Attempt, in source: Identity) -> Bool {
        !entries.contains {
            guard $0.identity == source, let other = $0.payload?.pending else { return false }
            return other.id == attempt.id && other.binding > attempt.binding
        }
    }

    func blocking(_ visitor: MachineStanding, path: Data, destination: Data) -> [Uncertain] {
        entries.compactMap { entry in
            guard let source = entry.identity, let attempt = entry.payload?.pending, attempt.publishing,
                  !Set([source.path, attempt.destination]).isDisjoint(with: [path, destination]),
                  let recognition = source.recognition(of: attempt, by: visitor), current(attempt, in: source) else { return nil }
            let own = source.belongs(to: visitor)
            let chosen = Attempt.Choice(machine: visitor.machine.name, epoch: visitor.epoch.persistentID, destination: destination)
            let choices = choices(for: attempt.id)
            guard own || !choices.contains(chosen) else { return nil }
            return Uncertain(entry: entry, source: source, attempt: attempt, recognition: recognition,
                             concludes: source.concludes(attempt, by: visitor), choices: choices)
        }
    }

    func uncertainSaves(_ roster: MachineRoster) -> [UncertainSave] {
        var seen = Set<UUID>()
        return entries.compactMap { entry in
            guard let source = entry.identity, let machine = MachineID(source.machine), let attempt = entry.payload?.pending,
                  attempt.publishing, current(attempt, in: source), seen.insert(attempt.id).inserted else { return nil }
            let choices = choices(for: attempt.id)
            let concerned = roster.standings.values.filter { source.recognition(of: attempt, by: $0) != nil }
            func chosen(_ standing: MachineStanding) -> Bool {
                !source.belongs(to: standing) && choices.contains {
                    $0.machine == standing.machine.name && $0.epoch == standing.epoch.persistentID
                }
            }
            func names(_ some: [MachineStanding]) -> [MachineID] { some.map(\.machine).sorted { $0.name < $1.name } }
            return UncertainSave(reference: entry.reference, machine: machine, path: source.path,
                                 destination: attempt.destination, temporary: attempt.temporary,
                                 chosenIn: names(concerned.filter(chosen)),
                                 blockedIn: names(concerned.filter { !chosen($0) }), attempt: attempt.id)
        }
    }
}
