import Foundation

/// How this device knows a Machine at this moment: its identity, every key accepted for it and, when
/// a confirmed Seed told, which node it is. Enough to recognize what was sent to it under another
/// name, and never an authorization to connect.
public struct MachineStanding: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let machine: MachineID
    public let epoch: MachineEpoch
    public let node: NodeWitness?
    public let keys: Set<HostKeyBlob>
    /// Two nodes had this name and key in this epoch, so nobody knows which one is there.
    public internal(set) var isDisputed = false
    public var description: String { "<private>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Every registered Machine, from one reading.
public struct MachineRoster: Sendable, Equatable {
    public let standings: [MachineID: MachineStanding]
    /// What the list of Machines shows. nil when the ones added by hand cannot be read.
    public let listed: Set<MachineID>?
}

extension TrustStore {
    /// Of the Machine in front of the person, for a visit whose key was already accepted.
    public func standing(of attempt: TrustAttempt) throws(TrustError) -> MachineStanding {
        let record = try current(attempt)
        return try standing(attempt.machine, epoch: attempt.epoch, in: record, ledger: registrations.read())
    }

    /// nil means unknown, never that nothing is registered.
    public func roster() -> MachineRoster? {
        guard let record = try? read(), (try? settlement.finish()) != nil, let ledger = try? registrations.read() else { return nil }
        let typed = try? (manual.read() ?? []).compactMap(MachineID.init)
        return MachineRoster(
            standings: Dictionary(uniqueKeysWithValues: ledger.epochs.map { id, epoch in
                (id, standing(id, epoch: epoch, in: record, ledger: ledger))
            }),
            listed: typed.map { Set($0).union(record.machines.compactMap(\.id)) })
    }

    private func standing(_ id: MachineID, epoch: MachineEpoch, in record: TrustSnapshot, ledger: Ledger) -> MachineStanding {
        MachineStanding(machine: id, epoch: epoch, node: ledger.machines[id.name]?.node, keys: Set((record.pins[id] ?? [:]).keys),
                        isDisputed: ledger.machines[id.name]?.disputed == true)
    }
}
