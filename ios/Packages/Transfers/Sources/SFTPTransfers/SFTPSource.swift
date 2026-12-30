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

    private typealias Reply = Result<TransferBlock, FileError>
    private let open: @Sendable () async throws(FileChannelError) -> any DownloadHandle
    private let closeDeadline: @Sendable () async -> Void
    private var handle: (any DownloadHandle)?
    private var reading: CheckedContinuation<Reply, Never>?
    private var result: Reply?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var deadline: Task<Void, Never>?
    private var working = false
    private var releasing = false
    private var expired = false
    private var finished = false
    private(set) var closed = false

    init(closeDeadline: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(5)) },
         open: @escaping @Sendable () async throws(FileChannelError) -> any DownloadHandle) {
        self.open = open
        self.closeDeadline = closeDeadline
    }

    func read() async throws(FileError) -> TransferBlock {
        guard !closed, !Task.isCancelled else {
            await close()
            throw .ended(.cancelled)
        }
        guard reading == nil else { throw .failed }
        if finished { return .end }
        let reply = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                reading = continuation
                working = true
                // Access abandons a cancelled call. Collect any late handle and close it here.
                Task { await step() }
            }
        } onCancel: { Task { await self.close() } }
        defer { if case .failure = reply { closed = true } }
        if case .failure(.ended(.identityMismatch)) = reply { throw .ended(.identityMismatch) }
        guard !Task.isCancelled, !closed else { throw .ended(.cancelled) }
        return try reply.get()
    }

    private func step() async {
        let reply: Reply
        do throws(FileChannelError) {
            guard !closed else { complete(.failure(.ended(.cancelled))); return }
            if handle == nil { handle = try await open() }
            guard !closed, let handle else { complete(.failure(.ended(.cancelled))); return }
            let piece = try await handle.next()
            finished = piece.last
            if piece.bytes.isEmpty { reply = finished ? .success(.end) : .failure(.failed) }
            else { reply = .success(.bytes(Data(piece.bytes))) }
        } catch {
            reply = .failure(SFTPTransfers.failure(error))
        }
        complete(reply)
    }

    private func complete(_ reply: Reply) {
        working = false
        result = reading == nil ? nil : reply
        if case .failure = reply { beginRelease() }
        else if finished || closed { beginRelease() }
        settle()
    }

    private func beginRelease() {
        if let handle {
            self.handle = nil
            releasing = true
            Task {
                await withCheckedContinuation { continuation in
                    DispatchQueue(label: "tailterm.download.close").async {
                        handle.close()
                        continuation.resume()
                    }
                }
                releasing = false
                settle()
            }
        }
        guard deadline == nil, !expired, working || releasing else { return }
        deadline = Task { [weak self, closeDeadline] in
            await closeDeadline()
            if !Task.isCancelled { await self?.expire() }
        }
    }

    private func expire() {
        expired = true
        settle()
    }

    private func settle() {
        guard expired || (!working && !releasing) else { return }
        deadline?.cancel()
        deadline = nil
        let reply = result ?? .failure(.ended(.cancelled))
        result = nil
        let reader = reading
        reading = nil
        reader?.resume(returning: reply)
        let done = waiters
        waiters.removeAll()
        for waiter in done { waiter.resume() }
    }

    func close() async {
        closed = true
        beginRelease()
        guard !expired, working || releasing else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
