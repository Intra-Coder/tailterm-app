import Directory
import Foundation

/// The disk format is private. A cached row can describe a list, never a trusted identity.
public enum MachineArchive {
    /// Recents and options, by the same key as everything else. A record that is not canonical is damage.
    public static func ids(_ names: [String]) throws -> [MachineID] {
        guard Set(names).count == names.count else { throw StorageFailure.load }
        return try names.map(id)
    }

    public static func options(_ values: [String: MachineOptions]) throws -> [MachineID: MachineOptions] {
        try Dictionary(uniqueKeysWithValues: values.map { (try id($0.key), $0.value) })
    }

    private static func id(_ name: String) throws -> MachineID {
        guard let id = MachineID(name), id.name == name else { throw StorageFailure.load }
        return id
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
        guard record.nameless >= 0 else { throw StorageFailure.load }
        let rows = try record.rows.map(Machine.init)
        var source: MachineSource?
        if let seed = record.seed, let date = record.date, SeedDraft.reads(seed),
           date.timeIntervalSince1970 >= 0, date.timeIntervalSince1970 < 253402300800 {
            source = MachineSource(seed: seed, answeredAt: date)
        } else if record.seed != nil || record.date != nil {
            throw StorageFailure.load
        }
        return MachineCache(machines: rows, source: source, nameless: record.nameless)
    }

    /// Added Machines: every name once, already normalized.
    public static func names(_ values: [String]) throws -> [String] {
        guard Set(values).count == values.count, values.allSatisfy({ (try? ManualAddress($0).name) == $0 }) else {
            throw StorageFailure.load
        }
        return values
    }

    public static func seeds(_ names: [String]) throws -> SeedDraft {
        guard Set(names).count == names.count, names.allSatisfy(SeedDraft.reads) else {
            throw StorageFailure.load
        }
        return SeedDraft(names: names)
    }

    private struct Record: Codable {
        let rows: [Row]
        let seed: String?
        let date: Date?
        let nameless: Int

        init(_ cache: MachineCache) {
            rows = cache.machines.map(Row.init)
            seed = cache.source?.seed
            date = cache.source?.answeredAt
            nameless = cache.nameless
        }
    }

    fileprivate struct Row: Codable {
        let dns: String
        let addresses: [String]
        let system: String
        let online: Bool
        let user: String
        let problem: String?

        init(_ machine: Machine) {
            dns = machine.magicDNSName ?? ""
            addresses = machine.tailnetAddresses
            system = machine.os?.rawValue ?? ""
            online = machine.status == .online
            user = machine.defaultLoginUser
            problem = machine.problem?.rawValue
        }
    }
}

private extension Machine {
    init(_ row: MachineArchive.Row) throws {
        guard let system = Directory.Machine.OS(rawValue: row.system),
              !row.user.isEmpty, !row.user.contains(where: \.isNewline),
              row.addresses.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isHexDigit || $0 == "." || $0 == ":" } })
        else { throw StorageFailure.load }
        let known = MachineID(row.dns).flatMap { $0.isFullName && $0.name == row.dns ? $0 : nil }
        problem = try row.problem.map {
            guard let problem = Problem(rawValue: $0) else { throw StorageFailure.load }
            return problem
        }
        // Only an invalid name may be something else than a canonical one. What made it invalid, such
        // as a space at the end, may be gone from what the row shows.
        guard known != nil || problem == .invalidName, !row.dns.isEmpty else { throw StorageFailure.load }
        id = problem == nil ? known : nil
        name = row.dns.first == "." ? row.dns : String(row.dns.prefix { $0 != "." })
        magicDNSName = row.dns
        os = system
        status = row.online ? .online : .offline
        tailnetAddresses = row.addresses
        defaultLoginUser = row.user
    }
}
