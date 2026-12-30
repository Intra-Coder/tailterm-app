@_spi(PrivateRoute) import Access
import Synchronization

public struct PrivateRoute: Sendable {
    private let access: SSHAccess

    public init(access: SSHAccess) { self.access = access }

    /// Cancel this task while opening. After delivery, close the link or the screen that took it.
    public func connect(_ attempt: RouteAttempt, ui: any AccessUI,
                        lost: @escaping @Sendable (RouteAttempt, RouteError) -> Void = { _, _ in })
        async throws(RouteError) -> VerifiedLink {
        try await connect(attempt, ui: ui, changed: {}, lost: lost)
    }

    /// The callback is a wake-up to read the attempt's local Approval and probe state.
    public func connect(_ attempt: RouteAttempt, ui: any AccessUI,
                        changed: @escaping @Sendable () -> Void,
                        lost: @escaping @Sendable (RouteAttempt, RouteError) -> Void = { _, _ in })
        async throws(RouteError) -> VerifiedLink {
        guard !Task.isCancelled else { throw .access(.cancelled) }
        let record = EndRecord()
        guard attempt.begin(record) else { throw .alreadyUsed }
        guard let target = Target(attempt.machine) else { throw .access(.unreachable) }

        // The login, the link and the route write to one record, and it alone decides the cause.
        let budget = OpeningBudget(clock: access.clock, record: record)
        let opening = Task { () -> Result<(AuthenticatedLink, LoopbackChannel), RouteError> in
            let purpose = LoginPurpose.remoteScreen(port: attempt.port.port, ending: record,
                                                    approvalWait: { waiting in
                budget.approval(waiting)
                attempt.approval(waiting)
                changed()
            })
            let ssh: AuthenticatedLink
            do throws(AccessError) { ssh = try await access.connect(target, purpose: purpose, ui: ui) }
            catch {
                // Access words its own causes. The others are the route's.
                if case .access = record.record(.access(error)) { return .failure(.access(error)) }
                return .failure(RouteError(record.cause!))
            }
            attempt.authenticated(ssh)
            changed()
            do throws(ForwardError) {
                guard ssh.machine == target.machine, record.check() == nil else { throw .access(.cancelled) }
                return .success((ssh, try await ssh.openLoopback()))
            } catch {
                if case .access(let cause) = error { record.record(.access(cause)) } else { record.record(.forward(error)) }
                await ssh.close()
                return .failure(RouteError(record.cause!))
            }
        }
        budget.watch { opening.cancel() }
        let result = await withTaskCancellationHandler { await opening.value } onCancel: { budget.cancelByOwner() }
        let deadline = budget.finish()
        let (ssh, channel) = try result.get()
        if Task.isCancelled { record.record(.access(.cancelled)) }
        guard record.check() == nil else {
            channel.close()
            await ssh.close()
            throw RouteError(record.cause!)
        }
        let stream = RouteStream(ssh, channel, record: record, clock: access.clock, deadline: deadline) { lost(attempt, $0) }
        await withTaskCancellationHandler { await stream.watch() } onCancel: { record.record(.access(.cancelled)) }
        guard !Task.isCancelled else {
            await stream.cancel()
            throw RouteError(record.cause!)
        }
        return VerifiedLink(attempt, stream: stream)
    }
}

/// One absolute deadline. Only a validated Approval can suspend it, independently of UI delivery.
private final class OpeningBudget: Sendable {
    private struct State {
        var deadline: Duration
        var paused: Duration?
        var timer: Task<Void, Never>?
        var cancel: (@Sendable () -> Void)?
        var loggedIn = false
        var settled = false
    }
    private let clock: AccessClock
    private let record: EndRecord
    private let state: Mutex<State>

    init(clock: AccessClock, record: EndRecord) {
        self.clock = clock
        self.record = record
        state = Mutex(State(deadline: clock.now() + .seconds(30)))
    }

    func cancelByOwner() {
        record.record(.access(.cancelled))
        state.withLock { $0.cancel }?()
    }

    func approval(_ waiting: Bool) {
        state.withLock { state in
            guard !state.settled, !state.loggedIn else { return }
            if waiting {
                guard state.paused == nil, clock.now() < state.deadline else { return }
                state.paused = clock.now()
                state.timer?.cancel()
                record.clearLimit()
            } else {
                state.loggedIn = true
                guard let paused = state.paused else { return }
                state.deadline += clock.now() - paused
                state.paused = nil
                arm(&state)
            }
        }
    }

    func watch(_ cancel: @escaping @Sendable () -> Void) {
        state.withLock { state in
            state.cancel = cancel
            arm(&state)
        }
    }

    private func arm(_ state: inout State) {
        state.timer?.cancel()
        guard state.paused == nil else { return }
        let deadline = state.deadline
        record.setLimit(deadline, now: clock.now) { .deadline }
        state.timer = Task { [weak self, clock] in
            let left = deadline - clock.now()
            if left > .zero { do { try await clock.sleep(left) } catch { return } }
            let cancel = self?.state.withLock { state -> (@Sendable () -> Void)? in
                guard !state.settled, state.paused == nil, state.deadline == deadline else { return nil }
                self?.record.record(.deadline)
                return state.cancel
            }
            cancel?()
        }
    }

    func finish() -> Duration {
        state.withLock { state in
            state.timer?.cancel()
            state.cancel = nil
            state.settled = true
            return state.deadline
        }
    }
}
