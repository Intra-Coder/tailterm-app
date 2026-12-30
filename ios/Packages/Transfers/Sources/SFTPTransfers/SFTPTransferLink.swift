import Access
import FileBrowser
import Synchronization
import Transfers

/// One slot per visit. The visit owner still opens and closes its connections.
public actor SFTPTransferLink {
    private nonisolated let current = Mutex<FileChannels?>(nil)
    private var observing: Task<Void, Never>?
    private var ending: Task<Void, Never>?
    private var revision = 0
    private var blocked = false

    public init() {}

    deinit { observing?.cancel() }

    public nonisolated var adapter: SFTPTransfers { SFTPTransfers { [weak self] in self?.current.withLock { $0 } } }

    /// Supply the original end if replacing a link whose observer has not reported yet.
    /// The caller owns a rejected connection and must release it.
    @discardableResult
    public func replace(with next: FileChannels, endingPrevious: LinkEnd, for visit: Transfers,
                        recordEnd: @escaping @Sendable (LinkEnd) async -> Void = { _ in }) async -> Bool {
        guard !blocked, !Task.isCancelled else { return false }
        if current.withLock({ $0 === next }) { return true }
        revision += 1
        let request = revision
        if let old = current.withLock({ $0 }) {
            retire(old, end: endingPrevious, visit: visit, recordEnd: recordEnd)
        }
        await ending?.value
        guard request == revision, !blocked, !Task.isCancelled else { return false }
        guard await visit.acceptsLinks, request == revision, !blocked, !Task.isCancelled else { return false }
        ending = nil
        current.withLock { $0 = next }
        observing = Task { [weak self, weak visit] in
            guard let end = await next.end(), !Task.isCancelled, let visit else { return }
            await self?.retire(next, end: end, visit: visit, recordEnd: recordEnd)
        }
        return true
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
