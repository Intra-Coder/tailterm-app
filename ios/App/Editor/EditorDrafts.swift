import Drafts
import Foundation
import Machines

enum EditorDrafts {
    /// Use the same installation writer as Proteção. Prepare the journal
    /// directory before any text is delivered to the package.
    static func open(on device: DeviceStorage) async throws -> DraftStore {
        try await device.apart {
            let store = try device.drafts()
            let folder = device.url("drafts")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw DraftError.storage }
            try DurableFile.protect(folder, directory: true)
            try DurableFile.synchronize(folder.deletingLastPathComponent(), directory: true)
            return store
        }
    }
}
