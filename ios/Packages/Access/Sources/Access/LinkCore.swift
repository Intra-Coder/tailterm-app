import Dispatch
import Machines
import Synchronization

/// One connection from its first SSH byte to its end. Follows the transport's events, reports to
/// the record of its attempt and closes once. The first trusted key is the only one until the end.
final class LinkCore: Sendable {
    private struct State {
        var key: HostKeyBlob?
        var closing = false
        var loopbackOpened = false
    }

    let connection: any SSHConnection
    let purpose: LoginPurpose
    private let record: EndRecord
    private let state = Mutex(State())
    private let login = Promise<Bool>()
    private let shutdown = Mutex<Task<Void, Never>?>(nil)

    /// A local close and the final transport event can race. Both await the same release.
    @discardableResult
    private func release() -> Task<Void, Never> {
        shutdown.withLock { task in
            if let task { return task }
            let closing = Task { [connection] in await blocking { connection.close() } }
            task = closing
            return closing
        }
    }
    let end = Promise<LinkEnd>()

    init(_ connection: any SSHConnection, purpose: LoginPurpose, record: EndRecord) {
        self.connection = connection
        self.record = record
        self.purpose = purpose
    }

    var key: HostKeyBlob? { state.withLock { $0.key } }

    /// The one check before each effect of the login: the cause on record, a limit that ran out by the
    /// clock and, until the key is accepted, an end that the transport knows and has yet to report.
    /// Never waits: before the login, a probe only tells the state of the connection.
    @Sendable func over() -> AccessError? {
        if let cause = record.check() { return cause.accessError }
        guard key == nil else { return nil }
        do throws(SSHCode) { try connection.probe() } catch {
            // `wrongState` is the answer while the connection stands.
            if error.endsConnection { return record.record(.access(error.accessError)).accessError }
        }
        return nil
    }

    /// Known as soon as something ends the connection, before the end is complete.
    var cause: AccessError? { record.cause?.accessError }

    // MARK: Login

    func start(user: String, checks: any LoginChecks) async throws(AccessError) {
        let started = await blocking { [connection, record] () -> SSHCode? in
            guard record.check() == nil else { return .closed }
            do throws(SSHCode) { try connection.login(user: user) } catch { return error }
            return nil
        }
        Task { await self.follow(checks, startFailure: started) }
        let ready = await withTaskCancellationHandler { await login.wait() } onCancel: { fail(.cancelled) }
        // The end has released everything before the caller hears of the failure.
        if !ready, case .failed(let error) = await end.wait() { throw error }
        if !ready { throw .cancelled }
    }

    private func follow(_ checks: any LoginChecks, startFailure: SSHCode?) async {
        var verifying: Task<Void, Never>?
        while true {
            var event = startFailure.map(SSHEvent.ended)
            if event == nil { event = await blocking { [connection] in connection.next() } }
            switch event! {
            case .hostKey(let bytes, let question, _):
                // Decided by the bytes, not by what the event says of itself.
                if let trusted = key {
                    if bytes == trusted.bytes { answer(question) }
                    else { fail(.hostKeyMismatch(HostKeyBlob(bytes)?.display)) }
                } else if verifying != nil {
                    fail(.hostKeyMismatch(HostKeyBlob(bytes)?.display))
                } else if let presented = HostKeyBlob(bytes) {
                    // Keep reading: a connection that ends dismisses the question.
                    verifying = Task { await self.verify(presented, question, checks) }
                } else {
                    purpose.search?.resolution = .unreadableKey
                    fail(.unreachable)
                }
            case .banner(let text):
                if key != nil { checks.banner(text) }
            case .loggedIn:
                purpose.loggedIn?()
                purpose.approvalWait?(false)
                if key == nil { fail(.dropped) } else { login.resolve(true) }
            case .ended(let code):
                record.record(.access(code.accessError))
                state.withLock { $0.closing = true }
                // Only now: a question dismissed by the end is neither a refusal nor a cancellation.
                verifying?.cancel()
                // Machines has let the question go before anyone hears of the end.
                await verifying?.value
                await release().value
                // Another key, found by the check that was under way, still counts.
                switch record.cause! {
                case .closed: end.resolve(.closed)
                case let cause: end.resolve(.failed(cause.accessError))
                }
                login.resolve(false)
                return
            }
        }
    }

    private func verify(_ presented: HostKeyBlob, _ question: Int64, _ checks: any LoginChecks) async {
        do throws(AccessError) {
            try await checks.verify(presented, over: over)
            let accepted = state.withLock { state in
                guard !state.closing else { return false }
                state.key = presented
                return true
            }
            if accepted { answer(question) }
        } catch { fail(error) }
    }

    private func answer(_ question: Int64) {
        blockingLater { connection in
            guard self.over() == nil else { return self.shut() }
            do throws(SSHCode) { try connection.answer(question, trusted: true) } catch {
                // Any other cause is how the connection ended, which the next event reports.
                if !error.endsConnection || error == .internal { self.fail(.dropped) }
            }
        }
    }

    // MARK: End

    /// The transport closes without anyone waiting for it here.
    func fail(_ error: AccessError) {
        record.record(.access(error))
        shut()
    }

    func close() async {
        abandon()
        _ = await end.wait()
    }

    func abandon() {
        record.record(.closed)
        shut()
    }

    /// The cause is already on record.
    func shut() {
        let first = state.withLock { state in
            defer { state.closing = true }
            return !state.closing
        }
        if first { release() }
    }

    private func blockingLater(_ work: @escaping @Sendable (any SSHConnection) -> Void) {
        DispatchQueue(label: "tailterm.ssh").async { [connection] in work(connection) }
    }

    // MARK: Channels

    /// A failure of the connection is its retained cause, never what one channel saw of it.
    /// Cancelling gives up the wait.
    func failure(_ code: SSHCode) async -> AccessError {
        guard code.endsConnection else { return code.accessError }
        if cause == nil {
            // Closed on its own side, with the connection still up.
            if code == .closed { return .cancelled }
            // `internal` is also every text that nobody knows, so the connection itself says
            // whether it is over. Then its end is on the way, and closing makes sure of that.
            switch await attempt({ [connection] () throws(SSHCode) in try connection.probe() }) {
            case nil: return .cancelled
            case .success: return .channelEnded
            case .failure: release()
            }
        }
        if case .failed(let error)? = await end.value() { return error }
        return .cancelled
    }

    /// Cancelling gives up the wait. A channel that opens afterwards goes to `discard`.
    func call<Value: Sendable>(
        on queue: DispatchQueue = DispatchQueue(label: "tailterm.ssh"),
        discard: @escaping @Sendable (Value) -> Void = { _ in },
        _ work: @escaping @Sendable (any SSHConnection) throws(SSHCode) -> Value
    ) async -> Result<Value, CallFailure> {
        let result = await attempt(on: queue, discard: { if let value = $0 { discard(value) } }) {
            [connection, record] () throws(SSHCode) -> Value? in
            // Here, and not before the queue: the limit may run out while the work waits for its turn.
            guard record.check() == nil else { return nil }
            return try work(connection)
        }
        switch result {
        case nil: return .failure(.link(.cancelled))
        case .success(nil): return .failure(.link(cause ?? .cancelled))
        case .success(let value?): return .success(value)
        case .failure(let code):
            return .failure(code.endsConnection ? .link(await failure(code)) : .code(code))
        }
    }

    enum CallFailure: Error { case link(AccessError), code(SSHCode) }

    /// Once per connection, whatever comes of it.
    func takeLoopback() -> Bool {
        state.withLock { state in
            defer { state.loopbackOpened = true }
            return !state.loopbackOpened
        }
    }
}

/// A blocking transport call. nil if the caller was cancelled.
func attempt<Value: Sendable>(
    on queue: DispatchQueue = DispatchQueue(label: "tailterm.ssh"),
    discard: @escaping @Sendable (Value) -> Void = { _ in },
    _ work: @escaping @Sendable () throws(SSHCode) -> Value
) async -> Result<Value, SSHCode>? {
    await abandonable(discard: { if case .success(let value) = $0 { discard(value) } }) {
        await blocking(on: queue) { () -> Result<Value, SSHCode> in
            do throws(SSHCode) { return .success(try work()) } catch { return .failure(error) }
        }
    }
}

extension LinkCore.CallFailure {
    var accessError: AccessError {
        switch self {
        case .link(let error): error
        case .code(let code): code.accessError
        }
    }
}
