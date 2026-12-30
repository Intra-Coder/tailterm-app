import FileBrowser
import FileListing
import Foundation

/// One actor per browser visit. Keep it across redraws. Accept Back even
/// while the task that sent .open or .retry is still waiting.
public actor Transfers {
    public typealias Source = @Sendable (RemotePath) -> any TransferSource
    public typealias Reconnect = @Sendable (
        @escaping @Sendable (VisitWait?) async -> Void
    ) async -> Result<Void, VisitEnd>

    public internal(set) var state = TransferState()
    let cache: TransferCache
    let source: Source
    private let reconnect: Reconnect
    private let identityChanged: @Sendable () async -> Void
    private var observers: [UUID: AsyncStream<TransferState>.Continuation] = [:]
    private var current: FileIntent?
    private var operation: Task<Void, Never>?
    private var closing: Teardown?
    private var attempt = 0
    var generation = 0
    var viewing: Opening?
    private(set) var terminal = false
    private var reconnecting = false
    private var disconnected = false
    var previews = Previews()
    var copying: Task<Download, Never>?
    var deliveries: [URL: Opening] = [:]

    public init(cache: TransferCache, reconnect: @escaping Reconnect = { _ in .failure(.dropped) },
                identityChanged: @escaping @Sendable () async -> Void = {}, source: @escaping Source) {
        self.cache = cache
        self.source = source
        self.reconnect = reconnect
        self.identityChanged = identityChanged
    }

    package var acceptsLinks: Bool { !terminal }

    public func states() -> AsyncStream<TransferState> {
        let id = UUID()
        let (stream, observer) = AsyncStream<TransferState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observer.yield(state)
        if state.phase == .closed || state.phase == .identityMismatch {
            observer.finish()
        } else {
            observers[id] = observer
            observer.onTermination = { [weak self] _ in Task { await self?.forget(id) } }
        }
        return stream
    }

    private func forget(_ id: UUID) { observers[id] = nil }

    public func takeOpening() -> Opening? {
        guard state.phase == .ready, let viewing else { return nil }
        state.opened = viewing
        publish(.viewing(viewing.viewer))
        return viewing
    }

    func publish(_ phase: TransferState.Phase) {
        state.phase = phase
        for observer in observers.values { observer.yield(state) }
        if phase == .closed || phase == .identityMismatch {
            for observer in observers.values { observer.finish() }
            observers = [:]
        }
    }

    public func send(_ event: TransferEvent) async {
        if terminal {
            if state.phase != .identityMismatch { await operation?.value }
            return
        }
        var next: FileIntent?
        var retryConnection = false
        var previewEnd: TransferFailure?
        var end: TransferState.Phase = .idle
        switch event {
        case .open(let file):
            guard file.viewer != nil else { return }
            if current?.destination == file.destination {
                switch state.phase {
                case .waitingForPrevious, .downloading, .waiting, .reconnecting: return
                default: break
                }
            }
            next = file
            disconnected = false
        case .retry:
            guard state.canRetry, let current else { return }
            next = current
            retryConnection = disconnected
        case .unavailable(let opening):
            guard viewing == opening else { return }
            end = .failed(.cannotOpen)
        case .dismiss:
            if state.sharing == .failed {
                state.sharing = .idle
                publish(state.phase)
                return
            }
            current = nil
        case .close:
            terminal = true
            previewEnd = .cancelled
            end = .closed
        case .ended(.identityMismatch):
            terminal = true
            previewEnd = .identityMismatch
            end = .identityMismatch
        case .ended(let reason):
            disconnected = true
            let failure = TransferFailure(.ended(reason))
            if viewing != nil || reconnecting {
                await retirePreviews(failure).value
                return
            }
            previewEnd = failure
            if current != nil {
                if case .failed = state.phase {
                    await retirePreviews(failure).value
                    return
                }
                end = .failed(failure)
            }
        }

        // Record the choice before a competing end event can observe it.
        if let next {
            current = next
            attempt += 1
            state = TransferState(phase: initialPhase(reconnect: retryConnection),
                                  viewer: next.viewer, name: next.originalName,
                                  total: next.size.flatMap { $0 > 0 ? $0 : nil }, attempt: attempt)
        }
        let cleanup = previewEnd.map { retirePreviews($0) }

        // Every replacement joins its predecessor's disk cleanup. Transport
        // teardown is a separate barrier so a stuck close cannot trap Back.
        generation += 1
        let id = generation
        let previous = operation
        previous?.cancel()
        let retiring = viewing
        viewing = nil
        state.opened = nil
        state.sharing = .idle
        let copy = copying
        copy?.cancel()
        reconnecting = false
        if previous != nil { publish(.cancelling) }
        let job = Task {
            await previous?.value
            if let copy { await discardCopy(copy) }
            if let retiring { await cache.remove(retiring.url) }
            await cleanup?.value
            guard id == generation, state.phase != .identityMismatch else { return }
            if let next {
                await start(next, reconnectFirst: retryConnection, id: id)
            } else if end == .identityMismatch {
                await mismatch()
            } else if case .failed = end {
                publish(end)
            } else {
                current = nil
                state = TransferState(attempt: attempt)
                publish(end)
            }
        }
        operation = job
        await withTaskCancellationHandler {
            await job.value
        } onCancel: { [next] in
            if next != nil { job.cancel() }
        }
        if generation == id { operation = nil }
    }

    private func initialPhase(reconnect: Bool) -> TransferState.Phase {
        if closing?.pending == true { return .waitingForPrevious }
        return reconnect ? .reconnecting : .downloading
    }

    private func start(_ file: FileIntent, reconnectFirst: Bool, id: Int) async {
        if closing?.pending == true { publish(.waitingForPrevious) }
        await closing?.waitUnlessCancelled()
        guard id == generation else { return }
        if Task.isCancelled { reset(); return }
        closing = nil
        publish(reconnectFirst ? .reconnecting : .downloading)
        if reconnectFirst {
            reconnecting = true
            let result = await waitForReconnect(id: id)
            guard !terminal else { return }
            guard id == generation else { return }
            reconnecting = false
            guard let result, !Task.isCancelled else { reset(); return }
            if case .failure(let end) = result {
                publish(.failed(.visit(end)))
                return
            }
            disconnected = false
            publish(.downloading)
        }
        let download = await cache.download(file.destination, source: source, lostIdentity: identityHandler) { bytes in
            await self.progress(bytes, id: id)
        }
        await finishDownload(download, file: file, id: id)
    }

    private func waitForReconnect(id: Int) async -> Result<Void, VisitEnd>? {
        let (results, reply) = AsyncStream<Result<Void, VisitEnd>>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let work = Task { [weak self, reconnect] in
            let result = await reconnect { [weak self] wait in await self?.waiting(wait, id: id) }
            if case .failure(.identityMismatch) = result {
                await self?.reconnectMismatch(id: id)
            } else {
                reply.yield(result)
            }
            reply.finish()
        }
        return await withTaskCancellationHandler {
            var results = results.makeAsyncIterator()
            return await results.next()
        } onCancel: {
            work.cancel()
        }
    }

    private func reconnectMismatch(id: Int) async {
        guard !terminal else { return }
        if id == generation, reconnecting {
            await mismatch()
        } else {
            // An obsolete dial can still invalidate the identity of this visit.
            await send(.ended(.identityMismatch))
        }
    }

    func finishDownload(_ download: Download, file: FileIntent, id: Int) async {
        closing = download.closing
        if case .failure(.identityMismatch) = download.result {
            if !terminal { await mismatch() }
            return
        }
        guard id == generation, !Task.isCancelled else {
            if case .success(let url) = download.result { await cache.remove(url) }
            if id == generation { reset() }
            return
        }
        switch download.result {
        case .success(let url):
            guard let viewer = file.viewer else {
                await cache.remove(url)
                if id == generation { reset() }
                return
            }
            viewing = Opening(viewer: viewer, url: url)
            if state.total != nil { state.total = state.received == 0 ? nil : state.received }
            publish(.ready)
        case .failure(let failure):
            if case .visit = failure { disconnected = true }
            if failure == .dropped { disconnected = true }
            if disconnected { await retirePreviews(failure).value }
            if id == generation { publish(.failed(failure)) }
        }
    }

    private func reset() {
        current = nil
        state = TransferState(attempt: attempt)
        publish(.idle)
    }

    private func mismatch() async {
        terminal = true
        current = nil
        await retirePreviews(.identityMismatch).value
        publish(.identityMismatch)
        await identityChanged()
    }

    private func progress(_ bytes: UInt64, id: Int) {
        guard generation == id else { return }
        state.received = bytes
        if let total = state.total, bytes > total { state.total = nil }
        publish(.downloading)
    }

    private func waiting(_ wait: VisitWait?, id: Int) {
        guard !terminal, generation == id, reconnecting else { return }
        publish(wait.map(TransferState.Phase.waiting) ?? .reconnecting)
    }

    // A cancelled reader may still discover a changed host key while
    // tearing down. Finish this notification before admitting a successor.
    var identityHandler: @Sendable () async -> Void {
        { [weak self] in await self?.send(.ended(.identityMismatch)) }
    }
}
