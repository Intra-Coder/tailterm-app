import FileBrowser
import FileListing
import Foundation

struct Download: Sendable {
    let result: Result<URL, TransferFailure>
    var closing: Teardown?
}

/// A visit has at most one waiter, including across replacements. An
/// abandoned wait must not leave a task behind forever if close gets stuck.
actor Teardown {
    private let task: Task<Void, Never>
    private var finished = false
    private var waiter: AsyncStream<Void>.Continuation?

    init(_ task: Task<Void, Never>) {
        self.task = task
        Task { await task.value; await complete() }
    }

    private func complete() {
        finished = true
        waiter?.finish()
        waiter = nil
    }

    func waitUnlessCancelled() async {
        guard !finished else { return }
        let (done, signal) = AsyncStream<Void>.makeStream()
        waiter = signal
        for await _ in done {}
        waiter = nil
    }

    func wait() async { await task.value }
}

/// One outstanding demand. A stuck adapter retains only the transport work,
/// never a partial file, the visit, or an unbounded queue of bytes.
private struct Reader {
    let requests: AsyncStream<Void>.Continuation
    let replies: AsyncStream<Result<TransferBlock, FileError>>
    let worker: Task<Bool, Never>
    let handle: any TransferSource

    init(_ handle: any TransferSource) {
        self.handle = handle
        let (demands, request) = AsyncStream<Void>.makeStream()
        let (blocks, reply) = AsyncStream<Result<TransferBlock, FileError>>.makeStream()
        requests = request
        replies = blocks
        worker = Task {
            defer { reply.finish() }
            for await _ in demands {
                do throws(FileError) {
                    let block = try await handle.read()
                    reply.yield(.success(block))
                    if case .end = block { return false }
                } catch {
                    reply.yield(.failure(error))
                    if case .ended(.identityMismatch) = error { return true }
                    return false
                }
            }
            return false
        }
    }

    func close(lostIdentity: @escaping @Sendable () async -> Void = {}) -> Teardown {
        requests.finish()
        worker.cancel()
        return Teardown(Task { [handle, worker] in
            async let stopped: Void = handle.close()
            if await worker.value { await lostIdentity() }
            await stopped
        })
    }

    func copy(to output: Partial, limit: UInt64?, progress: @Sendable (UInt64) async -> Void) async throws {
        var count: UInt64 = 0
        requests.yield(())
        for await result in replies {
            try Task.checkCancellation()
            switch try result.get() {
            case .end: return
            case .bytes(let data):
                guard !data.isEmpty else { throw TransferFailure.download }
                let (next, overflow) = count.addingReportingOverflow(UInt64(data.count))
                guard !overflow, next <= (limit ?? .max) else { throw TransferFailure.tooLarge }
                try output.append(data)
                count = next
                await progress(count)
                try Task.checkCancellation()
                requests.yield(())
            }
        }
        throw CancellationError()
    }
}

extension TransferCache {
    @concurrent
    func download(_ target: RemotePath, source: Transfers.Source, limit: UInt64? = nil,
                  lostIdentity: @escaping @Sendable () async -> Void = {},
                  progress: @Sendable (UInt64) async -> Void = { _ in }) async -> Download {
        guard !Task.isCancelled else { return Download(result: .failure(.cancelled)) }
        let output = Partial(self)
        var closing: Teardown?
        do {
            try output.create()
            let reader = Reader(source(target))
            do {
                try await reader.copy(to: output, limit: limit, progress: progress)
            } catch {
                // Only cancellation can abandon a reply from an in-flight read.
                closing = error is CancellationError ? reader.close(lostIdentity: lostIdentity) : reader.close()
                throw error
            }
            closing = reader.close()
            await closing?.waitUnlessCancelled()
            try Task.checkCancellation()
            return Download(result: .success(try output.publish(target.safeSuffix)))
        } catch {
            let failure: TransferFailure
            switch error {
            case let remote as FileError: failure = TransferFailure(remote)
            case let known as TransferFailure: failure = known
            case is CancellationError: failure = .cancelled
            default: failure = TransferFailure(local: error)
            }
            output.discard()
            return Download(result: .failure(failure), closing: closing)
        }
    }
}
