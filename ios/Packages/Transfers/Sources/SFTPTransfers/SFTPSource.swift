import Access
import FileBrowser
import Foundation
import Transfers

protocol DownloadHandle: Sendable {
    func next() async throws(FileChannelError) -> (bytes: [UInt8], last: Bool)
    func close()
}

extension FileDownload: DownloadHandle {}

actor SFTPSource: TransferSource, CustomReflectable {
    nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }

    private let open: @Sendable () async throws(FileChannelError) -> any DownloadHandle
    private var handle: (any DownloadHandle)?
    private var operation: Task<Result<TransferBlock, FileError>, Never>?
    private var closing: Task<Void, Never>?
    private var finished = false
    private(set) var closed = false

    init(open: @escaping @Sendable () async throws(FileChannelError) -> any DownloadHandle) {
        self.open = open
    }

    func read() async throws(FileError) -> TransferBlock {
        guard !closed, !Task.isCancelled else {
            await close()
            throw .ended(.cancelled)
        }
        guard operation == nil else { throw .failed }
        if finished { return .end }
        // Access abandons a cancelled call. Keep its actual completion observable.
        let work = Task { await step() }
        operation = work
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: { Task { await self.close() } }
        operation = nil
        if case .failure(.ended(.identityMismatch)) = result {
            await close()
            throw .ended(.identityMismatch)
        }
        if Task.isCancelled || closed {
            await close()
            throw .ended(.cancelled)
        }
        if case .failure = result { await close() }
        return try result.get()
    }

    private func step() async -> Result<TransferBlock, FileError> {
        do throws(FileChannelError) {
            guard !closed else { return .failure(.ended(.cancelled)) }
            if handle == nil { handle = try await open() }
            guard !closed, let handle else {
                await release()
                return .failure(.ended(.cancelled))
            }
            let piece = try await handle.next()
            finished = piece.last
            if finished { await release() }
            if piece.bytes.isEmpty { return finished ? .success(.end) : .failure(.failed) }
            return .success(.bytes(Data(piece.bytes)))
        } catch {
            return .failure(SFTPTransfers.failure(error))
        }
    }

    private func release() async {
        if let handle {
            self.handle = nil
            closing = Task {
                await withCheckedContinuation { continuation in
                    DispatchQueue(label: "tailterm.download.close").async {
                        handle.close()
                        continuation.resume()
                    }
                }
            }
        }
        await closing?.value
    }

    func close() async {
        closed = true
        let pending = operation
        await release()
        _ = await pending?.value
    }
}
