@_spi(PrivateRoute) import Access
import Synchronization

/// Only PrivateRoute issues this capability. Copies share the same claim and retained loss.
public final class VerifiedLink: Sendable, Redacted {
    public let attempt: RouteAttempt
    private let stream: RouteStream
    private let taken = Mutex(false)

    init(_ attempt: RouteAttempt, stream: RouteStream) {
        self.attempt = attempt
        self.stream = stream
    }

    public var loss: RouteError? { get async { await stream.loss } }

    @_spi(RFB) public func consume() -> RouteStream? {
        taken.withLock { used in
            guard !used else { return nil }
            used = true
            return stream
        }
    }

    public func close() async { await stream.cancel() }

    /// Join the release initiated by the motor after its terminal event.
    public func waitForRelease() async { await stream.joinRelease() }

    deinit {
        if !taken.withLock({ $0 }) { Task { [stream] in await stream.close() } }
    }
}

/// The motor's half of the handoff. No public socket, address, or channel constructor.
@_spi(RFB) public actor RouteStream {
    private let ssh: AuthenticatedLink
    private let channel: LoopbackChannel
    private let clock: AccessClock
    public nonisolated let deadline: Duration
    private let lost: @Sendable (RouteError) -> Void
    private var notify: (@Sendable (RouteError) -> Void)?
    private var alarm: Task<Void, Never>?
    private var watching: Task<Void, Never>?
    private var announcedLoss: RouteError?
    private var closing: Task<Void, Never>?
    private var releaseWaiters: [CheckedContinuation<Task<Void, Never>, Never>] = []
    private var awaitingPassword = true
    private var readingResult = false
    private var eof = false
    private var bytes: ArraySlice<UInt8> = []
    private var reader: CheckedContinuation<Void, Never>?
    private var space: CheckedContinuation<Void, Never>?
    private let record: EndRecord

    /// The record of the whole attempt, the same one that Access writes to before it waits for the
    /// transport to close. The owner's own close is not a loss.
    public var loss: RouteError? {
        guard let cause = record.cause, cause != .closed else { return nil }
        return RouteError(cause)
    }

    init(_ ssh: AuthenticatedLink, _ channel: LoopbackChannel, record: EndRecord, clock: AccessClock,
         deadline: Duration, lost: @escaping @Sendable (RouteError) -> Void) {
        self.ssh = ssh
        self.channel = channel
        self.record = record
        self.clock = clock
        self.deadline = deadline
        self.lost = lost
    }

    public nonisolated var now: Duration { clock.now() }

    public nonisolated func wait(until limit: Duration) async throws {
        let left = limit - now
        if left > .zero { try await clock.sleep(left) }
    }

    func watch() {
        watching = Task { [weak self, changes = record.changes] in
            for await cause in changes {
                switch cause {
                case .access(.dropped), .access(.unreachable), .access(.hostKeyMismatch), .access(.identityReplaced):
                    await self?.recorded(cause)
                default: break
                }
            }
        }
        // Keep the original close ordering for other causes.
        Task { [weak self, ssh] in
            if case .failed(let reason) = await ssh.end() { await self?.recorded(.access(reason)) }
        }
        Task { await receive() }
        alarm = Task {
            do { try await wait(until: deadline) } catch { return }
            if !Task.isCancelled { await stop(.deadline) }
        }
    }

    private func recorded(_ cause: EndRecord.Cause) {
        guard cause != .closed else { return }
        // Only the channel reader knows which reply bytes preceded a generic drop.
        if readingResult && cause == .access(.dropped) { return }
        if closing == nil { beginRelease(cause) }
        else { announceLoss() }
    }

    /// The handoff. Until here the first cause on record stands, and it is returned. From here the
    /// motor decides, and owns the same deadline, including its password pause.
    public func attach(_ onLoss: @escaping @Sendable (RouteError) -> Void) async -> RouteError? {
        alarm?.cancel()
        let cause = record.check()
        record.clearLimit()
        guard let cause else {
            notify = onLoss
            return nil
        }
        // Not awaited: the motor announces the end before anyone waits for the release.
        if closing == nil { Task { await stop(cause) } }
        return RouteError(cause)
    }

    public func passwordSupplied() { awaitingPassword = false }

    // Keep reading even before attachment and while waiting for the password: EOF can
    // arrive behind the greeting. Bound speculative reads and backpressure large frames.
    private func receive() async {
        while closing == nil {
            if bytes.count >= 128 * 1024 {
                guard !awaitingPassword else { await stop(.access(.dropped)); return }
                await withCheckedContinuation { space = $0 }
                continue
            }
            let output = await channel.read()
            guard closing == nil else { return }
            switch output {
            case .stdout(let chunk):
                bytes.append(contentsOf: chunk)
                reader?.resume()
                reader = nil
            case .ended(.eof) where !awaitingPassword && reader == nil,
                 .ended(.lost(.dropped)) where readingResult && reader == nil:
                // After the password, the motor continuously reads. A normal EOF
                // follows the bytes already delivered, including SecurityResult.
                // A specific loss (especially a rekey) still invalidates immediately.
                eof = true
                return
            case .ended(.lost(let reason)): await stop(.access(reason))
            default: await stop(.access(.dropped))
            }
        }
    }

    public func read(upTo limit: Int) async throws -> [UInt8] {
        while closing == nil && bytes.isEmpty {
            if eof { beginRelease(.access(.dropped)); break }
            await withTaskCancellationHandler {
                await withCheckedContinuation { reader = $0 }
            } onCancel: { Task { await self.cancel() } }
        }
        try check(drainingReply: readingResult)
        let part = Array(bytes.prefix(limit))
        bytes.removeFirst(part.count)
        space?.resume()
        space = nil
        return part
    }

    public func write(_ message: [UInt8]) async throws {
        // The next client message starts initialization, after SecurityResult.
        readingResult = false
        try await send { [channel] () async throws(AccessError) in try await channel.write(message) }
    }

    public func writeResponse(_ fill: @escaping @Sendable (inout [UInt8]) throws -> Void) async throws {
        readingResult = true
        try await send { [channel] () async throws(AccessError) in try await channel.writeResponse(fill) }
    }

    private func send(_ work: () async throws(AccessError) -> Void) async throws {
        try check()
        do throws(AccessError) { try await work() }
        catch {
            if closing == nil && !Task.isCancelled && (error != .cancelled || loss != nil) {
                beginRelease(.access(error == .channelEnded ? .dropped : error))
            }
            throw loss ?? .access(.cancelled)
        }
        try check(drainingReply: readingResult)
    }

    private func check(drainingReply: Bool = false) throws(RouteError) {
        if let loss, !(drainingReply && closing == nil && loss == .access(.dropped)) { throw loss }
        guard closing == nil, !Task.isCancelled else { throw .access(.cancelled) }
    }

    func cancel() async { await stop(.access(.cancelled)) }
    public func close() async { await stop(.closed) }

    func joinRelease() async {
        let task: Task<Void, Never>
        if let closing { task = closing }
        else { task = await withCheckedContinuation { releaseWaiters.append($0) } }
        await task.value
    }

    private func stop(_ cause: EndRecord.Cause) async {
        await beginRelease(cause).value
    }

    /// The reader and writer must see the stored cause without joining a blocked close.
    @discardableResult
    private func beginRelease(_ cause: EndRecord.Cause) -> Task<Void, Never> {
        if let closing { return closing }
        // Read before the release begins, which may report another key at once.
        let standing = record.record(cause)
        alarm?.cancel()
        bytes = []
        channel.close()
        let closing = Task { [ssh, weak self] in
            await ssh.close()
            await self?.released()
        }
        self.closing = closing
        for waiter in releaseWaiters { waiter.resume(returning: closing) }
        releaseWaiters.removeAll()
        reader?.resume()
        reader = nil
        space?.resume()
        space = nil
        announceLoss(standing)
        return closing
    }

    private func announceLoss(_ standing: EndRecord.Cause? = nil) {
        guard let cause = standing ?? record.cause, cause != .closed else { return }
        let loss = RouteError(cause)
        guard loss != announcedLoss else { return }
        announcedLoss = loss
        notify?(loss)
        lost(loss)
    }

    private func released() {
        // A key check already in progress may have updated the record during release.
        announceLoss()
        notify = nil
        watching?.cancel()
        watching = nil
    }
}
