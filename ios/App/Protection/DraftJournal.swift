import Foundation
import Machines

/// Caller serializes access with the live writer and the installation lock.
/// The intent is published only after confirmation and preserves a unique
/// destination across interruptions. Archived generations are never pruned.
struct DraftJournal {
    enum Step: CaseIterable { case authorized, archived, installed }
    struct Damage: Error, Equatable {
        fileprivate let ledger: Data?
        fileprivate let entries: [String: Stamp]
    }
    fileprivate struct Stamp: Equatable {
        let inode: UInt64
        let date: Date
        let size: UInt64
    }

    let root: URL
    private let manager = FileManager.default
    var folder: URL { root.appendingPathComponent("drafts") }
    var path: URL { root.appendingPathComponent("draft-ledger") }
    private var archive: URL { root.appendingPathComponent("draft-recovery") }
    private var intent: URL { root.appendingPathComponent("draft-transition") }

    private func bytes(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    func hasTraces() throws -> Bool {
        let names = try manager.contentsOfDirectory(atPath: root.path)
        if names.contains("draft-recovery"), try !manager.contentsOfDirectory(atPath: archive.path).isEmpty {
            return true
        }
        return try DraftFootprint.exists(in: folder)
    }

    func damage() throws -> Damage? {
        guard try bytes(intent) == nil else { throw StorageFailure.load }
        let raw = try bytes(path)
        if let raw, let item = try? JSONDecoder().decode(DraftLedger.self, from: raw),
           item.last < DraftLedger.limit { return nil }
        let live = try DraftFootprint.exists(in: folder)
        guard raw != nil || live else { return nil }
        var entries: [String: Stamp] = [:]
        if try manager.contentsOfDirectory(atPath: root.path).contains("drafts") {
            for name in try manager.contentsOfDirectory(atPath: folder.path) {
                let info = try manager.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
                guard let inode = info[.systemFileNumber] as? NSNumber, let date = info[.modificationDate] as? Date,
                      let size = info[.size] as? NSNumber else { throw StorageFailure.load }
                entries[name] = Stamp(inode: inode.uint64Value, date: date, size: size.uint64Value)
            }
        }
        return Damage(ledger: raw, entries: entries)
    }

    func open() throws -> DraftLedger {
        if let data = try bytes(intent) {
            try finish(JSONDecoder().decode(DraftLedger.self, from: data), check: { _ in })
        }
        if let error = try damage() { throw error }
        if let data = try bytes(path) { return try JSONDecoder().decode(DraftLedger.self, from: data) }
        let fresh = DraftLedger()
        try DurableFile.replace(JSONEncoder().encode(fresh), at: path)
        return fresh
    }

    func separate(_ approved: Damage, check: (Step) throws -> Void = { _ in }) throws {
        guard try damage() == approved else { throw TrustError.stale }
        let fresh = DraftLedger()
        let target = archive.appendingPathComponent(fresh.installation.uuidString)
        for directory in [archive, target] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            try DurableFile.protect(directory, directory: true)
            try DurableFile.synchronize(directory.deletingLastPathComponent(), directory: true)
        }
        if let original = approved.ledger {
            try DurableFile.replace(original, at: target.appendingPathComponent("ledger"))
        }
        try DurableFile.replace(JSONEncoder().encode(fresh), at: intent)
        try check(.authorized)
        try finish(fresh, check: check)
    }

    private func finish(_ fresh: DraftLedger, check: (Step) throws -> Void) throws {
        let target = archive.appendingPathComponent(fresh.installation.uuidString)
        let names = try manager.contentsOfDirectory(atPath: root.path)
        if names.contains("drafts") {
            try manager.moveItem(at: folder, to: target.appendingPathComponent("drafts"))
        }
        try DurableFile.synchronize(target, directory: true)
        try DurableFile.synchronize(root, directory: true)
        try check(.archived)
        try DurableFile.replace(JSONEncoder().encode(fresh), at: path)
        try check(.installed)
        try manager.removeItem(at: intent)
        try DurableFile.synchronize(root, directory: true)
    }
}
