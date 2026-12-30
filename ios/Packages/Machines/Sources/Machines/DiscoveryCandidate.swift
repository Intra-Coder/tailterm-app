import Directory
import Foundation

/// A single, still untrusted status response. Directory owns row filtering and
/// ordering. Join key lines from the same bytes only for unambiguous reported rows.
public struct DiscoveryCandidate: Sendable {
    struct Row: Sendable {
        let machine: Machine
        let id: MachineID
        let keys: Set<HostKeyBlob>
        let malformed: Bool
    }

    let machines: [Row]
    let seed: MachineID
    let ticketID: UUID

    public init(_ json: String, from seed: MachineID, ticket: SeedTicket) async throws(TrustError) {
        typealias Object = [String: Any]
        let directory = MachineDirectory(query: { _ in json })
        guard let result = try? await directory.discover(seeds: [seed.name]), result.refreshed,
              let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object else {
            throw Task.isCancelled ? .cancelled : .invalidAnswer
        }
        var selfName = (root["Self"] as? Object)?["DNSName"] as? String
        if selfName?.hasSuffix(".") == true { selfName?.removeLast() }
        var entries: [String: [Object]] = [:]
        for case let peer as Object in (root["Peer"] as? Object ?? [:]).values {
            guard var name = peer["DNSName"] as? String else { continue }
            if name.hasSuffix(".") { name.removeLast() }
            entries[name, default: []].append(peer)
        }
        let grouped = Dictionary(grouping: result.machines, by: \.name)
        var rows: [Row] = []
        for reported in result.machines {
            // A numeric label is ambiguous with an address. Never merge pins for
            // two different MagicDNS names sharing the same first label.
            guard let id = MachineID(reported.name), id.name == reported.name, id.name.isMagicDNSLabel else { continue }
            if let sameLabel = grouped[id.name], sameLabel.count > 1 {
                guard Set(sameLabel.map(\.magicDNSName)).count == sameLabel.count else { throw .invalidAnswer }
                continue
            }
            var lines: [String] = []
            var malformed = false
            // Never derive authority from Self or a publication about the answering Seed.
            let isSelf = reported.magicDNSName == selfName
            if !isSelf, id != seed, let peers = entries[reported.magicDNSName] {
                guard peers.count == 1, let raw = peers[0]["sshHostKeys"] as? [Any] else { throw .invalidAnswer }
                lines = raw.compactMap { $0 as? String }.filter { !$0.trimmed.isEmpty }
                malformed = raw.count != lines.count
            }
            let keys = lines.compactMap(HostKeyBlob.init(openSSH:))
            rows.append(Row(machine: Machine(reported), id: id, keys: Set(keys),
                            malformed: malformed || keys.count != lines.count))
        }
        self.machines = rows
        self.seed = seed
        self.ticketID = ticket.id
    }
}
