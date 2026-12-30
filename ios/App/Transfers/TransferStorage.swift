import Foundation
import Observation
import SwiftUI
import Transfers

struct DeviceTransferPrivacy: FilePrivacy {
    func protect(_ url: URL) throws {
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.protectionKey] as? FileProtectionType == .complete else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    func excludeFromBackup(_ url: URL) throws {
        var item = url
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try item.setResourceValues(attributes)
        item.removeAllCachedResourceValues()
        guard try item.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }
}

/// One cache and one cleanup observer for the process, including additional windows.
@MainActor @Observable
final class TransferStorage {
    static let shared = TransferStorage()

    private let setup = Task { await TransferCache(in: .cachesDirectory, privacy: DeviceTransferPrivacy()) }
    private(set) var warning = false
    private(set) var cleaning = false

    private init() {
        Task { [setup] in
            let cache = await setup.value
            for await warning in cache.cleanupChanges {
                if warning && !self.warning {
                    AccessibilityNotification.Announcement("Uma cópia temporária ficou neste aparelho").post()
                }
                self.warning = warning
            }
        }
    }

    var cache: TransferCache { get async { await setup.value } }

    func retry() async {
        guard !cleaning else { return }
        cleaning = true
        defer { cleaning = false }
        let cache = await cache
        await cache.retryCleanup()
        warning = cache.cleanupWarning
    }
}
