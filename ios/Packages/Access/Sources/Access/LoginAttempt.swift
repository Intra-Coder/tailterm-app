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
        /// The first Seed's question was dismissed before a tap.
        var seedUnanswered = false
        var deadline: Task<Void, Never>?
        var left: Duration = .zero
        var since: Duration?
    }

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
    private let notes = DispatchQueue(label: "tailterm.window")
    private let desk = Promise<ApprovalDesk>()

    init(_ opening: TrustAttempt, rule: Trust, ui: any AccessUI, trust: TrustStore,
         questions: Questions, clock: AccessClock, record: EndRecord,
         approvalWait: (@Sendable (Bool) -> Void)? = nil) {
        self.opening = opening
        self.rule = rule
        self.ui = ui
        self.trust = trust
        self.questions = questions
        self.clock = clock
        self.record = record
        desk.resolve(ApprovalDesk(clock: clock, publish: { [weak self] url in
            approvalWait?(true)
            self?.tell { ui, id in ui.approval(url, attempt: id) }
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
            if let self, self.record.cause == nil, !self.state.withLock({ $0.over }) { news(ui, id) }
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
            if let cause = record.cause, cause != .closed { return (cause.accessError, state.watching) }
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
        if cause == .dropped, state.withLock({ $0.seedUnanswered }) { questions.seeds.dropped(id) }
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

    /// A limit that does not run while a person decides about a key.
    func limit(_ duration: Duration) {
        pause()
        state.withLock { $0.left = duration }
        resume()
    }

    private func pause() {
        state.withLock { state in
            state.deadline?.cancel()
            state.deadline = nil
            if let since = state.since {
                state.left -= clock.now() - since
                // Only its own. The limit of a route stands until the route is done with it.
                record.clearLimit()
            }
            state.since = nil
        }
    }

    private func resume() {
        state.withLock { state in
            guard record.cause == nil, !state.over else { return }
            let left = state.left, start = clock.now(), presented = state.key != nil
            state.since = start
            record.setLimit(start + left, now: clock.now) { [approvals] in
                .access(!presented ? .unreachable : approvals.asked ? .approvalExpired : .dropped)
            }
            state.deadline = Task { [weak self, clock] in
                guard (try? await clock.sleep(left)) != nil else { return }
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

    func banner(_ raw: [UInt8]) { approvals.banner(raw) }

    func verify(_ presented: HostKeyBlob) async throws(AccessError) {
        pause()
        state.withLock { $0.key = presented }
        progress(.checkingIdentity)
        switch rule {
        case .ask:
            if try await origin(of: presented) == nil { try await ask(about: presented) }
        case .confirmedOnly:
            let origin = try await origin(of: presented)
            guard origin?.allowsRemoteScreen == true else {
                throw .identityRequired(origin == nil ? .missing : .automaticOnly)
            }
        case .seed(let retry):
            let retry = retry || questions.seeds.lastWasDropped
            let ticket = try await trusted { [trust, opening, ui, id, questions] () async throws(TrustError) in
                try await trust.verifySeed(opening, key: presented, retry: retry) { prompt in
                    questions.seeds.asking(id)
                    let answer = await abandonable { await ui.confirmSeed(prompt, attempt: id) }
                    if answer == nil { self.state.withLock { $0.seedUnanswered = true } }
                    return answer ?? false
                }
            }
            state.withLock { $0.ticket = ticket }
            resume()
        }
        progress(.loggingIn)
    }

    private func ask(about key: HostKeyBlob) async throws(AccessError) {
        let question = Questions.ID(machine: opening.machine, epoch: opening.epoch, key: key)
        // Its place in the attempt's own news is after `checkingIdentity`.
        let answer = await questions.ask(question, ui: ui, attempt: id) { [weak self] scene in
            self?.progress(.decidingElsewhere(scene: scene))
        }
        guard let answer else { throw .cancelled }
        guard answer else { throw .declined }
        // Machines compares again and saves. The first key accepted for a Machine wins.
        try await trusted { [trust, opening] () async throws(TrustError) in
            try await trust.acceptIfUnpinned(key, for: opening) { _ in true }
        }
    }

    private func origin(of key: HostKeyBlob) async throws(AccessError) -> TrustOrigin? {
        try await trusted { [trust, opening] () async throws(TrustError) in try await trust.origin(of: key, for: opening) }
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

    var cause: AccessError? { record.cause?.accessError }
}

/// The news of the trust from before the attempt began, so that none falls between the two.
final class TrustNews: Sendable {
    private struct State {
        var early: [TrustEvent] = []
        var heed: (@Sendable (TrustEvent) -> Void)?
    }
    private let state = Mutex(State())

    func receive(_ event: TrustEvent) {
        state.withLock { state in
            if let heed = state.heed { heed(event) } else { state.early.append(event) }
        }
    }

    /// The early ones first. `heed` only records, so it can run under the lock that keeps the order.
    func deliver(to heed: @escaping @Sendable (TrustEvent) -> Void) {
        state.withLock { state in
            state.early.forEach(heed)
            state.early = []
            state.heed = heed
        }
    }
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
