import Foundation
import Machines

/// The production Access. One per process, over the one `TrustStore`.
public final class SSHAccess: Access {
    private let trust: TrustStore
    private let resolver: any AddressResolver
    private let networks: @Sendable () -> [ObservedNetwork]?
    private let adapter: any SSHAdapter
    @_spi(PrivateRoute) public let clock: AccessClock
    private let questions = Questions()

    /// `networks` is what the platform reports now, or nil when it could not be observed.
    public convenience init(
        trust: TrustStore, resolver: any AddressResolver, dialer: any SSHDialer,
        networks: @escaping @Sendable () -> [ObservedNetwork]?, clock: AccessClock = .system
    ) {
        self.init(trust: trust, resolver: resolver, adapter: TransportLogin(dialer: dialer, clock: clock),
                  networks: networks, clock: clock)
    }

    init(trust: TrustStore, resolver: any AddressResolver, adapter: any SSHAdapter,
         networks: @escaping @Sendable () -> [ObservedNetwork]?, clock: AccessClock) {
        self.trust = trust
        self.resolver = resolver
        self.adapter = adapter
        self.networks = networks
        self.clock = clock
    }

    public func connect(_ target: Target, purpose: LoginPurpose, ui: any AccessUI)
        async throws(AccessError) -> AuthenticatedLink {
        var rule = LoginAttempt.Trust.ask
        if case .remoteScreen = purpose.kind { rule = .confirmedOnly }
        return try await run(target, purpose, rule, ui) { link, attempt in
            do throws(AccessError) { try await attempt.recheck(link.key) } catch {
                attempt.fail(error)
                await link.close()
                return .failure(error)
            }
            #if DEBUG
            await Submission.beforeHandOver?()
            #endif
            return .success(link)
        }
    }

    public func status(_ seed: Seed, retry: Bool, ui: any AccessUI) async throws(AccessError) -> TrustSnapshot {
        try await query(seed, retry: retry, ui: ui).snapshot
    }

    public func listQuery() -> MachineList.Query {
        { [self] request in
            guard let ui = request.window as? any AccessUI, ui.scene == request.context.scene else {
                throw SearchFailure.interrupted
            }
            do throws(AccessError) {
                return try await query(request.seed, retry: request.retry, ui: ui, request: request).json
            } catch {
                switch error {
                case .hostKeyMismatch(let key?): throw TrustError.mismatch(key)
                case .hostKeyMismatch(nil): throw SearchFailure.unreadableKey
                case .approvalDenied: throw SearchFailure.approvalDenied
                case .approvalExpired: throw SearchFailure.approvalExpired
                case .policyDenied: throw SearchFailure.policyDenied
                case .loginRefused: throw SearchFailure.loginRefused
                case .unknownLoginUser: throw SearchFailure.unknownLoginUser
                case .missingLoginUser: throw SearchFailure.missingLoginUser
                case .declined: throw TrustError.declined
                case .unanswered: throw SearchFailure.unanswered
                case .trust(let cause): throw cause
                case .vpnOff: throw SearchFailure.vpnOff
                case .outsideTailnet: throw SearchFailure.outsideTailnet
                case .trustWithdrawn: throw TrustError.stale
                default:
                    switch request.waiting {
                    case .asking: throw SearchFailure.interrupted
                    case .approval: throw error == .cancelled ? SearchFailure.cancelled : .approvalDropped
                    default: break
                    }
                    if request.confirmed { throw SearchFailure.confirmedWithoutList }
                    if error == .cancelled { throw CancellationError() }
                    throw request.resolution ?? .noAnswer
                }
            }
        }
    }

    private func query(_ seed: Seed, retry: Bool, ui: any AccessUI, request: SeedRequest? = nil)
        async throws(AccessError) -> (snapshot: TrustSnapshot, json: String) {
        guard let machine = MachineID(seed.name) else { throw .unreachable }
        let target = Target(machine: machine, loginUser: seed.loginUser, mark: nil)
        return try await run(target, .seed, .seed(retry: retry), ui, request: request) { [trust] link, attempt in
            let result = await Self.answer(of: link, attempt, trust)
            if case .failure(let error) = result { attempt.fail(error) }
            await link.close()
            return result
        }
    }

    /// Runs on the link that the ticket was issued for. The ticket is spent or invalidated here.
    private static func answer(of link: AuthenticatedLink, _ attempt: LoginAttempt, _ trust: TrustStore)
        async -> Result<(snapshot: TrustSnapshot, json: String), AccessError> {
        guard let ticket = attempt.takeTicket() else { return .failure(.dropped) }
        do throws(AccessError) {
            let json = try await link.statusJSON()
            let candidate = try await trusted { () async throws(TrustError) in
                try await DiscoveryCandidate(json, from: link.machine, ticket: ticket)
            }
            try await trusted { () async throws(TrustError) in
                try await trust.commit(candidate, ticket: ticket, unless: { !attempt.publishes() })
            }
            guard case .present(let snapshot) = await trust.state() else { throw .trust(.unavailableNow) }
            return .success((snapshot, json))
        } catch {
            await trust.invalidate(ticket)
            return .failure(error)
        }
    }

    /// The one path of every login. `use` runs inside the attempt, so whatever stops the attempt stops it.
    private func run<Value: Sendable>(
        _ target: Target, _ purpose: LoginPurpose, _ rule: LoginAttempt.Trust, _ ui: any AccessUI,
        request: SeedRequest? = nil,
        use: @escaping @Sendable (AuthenticatedLink, LoginAttempt) async -> Result<Value, AccessError>
    ) async throws(AccessError) -> Value {
        let record = purpose.ending ?? EndRecord()
        let news = TrustNews(about: target.machine, record)
        // A cancellation is heard from before the news, so that the first of the two stays.
        let (observation, opened) = await withTaskCancellationHandler {
            let observation = trust.observe { news.receive($0) }
            do throws(AccessError) {
                let opening = try await trusted { [trust] () async throws(TrustError) in
                    if purpose == .seed { return try await trust.begin(for: target.machine, scene: ui.scene) }
                    return try await trust.begin(for: target.machine, scene: ui.scene, as: target.mark)
                }
                return (observation, Result<TrustAttempt, AccessError>.success(opening))
            } catch { return (observation, .failure(error)) }
        } onCancel: {
            record.record(.access(.cancelled))
        }
        let opening: TrustAttempt
        switch opened {
        case .success(let attempt): opening = attempt
        case .failure(let error):
            observation.cancel()
            throw record.record(.access(error)).accessError
        }
        var purpose = purpose
        purpose.ending = record
        let attempt = LoginAttempt(opening, rule: rule, ui: ui, trust: trust, questions: questions, clock: clock,
                                   record: record, approvalWait: purpose.approvalWait, request: request)
        purpose.search = request
        purpose.loggedIn = { [weak attempt] in attempt?.loggedIn() }
        attempt.watch(news, observation)
        let task = Task { [purpose] () -> Result<Value, AccessError> in
            do throws(AccessError) {
                let link = try await self.login(target, purpose, opening, attempt)
                let result = await use(link, attempt)
                if case .success = result, let cause = attempt.handOver(link) {
                    await link.close()
                    throw cause
                }
                return result.mapError(attempt.explain)
            } catch {
                return .failure(attempt.explain(error))
            }
        }
        attempt.onStop { task.cancel() }
        let result = await withTaskCancellationHandler { await task.value } onCancel: {
            attempt.stop(.cancelled)
        }
        return try result.mapError { self.routed($0, target, attempt) }.get()
    }

    private func login(_ target: Target, _ purpose: LoginPurpose, _ opening: TrustAttempt, _ attempt: LoginAttempt)
        async throws(AccessError) -> AuthenticatedLink {
        // Before the name is looked up: without a user there is no login to make, for any purpose.
        guard !target.loginUser.isEmpty else { throw .missingLoginUser }
        attempt.progress(.reaching)
        if purpose.approvalWait == nil { attempt.limit(.seconds(30)) }
        // A Seed typed by its short name was tied to its full one by its key. In another tailnet the
        // same short name is another Machine.
        var name = target.machine
        if case .present(let snapshot) = await trust.state(), let full = snapshot.links[name] { name = full }
        let answers = try await addresses(of: name, request: attempt.request)
        guard !answers.isEmpty else { throw .unreachable }
        guard let peer = TailnetPeer(answers, machine: opening.machine, epoch: opening.epoch) else { throw .outsideTailnet }
        // A Seed has one limit for everything. Elsewhere the wait for the key has its own.
        if purpose != .seed && purpose.approvalWait == nil { attempt.limit(.seconds(30)) }
        var pins: [HostKeyBlob] = []
        if case .present(let snapshot) = await trust.state(), let saved = snapshot.pins[target.machine] { pins = Array(saved.keys) }
        return try await adapter.login(peer, user: target.loginUser, purpose: purpose,
                                       algorithms: HostAlgorithms(preferring: pins), checks: attempt)
    }

    /// Asked once. An address is parsed, never looked up.
    private func addresses(of machine: MachineID, request: SeedRequest?) async throws(AccessError) -> [IPAddress] {
        if let literal = IPAddress(literal: machine.name) { return [literal] }
        let found = await abandonable { [resolver] () -> [IPAddress] in
            do {
                let addresses = try await resolver.addresses(for: machine.name)
                if addresses.isEmpty { request?.resolution = .unresolved }
                return addresses
            } catch {
                request?.resolution = .resolutionFailed
                return []
            }
        }
        guard let found else { throw .cancelled }
        return found
    }

    /// Without a proven absence of the route, the VPN is never blamed.
    private func routed(_ error: AccessError, _ target: Target, _ attempt: LoginAttempt) -> AccessError {
        if attempt.request?.resolution != nil { return error }
        guard error == .outsideTailnet || error == .unreachable && !attempt.presented else { return error }
        let known = target.reported + [IPAddress(literal: target.machine.name)].compactMap(\.self)
        return tailnetRoute(to: known, networks: networks()) == .absent ? .vpnOff : error
    }
}

private extension AuthenticatedLink {
    static let statusCommand = Array("tailscale status --json".utf8)
    static let statusLimit = 8 << 20

    /// Only the whole output of a command that ended well.
    func statusJSON() async throws(AccessError) -> String {
        let command = try await run(Self.statusCommand)
        defer { command.close() }
        var output: [UInt8] = []
        while true {
            switch await command.read() {
            case .stdout(let bytes):
                output += bytes
                if output.count > Self.statusLimit { throw .trust(.invalidAnswer) }
            case .stderr: continue
            case .ended(.exited(0)):
                guard let text = String(bytes: output, encoding: .utf8) else { throw .trust(.invalidAnswer) }
                return text
            case .ended(.lost(let cause)): throw cause
            case .ended(.refused): throw .channelRefused
            case .ended: throw .trust(.invalidAnswer)
            case nil: throw .cancelled
            }
        }
    }
}
