import Foundation
import Machines
import Observation
import UIKit

/// One process-wide subscription source. Scene changes and explicit retries
/// re-read storage without polling or altering already authenticated sessions.
/// The windows read here what the storage of the device can do now.
@Observable @MainActor
final class DeviceEvents {
    static let shared = DeviceEvents(available: { UIApplication.shared.isProtectedDataAvailable },
                                     active: { UIApplication.shared.applicationState == .active }, composition: .current)

    /// The last answer with the device unlocked. nil also before the first one.
    private(set) var problem: RecoveryProblem?
    private(set) var preparation = PreparationState.waiting
    /// A state of its own, never a failure: whatever a window showed stays there.
    private(set) var locked = false
    private(set) var retrying = false
    /// Counts the finished retries, so that a window can announce one that failed again.
    private(set) var retries = 0

    private let available: @MainActor () -> Bool
    private let active: @MainActor () -> Bool
    private let composition: DeviceComposition
    private let folder: ProtectedFolder
    private let trust: @MainActor () -> TrustStore
    private let startup = ProtectedStartup<DeviceStorage>()
    private var started = false
    /// The last turn asked of the folder. Those before it are over when it is.
    private var preparing: Task<Void, Never>?
    private var watching = false
    /// What the storage kept from the list, until it can be read again.
    private var blocked = false
    /// What was read before the last lock says nothing about the files now.
    private var locks = 0
    /// Something was read since the last lock.
    private var settled = false
    /// The trust told something in between.
    private var missed = false
    private var rereadList: (@MainActor () async -> Void)?
    private var refreshList: (@MainActor () async -> Void)?

    init(available: @escaping @MainActor () -> Bool, active: @escaping @MainActor () -> Bool = { true },
         composition: DeviceComposition, trust: TrustStore? = nil, prepare: (@Sendable () throws -> Void)? = nil) {
        self.available = available
        self.active = active
        self.composition = composition
        // Only a test brings its own. The product has one for the process.
        self.trust = { trust ?? composition.trust() }
        folder = ProtectedFolder(prepare: prepare ?? { try composition.prepare() })
    }

    /// Returns after the folder had its turn, also for whoever asks while it runs. A list that opens before
    /// that would take a clean device for a failure.
    func start() async {
        if !started {
            started = true
            changed()
        }
        _ = await preparing?.value
    }

    /// The list asks again when the storage comes back, as the contract of Machines says.
    func attach(_ list: MachineList) {
        attach(reread: { await list.reread() }, refresh: { await list.refresh() })
    }

    func attach(reread: @escaping @MainActor () async -> Void, refresh: @escaping @MainActor () async -> Void) {
        rereadList = reread
        refreshList = refresh
        changed()
    }

    @discardableResult
    func retry() -> Task<Void, Never>? {
        guard !retrying else { return nil }
        return changed(retry: true)
    }

    @discardableResult
    func changed(retry: Bool = false, locking: Bool = false) -> Task<Void, Never>? {
        guard started else { return nil }
        locked = locking || !available()
        composition.availability.value = !locked
        guard !locked else {
            blocked = true
            locks += 1
            settled = false
            return nil
        }
        guard active() else {
            if startup.value == nil { blocked = true }
            return nil
        }
        retrying = retrying || retry
        let lock = locks
        if startup.value == nil { preparing = Task { await prepareFolder(since: lock) } }
        let preparing = preparing
        return Task {
            await preparing?.value
            guard lock == locks, !locked, available() else { finishRetry(retry); return }
            // Without the folder there is nothing to observe, and a failure to create it is not damage.
            guard startup.value != nil else {
                finishRetry(retry)
                await rereadList?()
                return
            }
            let trust = trust()
            show(await trust.protectedDataDidChange(retry: retry), since: lock)
            if lock == locks, !settled {
                settled = true
                if missed {
                    missed = false
                    show(await trust.recoveryStatus(), since: lock)
                }
            }
            finishRetry(retry)
            guard lock == locks, !locked, available() else { return }
            watch(trust)
            // What the owner added may be readable even when the rest is not.
            guard problem == nil, blocked else { await rereadList?(); return }
            blocked = false
            await refreshList?()
        }
    }

    private func finishRetry(_ retry: Bool) {
        if retry { retrying = false; retries += 1 }
    }

    /// The disk has its turn outside the main thread. Whoever waits for this finds the answer already told.
    private func prepareFolder(since lock: Int) async {
        var failure: (any Error)?
        do { _ = try await folder.prepare(unlocked: !locked) } catch { failure = error }
        // An answer from before a lock, told already or not, says nothing about the storage now.
        // The next event asks again.
        let current = lock == locks && available()
        if current {
            startup.prepare(active: true, unlocked: available) {
                if let failure { throw failure }
                return composition.files.device
            }
            preparation = startup.state
        }
        guard startup.value == nil else { return }
        blocked = true
        if current { settled = true }
    }

    /// A list from when the device was locked, or not read yet since then: the window keeps what it had.
    func holds(_ state: MachineListState) -> Bool {
        (locked || !settled) && state.manualCondition == .unavailableNow
    }

    /// Other problems appear in the middle of an operation, with no event of the system.
    /// Reading again here would be another event, and with a storage that comes and goes, forever.
    private func watch(_ trust: TrustStore) {
        guard !watching else { return }
        watching = true
        Task { [weak self] in
            for await status in await trust.recoveryStates() {
                guard let self else { return }
                if settled { show(status.problem) } else { missed = true }
            }
        }
    }

    private func show(_ status: RecoveryStatus, since lock: Int) {
        guard lock == locks else { return }
        show(status.problem)
    }

    private func show(_ current: RecoveryProblem?) {
        // An answer from when the device locked says nothing about the files.
        guard !locked, available() else { blocked = true; return }
        if current != nil { blocked = true }
        if problem != current { problem = current }
    }
}

extension Notification.Name {
    static let deviceStorageChanged = Notification.Name("device-storage-changed")
}
