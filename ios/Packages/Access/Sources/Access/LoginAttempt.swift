import Dispatch
import Foundation
import Machines
import Synchronization

/// One attempt, from the tap to a link or a cause. Whatever may stop it writes to its `EndRecord`,
/// which decides the cause.
final class LoginAttempt: LoginChecks {
    enum Trust: Sendable {
        /// Session and File browser: ask on first contact.
        case ask
        /// Remote screen: only an identity the owner or an established Seed vouched for.
        case confirmedOnly
        case seed(retry: Bool)
    }

    private struct State {
        var cancel: (@Sendable () -> Void)?
        var ticket: SeedTicket?
        var watching: TrustObservation?
        var key: HostKeyBlob?
        var core: LinkCore?
        var over = false
        /// The first Seed's question was shown, and no answer to it counted yet.
        var seedOpen = false
        var approval = false
        var deadline: Task<Void, Never>?
        var left: Duration?
        var since: Duration?
    }

    let request: SeedRequest?
    let id = AttemptID()
    let ui: any AccessUI
    private let trust: TrustStore
    private let opening: TrustAttempt
    private let rule: Trust
    private let questions: Questions
    private let clock: AccessClock
    private let record: EndRecord
    private let state = Mutex(State())
    /// A window that takes its time, or never returns, holds only its own news. So they run on a
    /// thread of their own: a phone gives the tasks of the whole app about one thread per core.
    let notes = DispatchQueue(label: "tailterm.window")
    private let desk = Promise<ApprovalDesk>()

    init(_ opening: TrustAttempt, rule: Trust, ui: any AccessUI, trust: TrustStore,
         questions: Questions, clock: AccessClock, record: EndRecord,
         approvalWait: (@Sendable (Bool) -> Void)? = nil, request: SeedRequest? = nil) {
        self.request = request
        self.opening = opening
        self.rule = rule
        self.ui = ui
        self.trust = trust
        self.questions = questions
        self.clock = clock
        self.record = record
        desk.resolve(ApprovalDesk(clock: clock, publish: { [weak self] url in
            guard let self else { return }
            if case .seed = rule {
                guard self.state.withLock({ state in
                    guard !state.over, !state.approval else { return false }
                    state.approval = true
                    return true
                }) else { return }
                guard request?.requestApproval() != false else { return self.stop(.cancelled) }
                self.waitForPerson(.approvalExpired)
            }
            approvalWait?(true)
            self.tell { ui, id in
                if let request {
                    guard case .approval = request.waiting else { return }
                }
                ui.approval(url, attempt: id)
            }
        }, refuse: { [weak self] in self?.stop($0) }))
    }

    /// The store keeps the attempt until it fails or its link ends.
    func watch(_ news: TrustNews, _ observation: TrustObservation) {
        state.withLock { $0.watching = observation }
        news.deliver { self.heed($0) }
    }

    private var approvals: ApprovalDesk { desk.current! }

    private func tell(_ news: @escaping @Sendable (any AccessUI, AttemptID) -> Void) {
        notes.async { [weak self, ui, id] in
            // Nothing about a login that is already over.
            if let self, self.record.check() == nil, !self.state.withLock({ $0.over }) { news(ui, id) }
        }
    }

    func progress(_ stage: AccessStage) { tell { $0.progress(stage, attempt: $1) } }

    // MARK: Stopping

    func onStop(_ cancel: @escaping @Sendable () -> Void) {
        let stopped = state.withLock { state in
            // It holds the task, whose result is the link.
            if !state.over { state.cancel = cancel }
            return record.cause != nil
        }
        if stopped { cancel() }
    }

    /// Without effect once the link was handed over.
    func stop(_ cause: AccessError) {
        let cancel = state.withLock { state -> (@Sendable () -> Void)? in
            guard state.core == nil else { return nil }
            record.record(.access(cause))
            return state.cancel
        }
        cancel?()
    }

    /// A login under way always starts again. An open connection ends only by a decision of the
    /// owner about this Machine or this key. Runs inside Machines: it only records the cause, and
    /// what follows from it happens elsewhere.
    private func heed(_ event: TrustEvent) {
        let open: AccessError?
        switch event {
        case .reset: open = nil
        case .removed(opening.machine): open = .machineRemoved
        case .replaced(opening.machine, let confirmed):
            guard let key = state.withLock({ $0.key }), !confirmed.contains(key) else { return }
            open = .identityReplaced
        case .removed, .replaced: return
        }
        let consequence = state.withLock { state -> (@Sendable () -> Void)? in
            guard let core = state.core else {
                record.record(.access(.trustWithdrawn))
                return state.cancel
            }
            guard let open else { return nil }
            record.record(.access(open))
            return { core.shut() }
        }
        if let consequence { Task { consequence() } }
    }

    /// The link belongs to the caller, unless something stopped the attempt first.
    func handOver(_ link: AuthenticatedLink) -> AccessError? {
        settle()
        let (cause, watching) = state.withLock { state -> (AccessError?, TrustObservation?) in
            // A Seed's link is closed by now, with its answer.
            if let cause = record.check(), cause != .closed { return (cause.accessError, state.watching) }
            state.core = link.core
            return (nil, state.watching)
        }
        if cause == nil {
            let core = link.core
            Task {
                _ = await core.end.wait()
                watching?.cancel()
            }
        }
        return cause
    }

    /// Before the link closes for it.
    func fail(_ error: AccessError) { record.record(.access(error)) }

    /// The cause of a login that produced no link.
    func explain(_ error: AccessError) -> AccessError {
        let cause = record.record(.access(error)).accessError
        settle()
        state.withLock { $0.watching }?.cancel()
        switch cause {
        case .loginRefused where approvals.asked: return .approvalDenied
        case .approvalExpired where !approvals.asked: return .unreachable
        case let error: return error
        }
    }

    private func settle() {
        approvals.finish()
        pause()
        state.withLock { state in
            state.over = true
            state.cancel = nil
        }
    }

    var presented: Bool { state.withLock { $0.key != nil } }

    // MARK: Time on the network

    /// Time left for the network, excluding the waits for a person.
    func limit(_ duration: Duration) {
        pause()
        state.withLock { $0.left = duration }
        resume()
    }

    private func pause() {
        let lapsed = state.withLock { state -> (@Sendable () -> Void)? in
            state.deadline?.cancel()
            state.deadline = nil
            guard let since = state.since else { return nil }
            state.since = nil
            state.left? -= clock.now() - since
            // A limit that ran out counts, even if its alarm is late: that alarm is gone now.
            let cause = record.check()
            // Only its own. The limit of a route stands until the route is done with it.
            record.clearLimit()
            return cause == nil ? nil : state.cancel
        }
        lapsed?()
    }

    private func waitForPerson(_ cause: AccessError) {
        pause()
        let end = clock.now() + .seconds(1800)
        state.withLock { state in
            guard !state.over, record.cause == nil else { return }
            record.setLimit(end, now: clock.now) { .access(cause) }
            state.deadline = Task { [weak self, clock] in
                let remaining = end - clock.now()
                if remaining > .zero { try? await clock.sleep(remaining) }
                if !Task.isCancelled { self?.expire() }
            }
        }
    }

    private func continueNetwork() {
        state.withLock {
            $0.deadline?.cancel()
            _ = record.check()
            record.clearLimit()
        }
        resume()
    }

    func loggedIn() {
        guard case .seed = rule, state.withLock({ $0.approval }) else { return }
        approvals.finish()
        continueNetwork()
        if record.cause == nil { request?.answered() }
    }

    private func resume() {
        state.withLock { state in
            guard record.cause == nil, !state.over else { return }
            guard let left = state.left else { return }
            let start = clock.now(), presented = state.key != nil
            state.since = start
            let seed = if case .seed = rule { true } else { false }
            record.setLimit(start + left, now: clock.now) { [approvals] in
                .access(!presented ? .unreachable : !seed && approvals.asked ? .approvalExpired : .dropped)
            }
            state.deadline = Task { [weak self, clock] in
                let remaining = start + left - clock.now()
                if remaining > .zero { try? await clock.sleep(remaining) }
                guard !Task.isCancelled else { return }
                self?.expire()
            }
        }
    }

    private func expire() {
        // A pause or the end of the login may have taken the limit away meanwhile.
        guard record.check() != nil else { return }
        state.withLock { $0.core == nil ? $0.cancel : nil }?()
    }

    // MARK: LoginChecks

    func banner(_ raw: [UInt8]) {
        guard record.check() == nil else { return }
        approvals.banner(raw)
    }

    func verify(_ presented: HostKeyBlob, over: @escaping @Sendable () -> AccessError?) async throws(AccessError) {
        pause()
        state.withLock { $0.key = presented }
        // The limit up to the first key has done its work. The one of a query covers the check too.
        if case .seed = rule { resume() }
        do throws(AccessError) {
            if let cause = over() { throw cause }
            try await decide(about: presented, over)
        } catch {
            if case .hostKeyMismatch = error { throw error }
            // Another key than the saved one still outranks what ended the login meanwhile.
            guard let cause = over() else { throw error }
            _ = try await origin(of: presented)
            throw cause
        }
        progress(.loggingIn)
    }

    private func decide(about presented: HostKeyBlob, _ over: @escaping @Sendable () -> AccessError?) async throws(AccessError) {
        progress(.checkingIdentity)
        switch rule {
        case .ask:
            if try await origin(of: presented) == nil { try await ask(about: presented, over) }
        case .confirmedOnly:
            let origin = try await origin(of: presented)
            guard origin?.allowsRemoteScreen == true else {
                throw .identityRequired(origin == nil ? .missing : .automaticOnly)
            }
        case .seed(let retry):
            let ticket = try await trusted { [trust, opening, ui, id] () async throws(TrustError) in
                try await trust.verifySeed(
                    opening, key: presented, retry: retry, configured: self.request != nil,
                    delivered: { self.state.withLock { $0.seedOpen } }, unless: { over() != nil }
                ) { prompt in
                    // Delivery and withdrawal compete for one decision. Cancellation can return
                    // before confirmSeed does, but cannot leave a future delivery behind.
                    let pending = Mutex(true)
                    let answer = await abandonable { () -> Bool in
                        guard over() == nil else { return false }
                        let shown = pending.withLock { pending in
                            guard pending, self.request?.deliverQuestion() != false else { return false }
                            pending = false
                            self.state.withLock { $0.seedOpen = true }
                            self.waitForPerson(.unanswered)
                            return true
                        }
                        guard shown else { return false }
                        return await ui.confirmSeed(prompt, attempt: id)
                    } ?? false
                    let shown = pending.withLock { pending in
                        defer { pending = false }
                        return !pending
                    }
                    guard shown else { return false }
                    self.continueNetwork()
                    return answer && self.record.cause == nil
                }
            }
            state.withLock { state in
                if state.seedOpen { self.request?.answered(confirmed: true) }
                state.seedOpen = false
                state.ticket = ticket
            }
        }
    }

    private func ask(about key: HostKeyBlob, _ over: @escaping @Sendable () -> AccessError?) async throws(AccessError) {
        let question = Questions.ID(machine: opening.machine, epoch: opening.epoch, key: key)
        // Its place in the attempt's own news is after `checkingIdentity`.
        let answer = await questions.ask(question, ui: ui, attempt: id, over: { over() != nil }) { [weak self] scene in
            self?.progress(.decidingElsewhere(scene: scene))
        }
        guard let answer else { throw .cancelled }
        guard answer else { throw .declined }
        // Machines compares again and saves. The first key accepted for a Machine wins.
        try await trusted { [trust, opening] () async throws(TrustError) in
            try await trust.accept(key, for: opening, unless: { over() != nil })
        }
    }

    /// Finishes even in a cancelled login: a busy Machines must not hide another key.
    private func origin(of key: HostKeyBlob) async throws(AccessError) -> TrustOrigin? {
        try await Task { [trust, opening] in
            do throws(TrustError) { return Result<_, AccessError>.success(try await trust.origin(of: key, for: opening)) } catch {
                return .failure(AccessError(error))
            }
        }.value.get()
    }

    /// The login may have waited for an Approval while the trust changed. Machines has the last
    /// word before the link leaves. For a Seed, that is the commit.
    func recheck(_ key: HostKeyBlob) async throws(AccessError) {
        guard try await origin(of: key) != nil else { throw .trustWithdrawn }
    }

    // MARK: Seed

    /// The ticket, once.
    func takeTicket() -> SeedTicket? {
        state.withLock { state in
            defer { state.ticket = nil }
            return state.ticket
        }
    }

    /// Whether an answer may still be published. Then the limit has done its work: what was
    /// published in time does not turn into a late failure.
    func publishes() -> Bool {
        guard record.check() == nil else { return false }
        record.clearLimit()
        return true
    }
}

/// The news of the trust from before the attempt began, so that none falls between the two. An early
/// one that ends the login is its cause at once, not when the attempt begins.
final class TrustNews: Sendable {
    private let machine: MachineID
    private let record: EndRecord
    private let heed = Mutex<(@Sendable (TrustEvent) -> Void)?>(nil)

    init(about machine: MachineID, _ record: EndRecord) {
        self.machine = machine
        self.record = record
    }

    func receive(_ event: TrustEvent) {
        heed.withLock { heed in
            if let heed { return heed(event) }
            switch event {
            case .reset, .removed(machine): record.record(.access(.trustWithdrawn))
            // No key was presented yet, so none was replaced.
            case .removed, .replaced: return
            }
        }
    }

    /// `heed` only records, so it can run under the lock that keeps the order.
    func deliver(to heed: @escaping @Sendable (TrustEvent) -> Void) { self.heed.withLock { $0 = heed } }
}

extension AccessError {
    init(_ error: TrustError) {
        switch error {
        case .mismatch(let key): self = .hostKeyMismatch(key)
        case .declined: self = .declined
        case .cancelled: self = .cancelled
        // Reset, removed or replaced since the attempt began.
        case .stale: self = .trustWithdrawn
        default: self = .trust(error)
        }
    }
}

func trusted<Value: Sendable>(
    _ work: @Sendable () async throws(TrustError) -> Value
) async throws(AccessError) -> Value {
    do { return try await work() } catch { throw AccessError(error) }
}
