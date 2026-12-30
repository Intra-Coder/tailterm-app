import Foundation
import Machines

enum InstallationPhase: String, Codable, CaseIterable { case never, writing, written }

enum InstallationDecision {
    case initialize, clean, finish, open, damage

    static func decide(_ phase: InstallationPhase?, record: Bool, traces: Bool) -> Self {
        switch (phase, record) {
        case (nil, false): traces ? .damage : .initialize
        case (.never, false), (.writing, false): .clean
        case (.writing, true): .finish
        case (.written, true): .open
        default: .damage
        }
    }
}

enum DraftFootprint {
    static func exists(in folder: URL) throws -> Bool {
        let manager = FileManager.default
        let parent = folder.deletingLastPathComponent()
        let names = try manager.contentsOfDirectory(atPath: parent.path)
        guard names.contains(folder.lastPathComponent) else { return false }
        let attributes = try manager.attributesOfItem(atPath: folder.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw StorageFailure.load }
        let entries = try manager.contentsOfDirectory(atPath: folder.path)
        for name in entries where name.hasSuffix(".draft") {
            let item = try manager.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            if item[.type] as? FileAttributeType == .typeRegular { return true }
        }
        return false
    }
}

/// nil is reserved for a proved absence. Every other failure propagates.
func provenKey(probe: () throws -> Void, query: () throws -> Data?) throws -> Data? {
    try probe()
    let result = try query()
    try probe()
    return result
}

/// No secret material in the journal. Both purposes use the same increasing
/// reservation number. Losing one key preserves the other for old records.
struct DraftLedger: Codable, Equatable {
    let installation: UUID
    /// Each number is a lost key. More than this is a damaged file, and reading it would take seconds.
    static let limit: UInt64 = 256
    private(set) var last: UInt64
    private var lost: Set<String>

    init() {
        installation = UUID()
        last = 0
        lost = []
    }

    typealias Pair = (index: Data?, content: Data?)

    mutating func resolve(
        save: (Self) throws -> Void, read: (String) throws -> Data?, create: (String) throws -> Data
    ) throws -> [Pair] {
        let prefix = installation.uuidString
        guard last < Self.limit else { throw StorageFailure.load }
        var result: [Pair] = []
        var missing = lost
        func existing(_ name: String) throws -> Data? {
            guard !missing.contains(name) else { return nil }
            guard let key = try read(name) else { missing.insert(name); return nil }
            guard key.count == 32 else { throw StorageFailure.load }
            return key
        }
        // Finish the complete read before making any change. An unknown
        // Keychain status later in the sequence must not rotate earlier keys.
        for n in 0..<last {
            let label = "\(prefix).\(n + 1)"
            result.append(try (existing(label + ".index"), existing(label + ".content")))
        }
        // The last number that can be read again is not spent. Without a new key nothing is written,
        // and the copies of the other keys still open.
        let rotate = (result.last?.index == nil || result.last?.content == nil) && last + 1 < Self.limit
        if rotate || missing != lost {
            lost = missing
            if rotate { last += 1 }
            try save(self)
        }
        if rotate {
            let label = "\(prefix).\(last)"
            result.append(try (create(label + ".index"), create(label + ".content")))
        }
        return result
    }
}

struct Installation: Codable {
    let id: UUID
    var phase: InstallationPhase

    init(phase: InstallationPhase) {
        id = UUID()
        self.phase = phase
    }
}

extension Installation {
    func write(to url: URL, check: (DurableFile.Step) throws -> Void = { _ in }) throws {
        // This rename publishes only the marker. Trust has a separate commit point.
        do {
            try DurableFile.replace(JSONEncoder().encode(self), at: url) { step, execute in
                try check(step)
                try execute()
            }
        } catch { throw DurableFile.Failure.unchanged }
    }
}
