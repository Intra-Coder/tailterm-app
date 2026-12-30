import Foundation
import Observation
import SwiftUI
import Synchronization
import Transfers

struct DeviceTransferPrivacy: FilePrivacy {
    #if DEBUG && targetEnvironment(simulator)
    private static let requestedInodes = Mutex<Set<UInt64>>([])

    static func requestedProtection(for attributes: [FileAttributeKey: Any]) -> Bool {
        guard let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return false }
        return requestedInodes.withLock { $0.contains(inode) }
    }
    #endif

    func protect(_ url: URL) throws {
        let manager = FileManager.default
        let requested: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try manager.setAttributes(requested, ofItemAtPath: url.path)
        #if targetEnvironment(simulator)
        #if DEBUG
        // The simulator accepts this request without guaranteeing that it reports a protection class.
        if ProcessInfo.processInfo.environment["TAILTERM_TRANSFER_PRIVACY"] == "1",
           requested[.protectionKey] as? FileProtectionType == .complete {
            let attributes = try manager.attributesOfItem(atPath: url.path)
            if let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value {
                _ = Self.requestedInodes.withLock { $0.insert(inode) }
            }
        }
        #endif
        #else
        let attributes = try manager.attributesOfItem(atPath: url.path)
        guard attributes[.protectionKey] as? FileProtectionType == .complete else {
            throw CocoaError(.fileWriteNoPermission)
        }
        #endif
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
    #if DEBUG
    private(set) static var started = false
    #endif

    private let setup = Task { await TransferCache(in: .cachesDirectory, privacy: DeviceTransferPrivacy()) }
    private(set) var warning = false
    private(set) var cleaning = false

    private init() {
        #if DEBUG
        Self.started = true
        #endif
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
