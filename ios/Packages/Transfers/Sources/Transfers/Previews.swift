import FileListing
import Foundation

/// All batch decisions share the visit's isolation. Transport teardown can
/// hold a slot across batches without holding up local disk cleanup.
struct Previews {
    var tasks: [RemotePath: Task<Download, Never>] = [:]
    struct Waiter {
        let token: UUID?
        let continuation: CheckedContinuation<Bool, Never>
        func resume(returning value: Bool) { continuation.resume(returning: value) }
    }
    var waiting: [Waiter] = []
    var individual: [UUID: Task<Download, Never>] = [:]
    var copies: [URL] = []
    // A drop can lose a partial before the document asks for its report.
    // Concurrent clears share the same report until the drain finishes.
    final class Report {
        var failed = false
        var requested = false
    }
    var report = Report()
    var active = 0
    // Each suspended caller holds its own batch. Later events cannot
    // overwrite the cause of an earlier retirement.
    final class Batch { var reason: TransferFailure = .cancelled }
    var batch = Batch()
    var delivered: [RemotePath: URL] = [:]
    var retired: [URL] = []
    var draining: Task<Void, Never>?
    var afterCleanup: [Waiter] = []

    mutating func releaseSlot() {
        if waiting.isEmpty { active -= 1 }
        else { waiting.removeFirst().resume(returning: true) }
    }
}

extension Transfers {
    public func preview(_ path: RemotePath) async throws(TransferFailure) -> URL {
        guard !terminal, !Task.isCancelled else { throw .cancelled }
        let id = previews.batch
        if previews.draining != nil {
            let resume = await withCheckedContinuation { previews.afterCleanup.append(.init(token: nil, continuation: $0)) }
            guard resume, id === previews.batch, !terminal, !Task.isCancelled else { throw id.reason }
        }
        if let url = previews.delivered[path] { return url }
        let job: Task<Download, Never>
        if let existing = previews.tasks[path] {
            job = existing
        } else {
            job = Task { await readPreview(path, batch: id) }
            previews.tasks[path] = job
        }
        let download = await job.value
        if case .failure(.identityMismatch) = download.result {
            await send(.ended(.identityMismatch))
            throw state.phase == .closed ? .cancelled : .identityMismatch
        }
        guard id === previews.batch, !terminal else { throw id.reason }
        if case .success(let url) = download.result {
            previews.delivered[path] = url
            previews.tasks[path] = nil
        }
        if case .failure = download.result, previews.tasks[path] == job { previews.tasks[path] = nil }
        return try download.result.get()
    }

    // MarkdownPreview already coalesces occurrences. Each new demand needs
    // fresh bytes, its own admission decision and its own cancellation.
    package func preview(_ path: RemotePath, limit: UInt64, pinned: Source? = nil,
                         accept: @escaping Admission) async throws(TransferFailure) -> URL {
        guard !Task.isCancelled, !terminal else { throw .cancelled }
        let token = UUID()
        let result = await withTaskCancellationHandler {
            await attempt(path, token: token, limit: limit, pinned: pinned, accept: accept)
        } onCancel: {
            Task { await self.interrupt(token) }
        }
        return try result.get()
    }

    private func attempt(_ path: RemotePath, token: UUID, limit: UInt64, pinned: Source?,
                         accept: @escaping Admission) async -> Result<URL, TransferFailure> {
        let batch = previews.batch
        if let _ = previews.draining {
            let resume = await withCheckedContinuation {
                previews.afterCleanup.append(.init(token: token, continuation: $0))
            }
            guard resume, batch === previews.batch else { return .failure(batch.reason) }
        }
        guard !Task.isCancelled else { return .failure(.cancelled) }
        let job = Task {
            await readPreview(path, batch: batch, token: token, limit: limit, pinned: pinned, accept: accept)
        }
        previews.individual[token] = job
        let result = await job.value
        previews.individual[token] = nil
        if case .failure(.identityMismatch) = result.result {
            await send(.ended(.identityMismatch))
            return .failure(state.phase == .closed ? .cancelled : .identityMismatch)
        }
        guard batch === previews.batch else { return .failure(batch.reason) }
        if case .success(let url) = result.result {
            if Task.isCancelled {
                let report = previews.report
                // A concurrent clear must join this removal and see its report.
                let removal = Task<Download, Never> {
                    if await cache.remove(url) { report.failed = true }
                    return Download(result: .failure(.cancelled))
                }
                previews.individual[token] = removal
                let cancelled = await removal.value
                previews.individual[token] = nil
                return cancelled.result
            }
            previews.copies.append(url)
        }
        return result.result
    }

    private func interrupt(_ token: UUID) {
        previews.individual[token]?.cancel()
        if let index = previews.waiting.firstIndex(where: { $0.token == token }) {
            previews.waiting.remove(at: index).resume(returning: false)
        }
        if let index = previews.afterCleanup.firstIndex(where: { $0.token == token }) {
            previews.afterCleanup.remove(at: index).resume(returning: false)
        }
    }

    private func readPreview(_ path: RemotePath, batch id: Previews.Batch, token: UUID? = nil,
                             limit: UInt64 = .max, pinned: Source? = nil, accept: @escaping Admission = { _ in true }) async -> Download {
        let cancelled = Download(result: .failure(.cancelled))
        guard previews.batch === id, !Task.isCancelled else { return cancelled }
        if previews.active >= 4 {
            let granted = await withCheckedContinuation { previews.waiting.append(.init(token: token, continuation: $0)) }
            guard granted else { return cancelled }
        } else {
            previews.active += 1
        }
        guard previews.batch === id, !Task.isCancelled else { previews.releaseSlot(); return cancelled }
        let result = await cache.download(path, source: pinned ?? source, limit: min(limit, 64 * 1024 * 1024), accept: accept,
                                          lostIdentity: identityHandler)
        if result.cleanupFailed { previews.report.failed = true }
        if let closing = result.closing {
            Task { [weak self] in
                await closing.wait()
                await self?.releasePreviewSlot()
            }
        } else {
            previews.releaseSlot()
        }
        return result
    }

    private func releasePreviewSlot() { previews.releaseSlot() }

    public func cancelPreviews() async {
        await retirePreviews().value
    }

    package func clearPreviews() async -> Bool {
        let report = previews.report
        report.requested = true
        await retirePreviews().value
        return report.failed
    }

    func retirePreviews(_ reason: TransferFailure = .cancelled) -> Task<Void, Never> {
        previews.batch.reason = reason
        previews.batch = Previews.Batch()
        if reason == .cancelled || reason == .identityMismatch {
            previews.retired.append(contentsOf: previews.delivered.values)
            previews.delivered = [:]
            previews.retired.append(contentsOf: previews.copies)
            previews.copies.removeAll()
        }
        for request in previews.afterCleanup { request.resume(returning: false) }
        previews.afterCleanup = []
        if let draining = previews.draining { return draining }
        for request in previews.waiting { request.resume(returning: false) }
        previews.waiting = []
        let old = Array(previews.tasks.values) + previews.individual.values
        previews.individual = [:]
        previews.tasks = [:]
        for task in old { task.cancel() }
        let cleanup = Task {
            for task in old {
                let download = await task.value
                if case .success(let url) = download.result { previews.retired.append(url) }
            }
            // Another retirement may revoke delivered URLs while this batch drains.
            while let url = previews.retired.popLast() {
                if await cache.remove(url) { previews.report.failed = true }
            }
            if previews.report.requested { previews.report = Previews.Report() }
            previews.draining = nil
            for request in previews.afterCleanup { request.resume(returning: true) }
            previews.afterCleanup = []
        }
        previews.draining = cleanup
        return cleanup
    }
}
