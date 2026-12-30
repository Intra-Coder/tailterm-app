@testable import Access
import Foundation
@testable import Machines
import Synchronization

/// Access for the tests of the packages above it. The links are the real ones, over a
/// `FakeTransport`. It asks nobody about keys and resolves no name: Access tests do that.
public final class TestAccess: Access {
    public let transport: FakeTransport
    private let epoch = MachineEpoch(persistentID: UUID())
    private let state = Mutex<(failure: AccessError?, calls: [(Target, LoginPurpose)])>((nil, []))

    public init(_ transport: FakeTransport = FakeTransport()) { self.transport = transport }

    /// While set, every call fails with it.
    public var failure: AccessError? {
        get { state.withLock { $0.failure } }
        set { state.withLock { $0.failure = newValue } }
    }
    public var calls: [(Target, LoginPurpose)] { state.withLock { $0.calls } }

    public func status(_ seed: Seed, retry: Bool, ui: any AccessUI) async throws(AccessError) -> TrustSnapshot {
        if let failure { throw failure }
        return TrustSnapshot()
    }

    /// An Approval URL in a banner reaches the UI. Hold a login with `script.trusted`.
    public func connect(_ target: Target, purpose: LoginPurpose, ui: any AccessUI)
        async throws(AccessError) -> AuthenticatedLink {
        let failure = state.withLock { state in
            state.calls.append((target, purpose))
            return state.failure
        }
        if let failure { throw failure }
        let peer = TailnetPeer([IPAddress(literal: "100.64.0.1")!], machine: target.machine, epoch: epoch)!
        return try await TransportLogin(dialer: transport, clock: .system).login(
            peer, user: target.loginUser, purpose: purpose, algorithms: HostAlgorithms(preferring: []),
            checks: OpenChecks(ui: ui))
    }
}

private struct OpenChecks: LoginChecks {
    let ui: any AccessUI
    let attempt = AttemptID()
    func verify(_ presented: HostKeyBlob, over: @escaping @Sendable () -> AccessError?) {}
    func banner(_ raw: [UInt8]) {
        if let url = ApprovalURL(banner: raw) { ui.approval(url, attempt: attempt) }
    }
}

/// A window that records what it was told and answers as told.
public final class TestUI: AccessUI {
    private struct State {
        var asked: [HostKey] = []
        var approvals: [ApprovalURL] = []
        var stages: [AccessStage] = []
    }
    public let scene = UUID()
    private let state = Mutex(State())
    private let answer: @Sendable () async -> Bool

    public init(answer: @escaping @Sendable () async -> Bool = { true }) { self.answer = answer }

    public var asked: [HostKey] { state.withLock { $0.asked } }
    public var approvals: [ApprovalURL] { state.withLock { $0.approvals } }
    public var stages: [AccessStage] { state.withLock { $0.stages } }

    public func confirm(_ key: HostKey, for machine: MachineID, attempt: AttemptID) async -> Bool {
        state.withLock { $0.asked.append(key) }
        return await answer()
    }
    public func confirmSeed(_ prompt: SeedPrompt, attempt: AttemptID) async -> Bool {
        state.withLock { $0.asked.append(prompt.key) }
        return await answer()
    }
    public func approval(_ url: ApprovalURL, attempt: AttemptID) { state.withLock { $0.approvals.append(url) } }
    public func progress(_ stage: AccessStage, attempt: AttemptID) { state.withLock { $0.stages.append(stage) } }
}
