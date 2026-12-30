import Synchronization

/// Reads the banners of one login. Every rule about Approval lives here.
final class ApprovalDesk: Sendable {
    private struct State {
        var current: ApprovalURL?
        var later: (url: ApprovalURL, timer: Task<Void, Never>)?
        var over = false
    }

    private let state = Mutex(State())
    private let clock: AccessClock
    private let publish: @Sendable (ApprovalURL) -> Void
    private let refuse: @Sendable (AccessError) -> Void

    init(clock: AccessClock, publish: @escaping @Sendable (ApprovalURL) -> Void,
         refuse: @escaping @Sendable (AccessError) -> Void) {
        self.clock = clock
        self.publish = publish
        self.refuse = refuse
    }

    func banner(_ raw: [UInt8]) {
        if let refusal = Refusal(raw) {
            guard let asked = finish() else { return }
            refuse(refusal.error(approvalAsked: asked))
            return
        }
        guard let url = ApprovalURL(banner: raw) else { return }
        let first = state.withLock { state in
            guard !state.over, let current = state.current else {
                if !state.over { state.current = url }
                return !state.over
            }
            guard url != current, url != state.later?.url else { return false }
            // Tailscale may name another address while it refuses and closes. Only a login that is
            // still held a second later is asking again.
            state.later?.timer.cancel()
            state.later = (url, Task { [weak self, clock] in
                guard (try? await clock.sleep(.seconds(1))) != nil else { return }
                self?.replace(with: url)
            })
            return false
        }
        if first { publish(url) }
    }

    private func replace(with url: ApprovalURL) {
        let due = state.withLock { state in
            guard !state.over, state.later?.url == url else { return false }
            state.current = url
            state.later = nil
            return true
        }
        if due { publish(url) }
    }

    /// The login is over. Whether it had asked for an Approval, or nil if it was over already.
    @discardableResult
    func finish() -> Bool? {
        state.withLock { state in
            guard !state.over else { return nil }
            state.over = true
            state.later?.timer.cancel()
            state.later = nil
            return state.current != nil
        }
    }

    var asked: Bool { state.withLock { $0.current != nil } }

    /// What Tailscale v1.106.4 itself writes before it closes, in ssh/tailssh/tailssh.go. The text of
    /// a policy is free, so any other text explains nothing and the end counts as a drop.
    private enum Refusal {
        case policy, unknownUser, denied, expired

        init?(_ raw: [UInt8]) {
            var text = raw[...]
            while let last = text.last, [32, 9, 13, 10].contains(last) { text.removeLast() }
            func quotes(_ start: String) -> Bool {
                let start = Array(start.utf8) + [34]
                return text.starts(with: start) && text.count > start.count && text.last == 34
            }
            if text.elementsEqual("tailscale: tailnet policy does not permit you to SSH to this node".utf8)
                || quotes("tailscale: tailnet policy does not permit you to SSH as user ") {
                self = .policy
            } else if quotes("tailscale: failed to look up local user ") {
                self = .unknownUser
            } else if text.elementsEqual("tailscale: access denied".utf8) {
                self = .denied
            } else if text.elementsEqual("tailscale: failed to fetch next SSH action".utf8) {
                self = .expired
            } else {
                return nil
            }
        }

        func error(approvalAsked: Bool) -> AccessError {
            switch self {
            case .policy: .policyDenied
            case .unknownUser: .unknownLoginUser
            // The same words answer a rule that rejects and an Approval that was denied.
            case .denied: approvalAsked ? .approvalDenied : .policyDenied
            case .expired: approvalAsked ? .approvalExpired : .dropped
            }
        }
    }
}
