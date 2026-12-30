import Access
import FileBrowser
import Synchronization
import Transfers

/// One slot per visit. The visit owner still opens and closes its connections.
public actor SFTPTransferLink {
    private nonisolated let current = Mutex<FileChannels?>(nil)
    private var observing: Task<Void, Never>?
    private var ending: Task<Void, Never>?
    private var newest: ObjectIdentifier?
    private var pending: [ObjectIdentifier: Installation] = [:]
    private var rejected: [ObjectIdentifier: Rejected] = [:]
    private var blocked = false

    public init() {}

    deinit { observing?.cancel() }

    public nonisolated var adapter: SFTPTransfers { SFTPTransfers { [weak self] in self?.current.withLock { $0 } } }

    private struct Installation {
        let result: Task<Bool, Never>
        var callers: [Caller]
    }

    private final class Rejected {
        weak var channels: FileChannels?
        init(_ channels: FileChannels) { self.channels = channels }
    }

    private final class Caller: Sendable {
        private let cancelled = Atomic(false)
        var active: Bool { !cancelled.load(ordering: .acquiring) }
        func cancel() { cancelled.store(true, ordering: .releasing) }
    }

    /// Supply the original end if replacing a link whose observer has not reported yet.
    /// Calls for the same channels share the outcome. True means the visit accepted those channels.
    /// The caller owns a rejected connection and must release it.
    @discardableResult
    public func replace(with next: FileChannels, endingPrevious: LinkEnd, for visit: Transfers,
                        recordEnd: @escaping @Sendable (LinkEnd) async -> Void = { _ in }) async -> Bool {
        if current.withLock({ $0 === next }) { return true }
        let key = ObjectIdentifier(next)
        guard rejected[key]?.channels == nil else { return false }
        if Task.isCancelled {
            if let existing = pending[key]?.result { return await existing.value }
            return reject(next)
        }
        guard !blocked else { return reject(next) }
        newest = key
        let caller = Caller()
        let result: Task<Bool, Never>
        if let shared = pending[key]?.result {
            pending[key]?.callers.append(caller)
            result = shared
        } else {
            if let old = current.withLock({ $0 }) {
                retire(old, end: endingPrevious, visit: visit, recordEnd: recordEnd)
            }
            result = Task { await install(next, for: visit, recordEnd: recordEnd) }
            pending[key] = Installation(result: result, callers: [caller])
        }
        return await withTaskCancellationHandler {
            await result.value
        } onCancel: { caller.cancel() }
    }

    private func install(_ next: FileChannels, for visit: Transfers,
                         recordEnd: @escaping @Sendable (LinkEnd) async -> Void) async -> Bool {
        let key = ObjectIdentifier(next)
        defer { pending[key] = nil }
        await ending?.value
        guard await visit.acceptsLinks, newest == key, !blocked,
              pending[key]?.callers.contains(where: \.active) == true else { return reject(next) }
        ending = nil
        current.withLock { $0 = next }
        observing = Task { [weak self, weak visit] in
            guard let end = await next.end(), !Task.isCancelled, let visit else { return }
            await self?.retire(next, end: end, visit: visit, recordEnd: recordEnd)
        }
        return true
    }

    private func reject(_ channels: FileChannels) -> Bool {
        // Once a caller may close this handle, no later call may install it.
        rejected = rejected.filter { $0.value.channels != nil }
        rejected[ObjectIdentifier(channels)] = Rejected(channels)
        return false
    }

    private func retire(_ old: FileChannels, end: LinkEnd, visit: Transfers,
                        recordEnd: @escaping @Sendable (LinkEnd) async -> Void) {
        guard current.withLock({ $0 === old }) else { return }
        current.withLock { $0 = nil }
        observing?.cancel()
        observing = nil
        let reason = end == .failed(.sftpUnavailable) ? .sftpLost : SFTPTransfers.visitEnd(end)
        if reason == .identityMismatch || reason == .machineRemoved { blocked = true }
        ending = Task {
            await recordEnd(end)
            await visit.send(.ended(reason))
        }
    }

    /// Stop observing when leaving. The caller also sends .close to Transfers.
    public func invalidate() {
        blocked = true
        current.withLock { $0 = nil }
        observing?.cancel()
        observing = nil
    }
}
