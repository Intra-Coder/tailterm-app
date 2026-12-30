import Directory
import Foundation

/// A single, still untrusted status response. Directory reads the rows and their key lines from the
/// same bytes. A row with an invalid or repeated name is shown by the list and never gets here.
public struct DiscoveryCandidate: Sendable {
    struct Row: Sendable {
        let machine: Machine
        let id: MachineID
        let keys: Set<HostKeyBlob>
        let malformed: Bool
        /// Evidence of which node this is. It can only restrict: never a key, never an authorization.
        let node: NodeWitness?

        var hasKeyLines: Bool { !keys.isEmpty || malformed }

        /// The same publication, for the Seed that is linked to this row.
        func linked(to seed: MachineID) -> Row {
            Row(machine: machine, id: seed, keys: keys, malformed: malformed, node: node)
        }
    }

    let machines: [Row]
    /// Every full name in the answer, listed or not, connectable or not.
    let reported: Set<MachineID>
    /// The ones with an SSH key, and the ones that the list shows without being able to connect.
    let informed: Set<MachineID>
    let complete: Bool
    let seed: MachineID
    let ticketID: UUID

    public init(_ json: String, from seed: MachineID, ticket: SeedTicket) async throws(TrustError) {
        guard let status = StatusAnswer(json) else { throw Task.isCancelled ? .cancelled : .invalidAnswer }
        machines = status.machines.compactMap { reported in
            let machine = Machine(reported)
            guard let id = machine.id else { return nil }
            // Never derive authority from Self or a publication about the answering Seed.
            let silent = reported.isSelf || id == seed
            let keys = silent ? [] : reported.hostKeyLines.compactMap(HostKeyBlob.init(openSSH:))
            return Row(machine: machine, id: id, keys: Set(keys),
                       malformed: !silent && (reported.hasUnreadableKeys || keys.count != reported.hostKeyLines.count),
                       node: reported.node.flatMap(NodeWitness.init))
        }
        reported = Set(status.reported.compactMap(MachineID.init))
        informed = Set(status.informed.compactMap(MachineID.init))
        complete = status.complete
        self.seed = seed
        ticketID = ticket.id
    }
}
