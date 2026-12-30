import Foundation
import Machines

/// Caller holds the installation lock. A successful read with failed
/// authentication is different from an I/O or Keychain error. An intact file is
/// one that authenticates and holds names the list itself could have saved.
struct ManualFile {
    let root: URL
    var path: URL { root.appendingPathComponent("manual") }

    func read(open: (Data) throws -> Data?) throws -> [String]? {
        let bytes: Data
        do { bytes = try Data(contentsOf: path) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        guard bytes.count >= 28, let clear = try open(bytes),
              let names = try? MachineArchive.names(JSONDecoder().decode([String].self, from: clear)) else {
            throw ManualDamage(identity: bytes)
        }
        return names
    }

    func replace(_ evidence: ManualDamage, open: (Data) throws -> Data?, write: () throws -> Void) throws {
        do { _ = try read(open: open); throw TrustError.stale }
        catch let current as ManualDamage {
            guard current == evidence else { throw TrustError.stale }
        }
        let bytes = try Data(contentsOf: path)
        guard ManualDamage(identity: bytes) == evidence else { throw TrustError.stale }
        let archive = root.appendingPathComponent("manual-recovery")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try DurableFile.protect(archive, directory: true)
        try DurableFile.synchronize(root, directory: true)
        do { try DurableFile.replace(bytes, at: archive.appendingPathComponent(UUID().uuidString)) }
        catch { throw StorageFailure.save }
        try write()
    }
}
