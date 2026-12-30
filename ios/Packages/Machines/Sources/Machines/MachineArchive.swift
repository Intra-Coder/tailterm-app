import Directory
import Foundation

/// The disk format is private. A cached row can describe a list, never a trusted identity.
public enum MachineArchive {
    /// Discovery can report a numeric short label that manual entry must reject.
    public static func acceptsOptionKey(_ name: String) -> Bool {
        name.isMagicDNSLabel || (try? ManualAddress(name).name) == name
    }

    public static func encode(_ cache: MachineCache) throws -> Data {
        let record = Record(cache)
        guard (try? validated(record)) != nil else { throw StorageFailure.save }
        return try JSONEncoder().encode(record)
    }

    public static func decode(_ data: Data) throws -> MachineCache {
        try validated(JSONDecoder().decode(Record.self, from: data))
    }

    private static func validated(_ record: Record) throws -> MachineCache {
        // A shared Machine can have the same short name in a different tailnet.
        guard Set(record.rows.map(\.dns)).count == record.rows.count else { throw StorageFailure.load }
        let rows = try record.rows.map(Machine.init)
        var source: MachineSource?
        if let seed = record.seed, let date = record.date, seed.isMagicDNSLabel,
           date.timeIntervalSince1970 >= 0, date.timeIntervalSince1970 < 253402300800 {
            source = MachineSource(seed: seed, answeredAt: date)
        } else if record.seed != nil || record.date != nil {
            throw StorageFailure.load
        }
        return MachineCache(machines: rows, source: source)
    }

    public static func seeds(_ names: [String]) throws -> SeedDraft {
        guard Set(names).count == names.count, names.allSatisfy(\.isMagicDNSLabel) else {
            throw StorageFailure.load
        }
        return SeedDraft(names: names)
    }

    private struct Record: Codable {
        let rows: [Row]
        let seed: String?
        let date: Date?

        init(_ cache: MachineCache) {
            rows = cache.machines.map(Row.init)
            seed = cache.source?.seed
            date = cache.source?.answeredAt
        }
    }

    fileprivate struct Row: Codable {
        let dns: String
        let addresses: [String]
        let system: String
        let online: Bool
        let user: String

        init(_ machine: Machine) {
            dns = machine.magicDNSName ?? ""
            addresses = machine.tailnetAddresses
            system = machine.os?.rawValue ?? ""
            online = machine.status == .online
            user = machine.defaultLoginUser
        }
    }
}

private extension Machine {
    init(_ row: MachineArchive.Row) throws {
        guard let system = Directory.Machine.OS(rawValue: row.system),
              row.dns.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ String($0).isMagicDNSLabel }),
              !row.user.isEmpty, !row.user.contains(where: \.isNewline),
              row.addresses.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isHexDigit || $0 == "." || $0 == ":" } })
        else { throw StorageFailure.load }
        name = String(row.dns.prefix { $0 != "." })
        magicDNSName = row.dns
        os = system
        status = row.online ? .online : .offline
        tailnetAddresses = row.addresses
        defaultLoginUser = row.user
    }
}
