import Foundation
import Directory

/// Private format. Only an authenticated container reaches the decoder.
/// No trust-bearing type gains Decodable or an externally usable initializer.
struct TrustWire: Codable {
    struct Row: Codable {
        let dns: String
        let os: String?
        let addresses: [String]
        let online: Bool
        let user: String
    }
    struct Pin: Codable {
        let blob: Data
        let touched: Bool
        let confirmed: Bool
        let publisher: String?
        let automatic: String?
    }
    enum Alert: Codable { case conflict(String), replacement(String), corrected(String), unreadable(String) }
    struct Answer: Codable {
        let seed: String
        let date: Date
        let reported: [String]
        let informed: [String]
    }
    let version: Int
    let rows: [Row]
    let seed: String?
    let date: Date?
    let pins: [String: [Pin]]
    let alerts: [String: Alert]
    let malformed: [String]
    let links: [String: String]
    let successions: [String: Succession]
    let cited: [String]
    let confirmed: Answer?

    init(_ snapshot: TrustSnapshot) {
        version = 1
        rows = snapshot.machines.map {
            Row(dns: $0.id?.name ?? "", os: $0.os?.rawValue, addresses: $0.tailnetAddresses,
                online: $0.status == .online, user: $0.defaultLoginUser)
        }
        seed = snapshot.source?.seed
        date = snapshot.source?.answeredAt
        pins = Dictionary(uniqueKeysWithValues: snapshot.pins.map { machine, keys in
            (machine.name, keys.map { key, origin in
                Pin(blob: Data(key.bytes), touched: origin.touched, confirmed: origin.confirmedSeed,
                    publisher: origin.publishedBy?.name, automatic: origin.automaticSource?.name)
            }.sorted { $0.blob.lexicographicallyPrecedes($1.blob) })
        })
        alerts = Dictionary(uniqueKeysWithValues: snapshot.alerts.map { machine, alert in
            let wire: Alert = switch alert {
            case .conflict(let id): .conflict(id.name)
            case .replacement(let id): .replacement(id.name)
            case .corrected(let id): .corrected(id.name)
            case .unreadable(let id): .unreadable(id.name)
            }
            return (machine.name, wire)
        })
        malformed = snapshot.malformed.map(\.name).sorted()
        links = Dictionary(uniqueKeysWithValues: snapshot.links.map { ($0.name, $1.name) })
        successions = Dictionary(uniqueKeysWithValues: snapshot.successions.map { ($0.name, $1) })
        cited = snapshot.cited.map(\.name).sorted()
        confirmed = snapshot.confirmed.map {
            Answer(seed: $0.source.seed, date: $0.source.answeredAt, reported: $0.reported.map(\.name).sorted(),
                   informed: $0.informed.map(\.name).sorted())
        }
    }

    private func id(_ value: String) throws -> MachineID {
        guard let id = MachineID(value), id.name == value else { throw TrustError.corrupt }
        return id
    }

    func restore() throws -> TrustSnapshot {
        guard version == 1, (seed == nil) == (date == nil) else { throw TrustError.corrupt }
        var result = TrustSnapshot()
        result.machines = try rows.map { try Machine(restoring: $0, id: id($0.dns)) }
        if let seed, let date {
            result.source = MachineSource(seed: try id(seed).name, answeredAt: date)
        }
        for (name, keys) in pins {
            var restored: [HostKeyBlob: TrustOrigin] = [:]
            for pin in keys {
                guard let blob = HostKeyBlob(Array(pin.blob)), restored[blob] == nil else { throw TrustError.corrupt }
                restored[blob] = try TrustOrigin(touched: pin.touched, confirmedSeed: pin.confirmed,
                                                 publishedBy: pin.publisher.map(id), automaticSource: pin.automatic.map(id))
            }
            result.pins[try id(name)] = restored
        }
        for (name, alert) in alerts {
            let machine = try id(name)
            switch alert {
            case .conflict(let source): result.alerts[machine] = .conflict(try id(source))
            case .replacement(let source): result.alerts[machine] = .replacement(try id(source))
            case .corrected(let source): result.alerts[machine] = .corrected(try id(source))
            case .unreadable(let source): result.alerts[machine] = .unreadable(try id(source))
            }
        }
        result.malformed = try Set(malformed.map(id))
        for (short, full) in links {
            let (short, full) = try (id(short), id(full))
            guard short.isShortName, full.isFullName else { throw TrustError.corrupt }
            result.links[short] = full
        }
        for (name, change) in successions { result.successions[try id(name)] = change }
        result.cited = try Set(cited.map(id))
        result.confirmed = try confirmed.map {
            ConfirmedAnswer(source: MachineSource(seed: try id($0.seed).name, answeredAt: $0.date),
                            reported: try Set($0.reported.map(id)), informed: try Set($0.informed.map(id)))
        }
        return result
    }
}

extension TrustSnapshot {
    package func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(TrustWire(self))
    }
}

extension Machine {
    init(restoring row: TrustWire.Row, id: MachineID) throws {
        guard id.isFullName, let raw = row.os, let platform = Directory.Machine.OS(rawValue: raw) else { throw TrustError.corrupt }
        self.id = id
        problem = nil
        name = id.label
        os = platform
        magicDNSName = id.name
        tailnetAddresses = row.addresses
        status = row.online ? .online : .offline
        defaultLoginUser = row.user
    }
}
