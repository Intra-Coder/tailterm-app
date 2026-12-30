import Drafts
import Foundation
import Machines

extension RemovalDrafts {
    /// nil when the drafts, the identities or the registrations cannot be read: unknown is never none.
    /// Both `hasDrafts` and `drafts` wait for the disk, so none of the threads of the tasks does it.
    static func read(_ removal: Removal, device: DeviceStorage, trust: TrustStore) async -> RemovalDrafts? {
        guard let some = try? await device.apart({ try device.hasDrafts() }) else { return nil }
        guard some else {
            // Opening the drafts would create their key just to count nothing.
            return RemovalDrafts { guard try await !device.apart({ try device.hasDrafts() }) else { throw TrustError.stale } }
        }
        guard let store = try? await device.apart({ try device.drafts() }), let roster = await trust.roster(),
              let shown = try? await store.inventory(removal, roster: roster) else { return nil }
        return RemovalDrafts(texts: shown.texts, uncertain: shown.uncertain.count, unreadable: shown.unreadable,
                             unattributed: shown.unattributed, marks: shown.marks) {
            do { try await store.removeAll(shown) { try trust.currentEpoch(of: $0) } }
            catch DraftError.stale { throw TrustError.stale }
        }
    }
}
