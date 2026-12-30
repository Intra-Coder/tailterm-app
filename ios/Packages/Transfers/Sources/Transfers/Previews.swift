import FileListing
import Foundation

/// All batch decisions share the visit's isolation. Transport teardown can
/// hold a slot across batches without holding up local disk cleanup.
struct Previews {
    var tasks: [RemotePath: Task<Download, Never>] = [:]
    var waiting: [CheckedContinuation<Bool, Never>] = []
    var active = 0
    // Each suspended caller holds its own batch. Later events cannot
    // overwrite the cause of an earlier retirement.
    final class Batch { var reason: TransferFailure = .cancelled }
    var batch = Batch()
    var delivered: [RemotePath: URL] = [:]
    var draining: Task<Void, Never>?
    var afterCleanup: [CheckedContinuation<Bool, Never>] = []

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
            let resume = await withCheckedContinuation { previews.afterCleanup.append($0) }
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

    private func readPreview(_ path: RemotePath, batch id: Previews.Batch) async -> Download {
        let cancelled = Download(result: .failure(.cancelled))
        guard previews.batch === id else { return cancelled }
        if previews.active >= 4 {
            let granted = await withCheckedContinuation { previews.waiting.append($0) }
            guard granted else { return cancelled }
        } else {
            previews.active += 1
        }
        guard previews.batch === id else { previews.releaseSlot(); return cancelled }
        let result = await cache.download(path, source: source, limit: 64 * 1024 * 1024,
                                          lostIdentity: identityHandler)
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

    func retirePreviews(_ reason: TransferFailure = .cancelled) -> Task<Void, Never> {
        previews.batch.reason = reason
        previews.batch = Previews.Batch()
        if reason == .cancelled || reason == .identityMismatch {
            for url in previews.delivered.values { cache.remove(url) }
            previews.delivered = [:]
        }
        for request in previews.afterCleanup { request.resume(returning: false) }
        previews.afterCleanup = []
        if let draining = previews.draining { return draining }
        for request in previews.waiting { request.resume(returning: false) }
        previews.waiting = []
        let old = previews.tasks.values
        previews.tasks = [:]
        for task in old { task.cancel() }
        let cleanup = Task {
            for task in old {
                let download = await task.value
                if case .success(let url) = download.result { cache.remove(url) }
            }
            previews.draining = nil
            for request in previews.afterCleanup { request.resume(returning: true) }
            previews.afterCleanup = []
        }
        previews.draining = cleanup
        return cleanup
    }
}
