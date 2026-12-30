import Foundation
import Machines
import UIKit

/// One process-wide subscription source. Scene changes and explicit retries
/// re-read storage without polling or altering already authenticated sessions.
@MainActor
final class DeviceEvents {
    static let shared = DeviceEvents(available: { UIApplication.shared.isProtectedDataAvailable }, composition: .current)
    private let available: @MainActor () -> Bool
    private let composition: DeviceComposition
    private let prepare: @MainActor () throws -> Void
    private var started = false
    private var prepared = false
    /// What the storage kept from the list, until it can be read again.
    private var blocked = false
    private var list: MachineList?

    init(available: @escaping @MainActor () -> Bool, composition: DeviceComposition,
         prepare: (@MainActor () throws -> Void)? = nil) {
        self.available = available
        self.composition = composition
        self.prepare = prepare ?? { try composition.files.device.prepare() }
    }

    func start() {
        guard !started else { return }
        started = true
        changed()
    }

    /// The list asks again when the storage comes back, as the contract of Machines says.
    func attach(_ list: MachineList) {
        self.list = list
        changed()
    }

    func retry() { changed(retry: true) }

    @discardableResult
    func changed(retry: Bool = false, locking: Bool = false) -> Task<Void, Never>? {
        guard started else { return nil }
        composition.availability.value = !locking && available()
        if !prepared, composition.availability.value { prepared = (try? prepare()) != nil }
        // Without the folder there is nothing to observe, and a failure to create it is not damage.
        guard prepared else { blocked = true; return nil }
        return Task {
            let trust = composition.trust()
            await trust.protectedDataDidChange(retry: retry)
            guard await trust.recoveryStatus().problem == nil else { blocked = true; return }
            guard blocked else { return }
            blocked = false
            await list?.refresh()
        }
    }
}

extension Notification.Name {
    static let deviceStorageChanged = Notification.Name("device-storage-changed")
}
